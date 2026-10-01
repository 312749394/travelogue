/// MediaMatching(M3 §4、§5):照片匹配候选生成、匹配决定与差异提示。
///
/// 候选生成规则(以当前 M2 分析版本为依据,直接 SQL 只读 M1/M2 表):
/// 1. 优先 EXIF 坐标与有效轨迹共同支持(method=exif_and_track);
/// 2. 其次可信拍摄时间对应的停留/轨迹位置(method=time_only);
/// 3. 拒绝条件必须留下候选与原因,供用户手动选择:
///    时区不明多行程 / 时间落在缺口或记录范围外 / 时间与坐标指向不同地点 /
///    超出时间差或距离阈值 / 低置信。
/// 4. 低置信候选不自动选定;重算不覆盖已有决定,只提示差异。
/// 幂等:同 media+anchor 的候选不重复堆积;每轮清理未被决定引用的过期候选。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:td_core/td_core.dart';

import 'db_util.dart';
import 'models.dart';

/// 球面距离(米),Haversine。内部统一 WGS84(架构总览 §3.1)。
double haversineM(double lat1, double lng1, double lat2, double lng2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180.0;
  final dLat = rad(lat2 - lat1);
  final dLng = rad(lng2 - lng1);
  final a = math.pow(math.sin(dLat / 2), 2) +
      math.pow(math.sin(dLng / 2), 2) *
          math.cos(rad(lat1)) *
          math.cos(rad(lat2));
  return 2 * r * math.asin(math.sqrt(a));
}

// ---------------------------------------------------------------------------
// 评估中间结构
// ---------------------------------------------------------------------------

class _NewCandidate {
  final String anchorKind;
  final String? anchorId;
  final double? anchorLat;
  final double? anchorLng;
  final String method;
  final int? timeDeltaMs;
  final double? distance;
  final double confidence;
  final Map<String, Object?> evidence;
  final String? rejectReason;

  const _NewCandidate({
    required this.anchorKind,
    this.anchorId,
    this.anchorLat,
    this.anchorLng,
    required this.method,
    this.timeDeltaMs,
    this.distance,
    required this.confidence,
    required this.evidence,
    this.rejectReason,
  });

  _NewCandidate withReject(String reason) => _NewCandidate(
        anchorKind: anchorKind,
        anchorId: anchorId,
        anchorLat: anchorLat,
        anchorLng: anchorLng,
        method: method,
        timeDeltaMs: timeDeltaMs,
        distance: distance,
        confidence: confidence,
        evidence: evidence,
        rejectReason: reason,
      );
}

class _Evaluated {
  final List<_NewCandidate> candidates;

  /// 最佳可匹配候选是否达到自动选定门槛。
  final bool bestAutoSelectable;

  /// 最佳锚点 `stay:<id>` / `point:<id>`;无锚点时为 null。
  final String? bestAnchor;

  const _Evaluated(this.candidates, this.bestAutoSelectable, this.bestAnchor);
}

// ---------------------------------------------------------------------------
// 查询侧
// ---------------------------------------------------------------------------

class MediaMatchingQuery {
  final AppDatabase adb;

  const MediaMatchingQuery(this.adb);

  /// 某媒体的全部候选:可匹配的在前(按置信度降序),被拒的在后。
  List<MatchCandidate> candidates(String mediaId) => adb
      .rows(
          'SELECT * FROM match_candidate WHERE media_id = ? '
          'ORDER BY CASE WHEN reject_reason IS NULL THEN 0 ELSE 1 END, '
          'confidence DESC, created_at ASC',
          [mediaId])
      .map(MatchCandidate.fromRow)
      .toList();

  /// 某媒体的当前决定;无决定为 null。
  MatchDecision? decisionOf(String mediaId) {
    final rows =
        adb.rows('SELECT * FROM match_decision WHERE media_id = ?', [mediaId]);
    return rows.isEmpty ? null : MatchDecision.fromRow(rows.first);
  }

  /// 一次匹配任务的结果摘要(任务完成后)。
  MatchRunResult? runResult(String jobId) {
    final result = adb.rows('SELECT result FROM job WHERE job_id = ?', [jobId]);
    if (result.isEmpty || result.first['result'] == null) return null;
    return MatchRunResult.fromJson(dbJsonMap(result.first['result']));
  }
}

// ---------------------------------------------------------------------------
// 匹配服务
// ---------------------------------------------------------------------------

class MediaMatching {
  static const jobKind = 'm3_match';

  final AppDatabase adb;
  final JobQueue jobs;
  final NowMs now;
  final MatchConfig config;

  MediaMatching({
    required this.adb,
    required this.jobs,
    NowMs? clock,
    MatchConfig? matchConfig,
  })  : now = clock ?? systemNowMs,
        config = matchConfig ?? const MatchConfig();

  /// schedule(tripId, mediaIds?, ctx) -> JobRef。
  /// mediaIds 为空时对该旅行全部已索引媒体重算。
  JobRef schedule(String tripId, {List<String>? mediaIds, CommandContext? ctx}) {
    final tripRows =
        adb.rows('SELECT revision, deleted_at FROM trip WHERE id = ?', [tripId]);
    if (tripRows.isEmpty || dbInt(tripRows.first['deleted_at']) != null) {
      throw InvalidStateError('旅行不存在或已删除: $tripId');
    }
    final job = jobs.enqueue(
      kind: jobKind,
      dedupeKey: 'm3_match:$tripId:${_mediaKey(mediaIds)}',
      tripId: tripId,
      inputRevision: dbInt(tripRows.first['revision']),
      payload: jsonOf({
        'tripId': tripId,
        'mediaIds': mediaIds,
        'requestId': ctx?.requestId,
      }),
    );
    return JobRef(
        jobId: job.jobId, state: job.state.name, inputRevision: job.inputRevision);
  }

  /// 执行匹配任务(任务运行器调用;提交前复核取消标记,A14 语义)。
  MatchRunResult executeMatch(Job job) {
    final payload = dbJsonMap(job.payload);
    final tripId = payload['tripId'] as String;
    final onlyMediaIds = [
      for (final v in (payload['mediaIds'] as List? ?? const [])) v as String,
    ];

    // 当前分析版本(M2 current_analysis → analysis_run → stay)。
    final runRows = adb.rows('''
      SELECT r.id AS run_id FROM current_analysis c
      JOIN analysis_run r ON r.id = c.run_id
      WHERE c.trip_id = ? AND r.state = 'ready'
    ''', [tripId]);
    final runId = runRows.isEmpty ? null : runRows.first['run_id'] as String;

    final medias = _targetMedias(tripId, onlyMediaIds);
    final stays = runId == null
        ? const <Map<String, Object?>>[]
        : adb
            .rows('SELECT * FROM stay WHERE analysis_run_id = ? ORDER BY arrival_utc',
                [runId])
            .where((s) => dbDouble(s['center_lat']) != null)
            .toList();
    final gaps = adb.rows('SELECT * FROM recording_gap WHERE trip_id = ?', [tripId]);
    final tripSpan = _tripSpan(tripId);

    var created = 0;
    final autoSelectable = <String>[];
    final diffs = <DecisionDiff>[];

    for (final media in medias) {
      if (jobs.isCancelRequested(job.jobId)) {
        // 复核取消:不再产生候选,任务按 cancelled 收尾,不发布结果。
        adb.db.execute(
            "UPDATE job SET state = 'cancelled', updated_at = ? WHERE job_id = ?",
            [now(), job.jobId]);
        return MatchRunResult(
            tripId: tripId,
            analysisRunId: runId,
            candidatesCreated: created,
            autoSelectableMediaIds: autoSelectable,
            diffs: diffs);
      }
      final mediaId = media['id'] as String;
      final evaluated =
          _evaluate(media, tripId, stays, gaps, tripSpan);

      created += _persistForMedia(tripId, mediaId, runId, evaluated.candidates);
      if (evaluated.bestAutoSelectable) autoSelectable.add(mediaId);

      // 已有决定不覆盖;锚点变化时提示差异(DecisionDiff)。
      final decision = _decisionOf(mediaId);
      if (decision != null) {
        final decidedAnchor = _anchorOfCandidate(decision.candidateId);
        final newAnchor = evaluated.bestAnchor;
        if (newAnchor != null && decidedAnchor != newAnchor) {
          diffs.add(DecisionDiff(
            mediaId: mediaId,
            decidedAnchor: decidedAnchor,
            newAnchor: newAnchor,
            note: '算法重算后最优锚点变化,已保存的用户决定保持不变',
          ));
        }
      }
    }

    final result = MatchRunResult(
      tripId: tripId,
      analysisRunId: runId,
      candidatesCreated: created,
      autoSelectableMediaIds: autoSelectable,
      diffs: diffs,
    );
    jobs.complete(job.jobId, resultJson: jsonOf(result.toJson()));
    return result;
  }

  /// recordDecision(M3 §4):保存/更新某媒体的匹配决定。
  /// 同一媒体决定唯一;更新走 revision+1 与 expectedRevision 乐观并发;
  /// 同 requestId 同输入幂等,同 requestId 不同输入拒绝。
  MatchDecision recordDecision(
    String tripId,
    String mediaId,
    DecisionInput input,
    CommandContext ctx,
  ) {
    final mediaRows = adb.rows('SELECT * FROM media_asset WHERE id = ?', [mediaId]);
    if (mediaRows.isEmpty) throw InvalidInput('媒体不存在: $mediaId');
    if (input.candidateId != null) {
      final c = adb.rows(
          'SELECT * FROM match_candidate WHERE id = ? AND media_id = ?',
          [input.candidateId, mediaId]);
      if (c.isEmpty) {
        throw InvalidInput('候选不存在或不属于该媒体',
            {'candidateId': input.candidateId, 'mediaId': mediaId});
      }
    }

    final inputHash = _stableHash(jsonEncode({
      'op': 'match.decision',
      'tripId': tripId,
      'mediaId': mediaId,
      'decision': input.decision.name,
      'candidateId': input.candidateId,
      'chosenLat': input.chosenLat,
      'chosenLng': input.chosenLng,
      'chosenPlace': input.chosenPlace,
      'source': input.source.name,
    }));
    final done = _completedResult(ctx.requestId, inputHash);
    if (done != null) return MatchDecision.fromJson(dbJsonMap(done));

    final existing = _decisionOf(mediaId);
    if (existing != null) {
      final expected = ctx.expectedRevision;
      if (expected != null && expected != existing.revision) {
        throw ConflictError(existing.revision);
      }
    }
    final ts = now();
    return adb.transaction(() {
      _dedupeBegin(ctx.requestId, inputHash);
      if (existing == null) {
        adb.db.execute('''
          INSERT INTO match_decision (id, trip_id, media_id, candidate_id, decision,
            chosen_lat, chosen_lng, chosen_place, source, revision, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
        ''', [
          newId('mdec'), tripId, mediaId, input.candidateId, input.decision.name,
          input.chosenLat, input.chosenLng, input.chosenPlace, input.source.name,
          ts, ts,
        ]);
      } else {
        adb.db.execute('''
          UPDATE match_decision SET trip_id = ?, candidate_id = ?, decision = ?,
            chosen_lat = ?, chosen_lng = ?, chosen_place = ?, source = ?,
            revision = revision + 1, updated_at = ?
          WHERE media_id = ?
        ''', [
          tripId, input.candidateId, input.decision.name,
          input.chosenLat, input.chosenLng, input.chosenPlace, input.source.name,
          ts, mediaId,
        ]);
      }
      final row = adb
          .rows('SELECT * FROM match_decision WHERE media_id = ?', [mediaId]).first;
      final d = MatchDecision.fromRow(row);
      _dedupeComplete(ctx.requestId, jsonOf(d.toJson()));
      return d;
    });
  }

  // -------------------------------------------------------------------------
  // 评估(M3 §5 匹配规则与拒绝条件)
  // -------------------------------------------------------------------------

  _Evaluated _evaluate(
    Map<String, Object?> media,
    String tripId,
    List<Map<String, Object?>> stays,
    List<Map<String, Object?>> gaps,
    (int?, int?) tripSpan,
  ) {
    final mediaId = media['id'] as String;
    final timeStatus = media['time_status'] as String;
    final t = dbInt(media['normalized_time_utc']) ?? dbInt(media['original_time_utc']);
    final exifLat = dbDouble(media['original_lat']);
    final exifLng = dbDouble(media['original_lng']);
    final hasExif = exifLat != null && exifLng != null;

    _NewCandidate rejected(String reason, {String? anchorKind, String? anchorId}) =>
        _NewCandidate(
          anchorKind: anchorKind ?? 'stay',
          anchorId: anchorId,
          method: hasExif ? 'exif_and_track' : 'time_only',
          confidence: 0,
          evidence: {'mediaId': mediaId, 't': t, 'hasExif': hasExif},
          rejectReason: reason,
        );

    if (t == null) {
      return _Evaluated([rejected('time_unknown')], false, null);
    }
    if (timeStatus == 'ambiguous') {
      // 时区不明且存在多个可能行程(扫描阶段已判定)。
      return _Evaluated([rejected('time_ambiguous')], false, null);
    }
    for (final g in gaps) {
      final start = dbInt(g['start_utc'])!;
      final end = dbInt(g['end_utc']);
      final inGap = end == null ? t >= start : (t >= start && t <= end);
      if (inGap) {
        return _Evaluated(
            [rejected('time_in_gap', anchorKind: 'stay')], false, null);
      }
    }
    final (spanStart, spanEnd) = tripSpan;
    if ((spanStart != null && t < spanStart) || (spanEnd != null && t > spanEnd)) {
      return _Evaluated([rejected('time_outside_recording')], false, null);
    }

    // 轨迹支持:最近原始点(时间差)与最佳停留窗口。
    final nearest = _nearestPoint(tripId, t);
    final pointTimeDelta = nearest == null
        ? null
        : (dbInt(nearest['captured_at_utc'])! - t).abs();
    final pointWithinTime =
        nearest != null && pointTimeDelta! <= config.maxTimeDeltaMs;

    Map<String, Object?>? bestStayByTime;
    var bestStayDt = -1;
    for (final s in stays) {
      final arrival = dbInt(s['arrival_utc'])!;
      final departure = dbInt(s['departure_utc']) ?? 0x7FFFFFFFFFFFFFFF;
      final dt = t < arrival
          ? arrival - t
          : (t > departure ? t - departure : 0);
      if (bestStayByTime == null || dt < bestStayDt) {
        bestStayByTime = s;
        bestStayDt = dt;
      }
    }
    final stayWithinTime =
        bestStayByTime != null && bestStayDt <= config.maxTimeDeltaMs;

    if (stays.isEmpty && nearest == null) {
      return _Evaluated([rejected('no_track_data')], false, null);
    }

    final out = <_NewCandidate>[];

    if (hasExif) {
      // EXIF 坐标与有效轨迹共同支持(优先路径)。
      Map<String, Object?>? bestStayByLocation;
      var bestStayDist = -1.0;
      for (final s in stays) {
        final d = haversineM(
            exifLat, exifLng, dbDouble(s['center_lat'])!, dbDouble(s['center_lng'])!);
        if (bestStayByLocation == null || d < bestStayDist) {
          bestStayByLocation = s;
          bestStayDist = d;
        }
      }
      final locationMatchesStay =
          bestStayByLocation != null && bestStayDist <= config.maxDistanceM;
      final pointDist = nearest == null || dbDouble(nearest['lat']) == null
          ? null
          : haversineM(exifLat, exifLng,
              dbDouble(nearest['lat'])!, dbDouble(nearest['lng'])!);
      final locationMatchesPoint =
          pointDist != null && pointDist <= config.maxDistanceM;

      if (locationMatchesStay) {
        final s = bestStayByLocation;
        final sameAsTimeBest = identical(bestStayByTime, s);
        final timeOk = stayWithinTime && sameAsTimeBest;
        if (timeOk) {
          out.add(_stayCandidate(s, t, bestStayDt, bestStayDist, 'exif_and_track',
              _confidence(true, bestStayDt, bestStayDist), null));
        } else if (pointWithinTime && !locationMatchesPoint) {
          // 时间指向轨迹位置,坐标指向另一个停留,两者相距远:无法由数据解释。
          out.add(_stayCandidate(s, t, bestStayDt, bestStayDist, 'exif_and_track',
              _confidence(true, bestStayDt, bestStayDist), 'time_location_conflict'));
        } else {
          out.add(_stayCandidate(s, t, bestStayDt, bestStayDist, 'exif_and_track',
              _confidence(true, bestStayDt, bestStayDist), 'low_confidence'));
        }
      } else if (locationMatchesPoint && pointWithinTime) {
        out.add(_pointCandidate(nearest, t, pointTimeDelta, pointDist,
            'exif_and_track', _confidence(true, pointTimeDelta, pointDist), null));
      } else if (pointWithinTime) {
        // 时间可对上轨迹,坐标却远离轨迹且无停留可以解释 → 冲突(A08)。
        out.add(_pointCandidate(nearest, t, pointTimeDelta, pointDist,
            'exif_and_track', 0, 'time_location_conflict'));
      } else if (stayWithinTime) {
        // 时间贴近停留但坐标远离一切:坐标无法解释。
        out.add(_stayCandidate(bestStayByTime, t, bestStayDt, bestStayDist,
            'exif_and_track', 0, 'time_location_conflict'));
      } else {
        out.add(rejected(
          pointDist != null || bestStayDist >= 0
              ? 'distance_exceeds_threshold'
              : 'time_delta_exceeds_threshold',
          anchorKind: 'point',
          anchorId: nearest?['id'] as String?,
        ));
      }
    } else {
      // 无 EXIF:可信拍摄时间对应的停留位置(其次路径)。
      if (stayWithinTime) {
        out.add(_stayCandidate(bestStayByTime, t, bestStayDt, null, 'time_only',
            _confidence(false, bestStayDt, null), null));
      } else if (pointWithinTime) {
        out.add(_pointCandidate(nearest, t, pointTimeDelta, null, 'time_only',
            _confidence(false, pointTimeDelta, null), null));
      } else {
        out.add(rejected(
          nearest == null ? 'no_track_data' : 'time_delta_exceeds_threshold',
          anchorKind: 'point',
          anchorId: nearest?['id'] as String?,
        ));
      }
    }

    // 低置信:不自动选定,但保留候选与原因供手动选择。
    var autoSelectable = false;
    _NewCandidate? best;
    final adjusted = <_NewCandidate>[];
    for (final c in out) {
      if (c.rejectReason == null && c.confidence < config.minConfidence) {
        adjusted.add(c.withReject('low_confidence'));
      } else {
        adjusted.add(c);
        if (c.rejectReason == null && (best == null || c.confidence > best.confidence)) {
          best = c;
        }
      }
    }
    String? bestAnchor;
    if (best != null) {
      autoSelectable = true;
      bestAnchor = '${best.anchorKind}:${best.anchorId}';
    } else {
      final first = adjusted.first;
      bestAnchor =
          first.anchorId != null ? '${first.anchorKind}:${first.anchorId}' : null;
    }
    return _Evaluated(adjusted, autoSelectable, bestAnchor);
  }

  /// 置信度:EXIF 与轨迹共同支持 0.6 起步;仅时间支持 0.35 起步。
  double _confidence(bool exifSupported, int timeDeltaMs, double? distance) {
    final timeScore =
        (1 - timeDeltaMs / config.maxTimeDeltaMs).clamp(0.0, 1.0).toDouble();
    if (exifSupported) {
      final distScore = distance == null
          ? 0.5
          : (1 - distance / config.maxDistanceM).clamp(0.0, 1.0).toDouble();
      return (0.6 + 0.25 * timeScore + 0.15 * distScore).clamp(0.0, 1.0).toDouble();
    }
    return (0.35 + 0.35 * timeScore).clamp(0.0, 1.0).toDouble();
  }

  _NewCandidate _stayCandidate(
    Map<String, Object?> s,
    int t,
    int timeDeltaMs,
    double? distance,
    String method,
    double confidence,
    String? rejectReason,
  ) {
    return _NewCandidate(
      anchorKind: 'stay',
      anchorId: s['id'] as String,
      anchorLat: dbDouble(s['center_lat']),
      anchorLng: dbDouble(s['center_lng']),
      method: method,
      timeDeltaMs: timeDeltaMs,
      distance: distance != null && distance < 0 ? null : distance,
      confidence: confidence,
      evidence: {
        't': t,
        'stayId': s['id'],
        'stayArrival': dbInt(s['arrival_utc']),
        'stayDeparture': dbInt(s['departure_utc']),
        'stayOpen': dbInt(s['is_open']) == 1,
      },
      rejectReason: rejectReason,
    );
  }

  _NewCandidate _pointCandidate(
    Map<String, Object?> p,
    int t,
    int timeDeltaMs,
    double? distance,
    String method,
    double confidence,
    String? rejectReason,
  ) {
    return _NewCandidate(
      anchorKind: 'point',
      anchorId: p['id'] as String,
      anchorLat: dbDouble(p['lat']),
      anchorLng: dbDouble(p['lng']),
      method: method,
      timeDeltaMs: timeDeltaMs,
      distance: distance,
      confidence: confidence,
      evidence: {
        't': t,
        'pointId': p['id'],
        'capturedAt': dbInt(p['captured_at_utc']),
      },
      rejectReason: rejectReason,
    );
  }

  // -------------------------------------------------------------------------
  // 持久化与查询辅助
  // -------------------------------------------------------------------------

  /// 持久化候选:同 (media, anchor, run, reject) 已存在则跳过(幂等不堆积);
  /// 本轮没有再出现、且未被任何决定引用的旧候选删除。
  /// [tripId] 是本轮匹配的目标旅行:候选归属目标旅行,而不是媒体所有者——
  /// 手动导入(trip_id NULL)或跨旅行引用的媒体,此前会把候选挂到 ''/别的
  /// 旅行,下游 M4 按 c.trip_id 过滤永远看不到;清理同样只作用于本旅行。
  int _persistForMedia(
      String tripId, String mediaId, String? runId, List<_NewCandidate> list) {
    var created = 0;
    adb.transaction(() {
      final existing = adb.rows(
          'SELECT * FROM match_candidate WHERE media_id = ? AND trip_id = ?',
          [mediaId, tripId]);
      final decidedCandidateIds = adb
          .rows(
              'SELECT candidate_id FROM match_decision WHERE candidate_id IS NOT NULL')
          .map((r) => r['candidate_id'] as String)
          .toSet();

      final keepKeys = <String>{};
      for (final c in list) {
        final key = '${c.anchorKind}:${c.anchorId}:${runId ?? ''}:${c.rejectReason ?? ''}';
        keepKeys.add(key);
        final dup = existing.any((e) =>
            e['anchor_kind'] == c.anchorKind &&
            e['anchor_id'] == c.anchorId &&
            (e['analysis_run_id'] ?? '') == (runId ?? '') &&
            (e['reject_reason'] ?? '') == (c.rejectReason ?? ''));
        if (!dup) {
          adb.db.execute('''
            INSERT INTO match_candidate (id, trip_id, media_id, analysis_run_id,
              anchor_kind, anchor_id, method, time_delta_ms, distance, confidence,
              evidence, reject_reason, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ''', [
            newId('mcan'),
            tripId,
            mediaId,
            runId,
            c.anchorKind,
            c.anchorId,
            c.method,
            c.timeDeltaMs,
            c.distance,
            c.confidence,
            jsonOf({...c.evidence, 'mediaId': mediaId}),
            c.rejectReason,
            now(),
          ]);
          created++;
        }
      }
      for (final e in existing) {
        final key =
            '${e['anchor_kind']}:${e['anchor_id'] ?? ''}:${e['analysis_run_id'] ?? ''}:${e['reject_reason'] ?? ''}';
        if (!keepKeys.contains(key) &&
            !decidedCandidateIds.contains(e['id'] as String)) {
          adb.db.execute('DELETE FROM match_candidate WHERE id = ?', [e['id']]);
        }
      }
    });
    return created;
  }

  List<Map<String, Object?>> _targetMedias(String tripId, List<String> onlyMediaIds) {
    if (onlyMediaIds.isNotEmpty) {
      final marks = List.filled(onlyMediaIds.length, '?').join(',');
      return adb.rows('SELECT * FROM media_asset WHERE id IN ($marks)', onlyMediaIds);
    }
    return adb.rows('SELECT * FROM media_asset WHERE trip_id = ? ORDER BY id', [tripId]);
  }

  Map<String, Object?>? _nearestPoint(String tripId, int t) {
    final rows = adb.rows('''
      SELECT id, lat, lng, captured_at_utc FROM raw_track_point
      WHERE trip_id = ? AND lat IS NOT NULL
      ORDER BY ABS(captured_at_utc - ?) ASC LIMIT 1
    ''', [tripId, t]);
    return rows.isEmpty ? null : rows.first;
  }

  /// 旅行记录范围:actual/planned 与原始点跨度的并集(导入旅行的 actual 为
  /// 点状,以原始点跨度兜底更符合"时间是否在记录范围内"的语义)。
  (int?, int?) _tripSpan(String tripId) {
    final t = adb.rows(
        'SELECT actual_start_utc, actual_end_utc, planned_start_utc, planned_end_utc '
        'FROM trip WHERE id = ?',
        [tripId]);
    if (t.isEmpty) return (null, null);
    final p = adb.rows(
        'SELECT MIN(captured_at_utc) AS s, MAX(captured_at_utc) AS e '
        'FROM raw_track_point WHERE trip_id = ?',
        [tripId]).first;
    final bounds = [
      dbInt(t.first['actual_start_utc']) ?? dbInt(t.first['planned_start_utc']),
      dbInt(t.first['actual_end_utc']) ?? dbInt(t.first['planned_end_utc']),
      dbInt(p['s']),
      dbInt(p['e']),
    ].whereType<int>().toList();
    if (bounds.isEmpty) return (null, null);
    bounds.sort();
    return (bounds.first, bounds.last);
  }

  MatchDecision? _decisionOf(String mediaId) {
    final rows =
        adb.rows('SELECT * FROM match_decision WHERE media_id = ?', [mediaId]);
    return rows.isEmpty ? null : MatchDecision.fromRow(rows.first);
  }

  String? _anchorOfCandidate(String? candidateId) {
    if (candidateId == null) return null;
    final rows = adb.rows(
        'SELECT anchor_kind, anchor_id FROM match_candidate WHERE id = ?',
        [candidateId]);
    if (rows.isEmpty) return null;
    final kind = dbText(rows.first['anchor_kind']);
    final id = dbText(rows.first['anchor_id']);
    if (kind == null || id == null) return null;
    return '$kind:$id';
  }

  // -------------------------------------------------------------------------
  // 命令幂等(m3_cmd_dedupe)
  // -------------------------------------------------------------------------

  static int _stableHashBytes(List<int> bytes) {
    var h = 0xcbf29ce484222325;
    for (final b in bytes) {
      h ^= b;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return h;
  }

  String _stableHash(String s) => _stableHashBytes(utf8.encode(s)).toRadixString(16);

  String _mediaKey(List<String>? mediaIds) =>
      mediaIds == null || mediaIds.isEmpty
          ? 'all'
          : (mediaIds.toSet().toList()..sort()).join(',');

  String? _completedResult(String requestId, String inputHash) {
    final rows = adb.rows(
        'SELECT input_hash, result_json FROM m3_cmd_dedupe WHERE request_id = ?',
        [requestId]);
    if (rows.isEmpty) return null;
    if (rows.first['input_hash'] as String != inputHash) {
      throw InvalidInput('同一 requestId 被复用于不同输入', {'requestId': requestId});
    }
    return dbText(rows.first['result_json']);
  }

  void _dedupeBegin(String requestId, String inputHash) {
    adb.db.execute(
        'INSERT OR IGNORE INTO m3_cmd_dedupe (request_id, input_hash, result_json, created_at) '
        'VALUES (?, ?, NULL, ?)',
        [requestId, inputHash, now()]);
  }

  void _dedupeComplete(String requestId, String resultJson) {
    adb.db.execute(
        'UPDATE m3_cmd_dedupe SET result_json = ? WHERE request_id = ? AND result_json IS NULL',
        [resultJson, requestId]);
  }
}
