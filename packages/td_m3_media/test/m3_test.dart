/// M3 测试:扫描与授权、读取、托管复制协议、匹配规则(A07/A08/A09/A10)、
/// 决定幂等与重算保护、分页。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:td_core/td_core.dart';
import 'package:td_m3_media/td_m3_media.dart';
import 'package:test/test.dart';

import 'test_helper.dart';

void main() {
  group('权限与扫描', () {
    test('capabilities 直接来自适配器', () {
      final h = Harness();
      addTearDown(h.dispose);
      expect(h.m3.permissions.getCapabilities().scope, AlbumScope.all);
      h.photos.capabilities = const MediaCapabilities(
          scope: AlbumScope.selected,
          canReadLocation: false,
          canReselect: true);
      final caps = h.m3.permissions.getCapabilities();
      expect(caps.scope, AlbumScope.selected);
      expect(caps.canReadLocation, isFalse);
    });

    test('全量授权扫描:入库、缩略图、汇总与事件', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t, lat: 30.0, lng: 120.0);
      h.photos.addAsset('a2', capturedAtUtc: t + minute, lat: 30.0, lng: 120.0);
      h.photos
          .addAsset('a3', capturedAtUtc: t + 2 * minute, lat: 30.0, lng: 120.0);

      final ref = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();

      final summary = h.m3.index.scanSummary(ref.jobId)!;
      expect(summary.scope, AlbumScope.all);
      expect(summary.coverageNote, 'all');
      expect(summary.newAssets, 3);
      expect(summary.assetsSeen, 3);
      expect(summary.byAvailability[MediaAvailability.localAccessible], 3);
      final items = h.m3.query.list(MediaFilter(tripId: trip)).items;
      expect(items.length, 3);
      expect(items.every((i) => i.hasThumbnail), isTrue, reason: '本地可读资产生成缩略图');
      expect(
        h.events.where((e) => e.kind == AppEvent.mediaIndexed).length,
        greaterThanOrEqualTo(1),
      );
    });

    test('部分授权如实上报,不报成"没有照片"(A09)', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.photos.addAsset('a2', capturedAtUtc: t + minute);
      h.photos.capabilities = const MediaCapabilities(
          scope: AlbumScope.selected, canReadLocation: true, canReselect: true);
      h.photos.selectedIds.add('a2');

      final ref = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();

      final summary = h.m3.index.scanSummary(ref.jobId)!;
      expect(summary.scope, AlbumScope.selected);
      expect(summary.coverageNote, 'selected_only');
      expect(summary.newAssets, 1, reason: '仅选中的照片可见');
      expect(summary.assetsSeen, 1);
    });

    test('无授权:汇总为 no_access,不误报空相册语义', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      h.photos.capabilities = const MediaCapabilities(
          scope: AlbumScope.none, canReadLocation: false, canReselect: false);
      final ref = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final summary = h.m3.index.scanSummary(ref.jobId)!;
      expect(summary.scope, AlbumScope.none);
      expect(summary.coverageNote, 'no_access');
      expect(summary.newAssets, 0);
    });

    test('重复扫描幂等:同 platform_asset_id 只更新不新建', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final ref2 = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final summary = h.m3.index.scanSummary(ref2.jobId)!;
      expect(summary.newAssets, 0);
      expect(summary.updatedAssets, 1);
      expect(h.m3.query.list(MediaFilter(tripId: trip)).items.length, 1);
    });

    test('可用性三态如实区分:cloudOnly / missing / permissionLost', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('cloud',
          capturedAtUtc: t, availability: MediaAvailability.cloudOnly);
      h.photos.addAsset('gone',
          capturedAtUtc: t + minute, availability: MediaAvailability.missing);
      h.photos.localFailReasons['lost'] = 'permissionLost';
      h.photos.addAsset('lost',
          capturedAtUtc: t + 2 * minute,
          availability: MediaAvailability.localAccessible);

      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();

      final byRef = {
        for (final i in h.m3.query.list(MediaFilter(tripId: trip)).items)
          i.platformAssetId!: i,
      };
      expect(byRef['cloud']!.availability, MediaAvailability.cloudOnly);
      expect(byRef['gone']!.availability, MediaAvailability.missing);
      expect(byRef['lost']!.availability, MediaAvailability.permissionLost,
          reason: '读取时权限失败按 permissionLost 记录');
    });

    test('时间未知与跨旅行歧义如实标记', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('no-time');
      h.photos.addAsset('amb', capturedAtUtc: t, timeAmbiguous: true);

      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();

      final items = h.m3.query.list(MediaFilter(tripId: trip)).items;
      final byRef = {for (final i in items) i.platformAssetId!: i};
      expect(byRef['no-time']!.timeStatus, MediaTimeStatus.unknown);
      expect(byRef['amb']!.timeStatus, MediaTimeStatus.ambiguous);
    });

    test('旅行范围外的资产跳过;已删除旅行跳过', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('in', capturedAtUtc: t);
      h.photos.addAsset('out', capturedAtUtc: day + 3 * 24 * 60 * minute);

      final ref = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final summary = h.m3.index.scanSummary(ref.jobId)!;
      expect(summary.newAssets, 1);
      expect(summary.skippedOutsideRange, 1);

      final deleted = h.newTrip('已删除', deleted: true);
      expect(
        () => h.m3.index.scan(tripId: deleted, ctx: h.ctx()),
        throwsA(isA<InvalidStateError>()),
      );
    });

    test('进行中的旅行不被 planned_end 截断:计划结束后的照片仍入库', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('进行中');
      // 已越过计划结束时间但旅行尚未结束:实际结束时间为 NULL。
      h.adb.db.execute(
          'UPDATE trip SET planned_end_utc = ?, actual_end_utc = NULL WHERE id = ?',
          [day + 12 * 60 * minute, trip]);
      h.photos.addAsset('during', capturedAtUtc: day + 10 * 60 * minute);
      h.photos.addAsset('after-plan', capturedAtUtc: day + 15 * 60 * minute);

      final ref = h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final summary = h.m3.index.scanSummary(ref.jobId)!;
      expect(summary.newAssets, 2,
          reason: '计划结束之后拍的照片仍属于进行中的旅行,不得按 planned_end 截断');
      expect(summary.skippedOutsideRange, 0);
    });

    test('手动选择不受扫描授权限制;相机偏移校正保留原始时间(A07)', () {
      final h = Harness();
      addTearDown(h.dispose);
      h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('picked', capturedAtUtc: t);
      h.photos.capabilities = const MediaCapabilities(
          scope: AlbumScope.none, canReadLocation: false, canReselect: true);

      final picked = h.m3.index.importSelection(['picked']);
      expect(picked.length, 1, reason: '系统选择器的选择本身就是一次授权');
      expect(picked.first.sourceKind, MediaSourceKind.manualPick);

      final corrected = h.m3.index.correctCameraOffset(
          mediaIds: [picked.first.id], offsetMs: 90 * minute);
      expect(corrected, 1);
      final after = h.m3.index.assetById(picked.first.id)!;
      expect(after.normalizedTimeUtc, t + 90 * minute);
      expect(after.originalTimeUtc, t, reason: '原始时间不可改写');
    });
  });

  group('列表分页', () {
    test('游标翻页无重无漏;可用性过滤', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      for (var i = 0; i < 12; i++) {
        h.photos.addAsset('a$i', capturedAtUtc: t + i * minute);
      }
      h.photos.addAsset('cloud',
          capturedAtUtc: t + 100 * minute,
          availability: MediaAvailability.cloudOnly);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();

      final seen = <String>[];
      var page = h.m3.query.list(MediaFilter(tripId: trip), limit: 5);
      seen.addAll(page.items.map((i) => i.id));
      while (page.hasMore) {
        page = h.m3.query
            .list(MediaFilter(tripId: trip), cursor: page.nextCursor, limit: 5);
        seen.addAll(page.items.map((i) => i.id));
      }
      expect(seen.length, 13);
      expect(seen.toSet().length, 13);

      final cloudOnly = h.m3.query.list(
          MediaFilter(tripId: trip, availability: MediaAvailability.cloudOnly));
      expect(cloudOnly.items.length, 1);
      expect(cloudOnly.items.first.availability, MediaAvailability.cloudOnly);
    });
  });

  group('读取', () {
    test('托管副本优先:撤权后已存副本仍可看(A09)', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      h.m3.storage.ensureManagedCopy([media.id]);
      h.drainJobs();
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);

      // 撤权:平台读不到,但托管副本不受影响。
      h.photos.localFailReasons['a1'] = 'permissionLost';
      setAvailability(h, media.id, MediaAvailability.permissionLost);
      final thumb = h.m3.reader.thumbnail(media.id);
      expect(thumb.isOriginal, isFalse);
      final original = h.m3.reader.original(media.id);
      expect(original.isOriginal, isTrue);
      expect(original.fromManagedCopy, isTrue);
    });

    test('云端原图:策略区分允许与否,顺带落托管副本', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('cloud1',
          capturedAtUtc: t, availability: MediaAvailability.cloudOnly);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      expect(
        () => h.m3.reader.original(media.id),
        throwsA(isA<NetworkUnavailable>()),
        reason: '默认不允许网络,不因应用联网而默认下载',
      );
      final fetched = h.m3.reader.original(media.id,
          networkPolicy: NetworkPolicy.allow,
          saveManagedCopyOnCloudFetch: true);
      expect(fetched.isOriginal, isTrue);
      expect(fetched.source, 'platformCloud');
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);
    });

    test('missing 与 permissionLost 各自如实报错;缩略图降级明确标记', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      // 先在可读状态建立缩略图，再模拟原文件删除/权限撤销。
      h.photos.addAsset('gone', capturedAtUtc: t);
      h.photos.addAsset('lost', capturedAtUtc: t + minute);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final items = h.m3.query.list(MediaFilter(tripId: trip)).items;
      final byRef = {for (final i in items) i.platformAssetId!: i};
      setAvailability(h, byRef['gone']!.id, MediaAvailability.missing);
      setAvailability(h, byRef['lost']!.id, MediaAvailability.permissionLost);

      expect(
        () => h.m3.reader.original(byRef['gone']!.id),
        throwsA(isA<SourceUnavailable>()
            .having((e) => e.details['reason'], 'reason', 'missing')),
      );
      expect(
        () => h.m3.reader.original(byRef['lost']!.id),
        throwsA(isA<SourceUnavailable>()
            .having((e) => e.details['reason'], 'reason', 'permissionLost')),
      );
      // 仅有缩略图时:明确"非原图",不冒充成功。
      final degraded =
          h.m3.reader.original(byRef['gone']!.id, allowThumbnailFallback: true);
      expect(degraded.isOriginal, isFalse);
      expect(degraded.note, contains('thumbnail_only'));
    });

    group('B02 缩略图缓存清除后重建', () {
      test('删除 thumb 文件后从托管原图重建并回写', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.newTrip('杭州慢游');
        final t = day + 10 * 60 * minute;
        h.photos.addAsset('b02a', capturedAtUtc: t);
        h.m3.index.scan(tripId: trip, ctx: h.ctx());
        h.drainJobs();
        final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;
        h.m3.storage.ensureManagedCopy([media.id]);
        h.drainJobs();

        // 首次读取生成缩略图缓存。
        final first = h.m3.reader.thumbnail(media.id);
        expect(first.source, 'thumbFile');
        final thumbFile = File(h.m3.files.thumbPath(media.id));
        expect(thumbFile.existsSync(), isTrue);

        // 模拟 M6 清理缩略图缓存：删掉 thumb 文件。
        thumbFile.deleteSync();
        expect(thumbFile.existsSync(), isFalse);

        // 重建：从托管原图恢复并回写缓存文件。
        final rebuilt = h.m3.reader.thumbnail(media.id);
        expect(rebuilt.isOriginal, isFalse);
        expect(rebuilt.source, 'managedCopy');
        expect(thumbFile.existsSync(), isTrue);
        // 再次读取命中缓存。
        expect(h.m3.reader.thumbnail(media.id).source, 'thumbFile');
      });

      test('托管原图缺失但平台可读时从平台重建', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.newTrip('杭州慢游');
        final t = day + 10 * 60 * minute;
        h.photos.addAsset('b02b', capturedAtUtc: t);
        h.m3.index.scan(tripId: trip, ctx: h.ctx());
        h.drainJobs();
        final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;
        // 不做托管复制，直接删 thumb（扫描时生成的）。
        final thumbFile = File(h.m3.files.thumbPath(media.id));
        if (thumbFile.existsSync()) thumbFile.deleteSync();
        final rebuilt = h.m3.reader.thumbnail(media.id);
        expect(rebuilt.isOriginal, isFalse);
        expect(rebuilt.source, 'platformLocal');
        expect(thumbFile.existsSync(), isTrue);
      });

      test('所有来源均缺失时抛 SourceUnavailable', () {
        final h = Harness();
        addTearDown(h.dispose);
        final trip = h.newTrip('杭州慢游');
        final t = day + 10 * 60 * minute;
        h.photos.addAsset('b02c', capturedAtUtc: t);
        h.m3.index.scan(tripId: trip, ctx: h.ctx());
        h.drainJobs();
        final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;
        final thumbFile = File(h.m3.files.thumbPath(media.id));
        if (thumbFile.existsSync()) thumbFile.deleteSync();
        // 平台也读不到。
        h.photos.localFailReasons['b02c'] = 'missing';
        setAvailability(h, media.id, MediaAvailability.permissionLost);
        expect(
          () => h.m3.reader.thumbnail(media.id),
          throwsA(isA<SourceUnavailable>()),
        );
      });
    });
  });

  group('托管复制协议', () {
    test('queued→copying→ready 全链;ready 文件落位且事件顺序正确', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      final states = <String>[];
      h.bus.subscribe((e) {
        if (e.kind == AppEvent.mediaCopyStateChanged &&
            e.entityId == media.id) {
          states.add((e.payload['state'] as String?) ?? '');
        }
      });
      h.m3.storage.ensureManagedCopy([media.id]);
      h.drainJobs();

      expect(states, ['queued', 'copying', 'ready']);
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);
      final managed = h.m3.storage.managedBy(media.id)!;
      final file = File('${h.tempRoot.path}/${managed.relativePath}');
      expect(file.existsSync(), isTrue);
      expect(file.readAsBytesSync(), utf8.encode('local-bytes-of-a1'));
    });

    test('哈希不符失败可重试:修正源后 ready(A10)', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      // 破坏已记录哈希,模拟源内容与记录不符。
      h.adb.db.execute(
          "UPDATE media_asset SET content_hash = 'tampered' WHERE id = ?",
          [media.id]);
      h.m3.storage.ensureManagedCopy([media.id]);
      h.drainJobs();
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.failed);
      expect(
          h.m3.storage.managedBy(media.id)!.error, contains('hash mismatch'));

      // 恢复正确哈希(如重新扫描)后重试成功。
      final bytes = utf8.encode('local-bytes-of-a1');
      final digest = _sha256Of(bytes);
      h.adb.db.execute('UPDATE media_asset SET content_hash = ? WHERE id = ?',
          [digest, media.id]);
      h.m3.storage.ensureManagedCopy([media.id]);
      h.drainJobs();
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);
    });

    test('空间不足:如实失败并停止;释放后可恢复(A10)', () {
      var freeBytes = 1 << 30;
      final h = Harness();
      addTearDown(h.dispose);
      // 装配带空间检查的模块(同一数据库与适配器)。
      final m3 = M3MediaModule(
        adb: h.adb,
        bus: h.bus,
        adapter: h.photos,
        filesRootDir: h.tempRoot.path,
        clock: () => h.nowMs,
        freeBytesChecker: () => freeBytes,
      );
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      m3.index.scan(tripId: trip);
      while (m3.runOnePendingJob()) {}
      final media = m3.query.list(MediaFilter(tripId: trip)).items.first;

      m3.storage.ensureManagedCopy([media.id]);
      freeBytes = 1; // 空间不足
      m3.runOnePendingJob();
      expect(m3.storage.stateOf(media.id), ManagedCopyState.failed);

      freeBytes = 1 << 30; // 空间恢复
      m3.storage.ensureManagedCopy([media.id]);
      while (m3.runOnePendingJob()) {}
      expect(m3.storage.stateOf(media.id), ManagedCopyState.ready);
    });

    test('recoverCopyIntegrity:临时文件清理、已移动未记账补 ready、丢文件如实失败', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      // 1) 孤立临时文件。
      File('${h.tempRoot.path}/tmp/orphan.part')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);

      // 2) "已移动但未更新库":文件已在 media/ 下,库仍 copying。
      final bytes = utf8.encode('local-bytes-of-a1');
      final rel = 'media/${media.id}.jpg';
      File('${h.tempRoot.path}/$rel').writeAsBytesSync(bytes);
      h.adb.db.execute(
          "INSERT INTO managed_media (media_id, relative_path, content_hash, byte_size, copy_state, updated_at) "
          "VALUES (?, ?, '', 0, 'copying', ?)",
          [media.id, rel, h.nowMs]);

      final report = h.m3.storage.recoverCopyIntegrity();
      expect(report.orphanTempFilesDeleted, isNotEmpty);
      expect(report.promotedToReady, [media.id]);
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);

      // 3) ready 但文件丢失 → 如实失败。
      File('${h.tempRoot.path}/$rel').deleteSync();
      final report2 = h.m3.storage.recoverCopyIntegrity();
      expect(report2.markedFailed, [media.id]);
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.failed);
    });

    test('复制落盘内容回读校验:写盘损坏按失败处理,不产生损坏 ready 副本', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;

      // 写盘损坏注入:落盘字节与源不一致(模拟掉电/坏块导致的写盘损坏)。
      final storage = MediaStorage(
        adb: h.adb,
        jobs: h.m3.jobs,
        bus: h.bus,
        adapter: h.photos,
        files: _CorruptingFiles(h.tempRoot.path),
        clock: () => h.nowMs,
        cloudFetchAllowed: false,
      );
      storage.ensureManagedCopy([media.id]);
      final job = h.m3.jobs.claimNext(kind: MediaStorage.jobKind)!;
      final result = storage.executeCopy(job);

      expect(result.failed, hasLength(1));
      expect(result.ready, isEmpty);
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.failed);
      expect(h.m3.storage.managedBy(media.id)!.error, contains('hash mismatch'),
          reason: '回读哈希必须基于落盘内容,内存哈希发现不了写盘损坏');
      expect(
          File(h.m3.files.mediaFilePath('media/${media.id}.jpg')).existsSync(),
          isFalse,
          reason: '损坏副本不得被移动为 ready');
    });

    test('recover 重排的条目经 ensureManagedCopy 续传至 ready', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final media = h.m3.query.list(MediaFilter(tripId: trip)).items.first;
      // 托管副本是惰性创建的:先建立 ready 副本。
      h.m3.storage.ensureManagedCopy([media.id]);
      h.drainJobs();
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);

      // 模拟复制中断:状态 copying、文件未落位。
      h.adb.db.execute(
          "UPDATE managed_media SET copy_state = 'copying' WHERE media_id = ?",
          [media.id]);
      File(h.m3.files.mediaFilePath('media/${media.id}.jpg')).deleteSync();

      final report = h.m3.storage.recoverCopyIntegrity();
      expect(report.resetToQueued, [media.id]);
      // 接线语义:重排条目续传复制任务(与 AppRuntime.bootstrap 一致)。
      h.m3.storage.ensureManagedCopy(report.resetToQueued);
      h.drainJobs();
      expect(h.m3.storage.stateOf(media.id), ManagedCopyState.ready);
      expect(
          File(h.m3.files.mediaFilePath('media/${media.id}.jpg')).existsSync(),
          isTrue);
    });

    test('执行中取消:提交前复核,未完成条目不假报成功(A14 语义)', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.photos.addAsset('a2', capturedAtUtc: t + minute);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final items = h.m3.query.list(MediaFilter(tripId: trip)).items;

      h.m3.storage.ensureManagedCopy([items[0].id, items[1].id]);
      final job = h.m3.jobs.claimNext(kind: MediaStorage.jobKind)!;
      h.m3.jobs.requestCancel(job.jobId); // 执行前请求取消
      final result = h.m3.storage.executeCopy(job);
      expect(result.ready, isEmpty, reason: '取消后不得提交结果');
      expect(h.m3.storage.stateOf(items[0].id), ManagedCopyState.queued);
      final jobRow = h.m3.jobs.byId(job.jobId)!;
      expect(jobRow.state, JobState.cancelled,
          reason: '取消按 cancelled 收尾,不假报成功');
    });

    test('cleanupOrphans:仅删除无引用托管文件,不碰相册', () {
      final h = Harness();
      addTearDown(h.dispose);
      final trip = h.newTrip('杭州慢游');
      final t = day + 10 * 60 * minute;
      h.photos.addAsset('a1', capturedAtUtc: t);
      h.photos.addAsset('a2', capturedAtUtc: t + minute);
      h.m3.index.scan(tripId: trip, ctx: h.ctx());
      h.drainJobs();
      final items = h.m3.query.list(MediaFilter(tripId: trip)).items;
      h.m3.storage.ensureManagedCopy([items[0].id, items[1].id]);
      h.drainJobs();

      final report = h.m3.storage.cleanupOrphans({items[0].id});
      expect(report.removedMediaIds, [items[1].id]);
      expect(h.m3.storage.stateOf(items[0].id), ManagedCopyState.ready);
      expect(h.m3.storage.stateOf(items[1].id), ManagedCopyState.none);
      expect(h.photos.localBytes['a2'], isNotNull, reason: '系统相册原图永不删除');
    });
  });

  group('匹配规则', () {
    (Harness, String, String, String) matchHarness({MatchConfig? config}) {
      final h = Harness(matchConfig: config);
      final trip = h.newTrip('杭州慢游',
          startUtc: day + 9 * 60 * minute, endUtc: day + 18 * 60 * minute);
      final session = h.newSession(trip);
      final t0 = day + 10 * 60 * minute;
      for (var i = 0; i < 10; i++) {
        h.pt(trip, session, t0 + i * minute, lat: 30 + degForM(3 * i));
      }
      final (runId, stayId) = h.analysisWithStay(
        trip,
        arrivalUtc: t0,
        departureUtc: t0 + 10 * minute,
      );
      return (h, trip, runId, stayId);
    }

    test('无时间/歧义时间不自动匹配(A07)', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final noTime = h.insertAssetRow(trip, null);
      final amb = h.insertAssetRow(trip, day + 10 * 60 * minute,
          timeStatus: 'ambiguous');
      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();

      final c1 = h.m3.matchingQuery.candidates(noTime);
      expect(c1.single.rejectReason, 'time_unknown');
      final c2 = h.m3.matchingQuery.candidates(amb);
      expect(c2.single.rejectReason, 'time_ambiguous');
    });

    test('时间落在缺口拒绝,候选保留带原因(A08)', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final session = h.adb
          .rows('SELECT session_id FROM raw_track_point LIMIT 1')
          .first['session_id'] as String;
      final t0 = day + 10 * 60 * minute;
      h.gap(trip, session, t0 + 12 * minute, t0 + 20 * minute);
      final media = h.insertAssetRow(trip, t0 + 15 * minute);

      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final c = h.m3.matchingQuery.candidates(media);
      expect(c.single.rejectReason, 'time_in_gap');
    });

    test('时间在记录范围外拒绝', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final media =
          h.insertAssetRow(trip, day + 10 * 60 * minute + 24 * 60 * minute);
      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      expect(h.m3.matchingQuery.candidates(media).single.rejectReason,
          'time_outside_recording');
    });

    test('EXIF 与停留共同支持:高置信候选并自动可选', () {
      final (h, trip, runId, stayId) = matchHarness();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      final media =
          h.insertAssetRow(trip, t0 + 5 * minute, lat: 30.0001, lng: 120.0);

      final ref = h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final result = h.m3.matchingQuery.runResult(ref.jobId)!;
      expect(result.analysisRunId, runId);
      expect(result.autoSelectableMediaIds, [media]);

      final c = h.m3.matchingQuery.candidates(media);
      expect(c, isNotEmpty);
      final best = c.first;
      expect(best.rejectReason, isNull);
      expect(best.anchorKind, 'stay');
      expect(best.anchorId, stayId);
      expect(best.method, 'exif_and_track');
      expect(best.confidence, greaterThan(0.6));
    });

    test('候选归属匹配目标旅行:mediaIds 路径不校验归属,候选挂目标旅行', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      // 媒体行挂在另一条旅行名下(跨旅行引用/手动指定),拍摄时间落在
      // 本旅行的停留窗口内;经 mediaIds 路径对本旅行重算。
      final other = h.newTrip('别的旅行');
      final media =
          h.insertAssetRow(other, t0 + 5 * minute, lat: 30.0001, lng: 120.0);

      h.m3.matching.schedule(trip, mediaIds: [media], ctx: h.ctx());
      h.drainJobs();
      final c = h.m3.matchingQuery.candidates(media);
      expect(c, isNotEmpty, reason: '时间与坐标都指向本旅行,应产生候选');
      expect(c.every((x) => x.tripId == trip), isTrue,
          reason: '候选必须挂在匹配目标旅行上,下游 M4 按 c.trip_id 过滤才能看到');
    });

    test('时间与坐标指向不同地点:拒绝且原因可见(A08)', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      // 时间在停留窗口内,EXIF 却在 5 公里外,且无停留能解释。
      final media = h.insertAssetRow(trip, t0 + 5 * minute,
          lat: 30 + degForM(5000), lng: 120.0);

      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final c = h.m3.matchingQuery.candidates(media);
      expect(c.single.rejectReason, 'time_location_conflict');
    });

    test('无 EXIF:可信时间对应停留,生成 time_only 候选', () {
      final (h, trip, _, stayId) = matchHarness();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      final media = h.insertAssetRow(trip, t0 + 5 * minute);

      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final c = h.m3.matchingQuery.candidates(media);
      expect(c.first.anchorKind, 'stay');
      expect(c.first.anchorId, stayId);
      expect(c.first.method, 'time_only');
      expect(c.first.rejectReason, isNull);
    });

    test('阈值可配:收紧距离后匹配结果不同', () {
      final t0 = day + 10 * 60 * minute;
      final (h1, trip1, _, _) = matchHarness();
      addTearDown(h1.dispose);
      final media1 =
          h1.insertAssetRow(trip1, t0 + 5 * minute, lat: 30.0008, lng: 120);
      h1.m3.matching.schedule(trip1, ctx: h1.ctx());
      h1.drainJobs();
      // 默认 150m:90m 内可匹配。
      expect(h1.m3.matchingQuery.candidates(media1).first.rejectReason, isNull);

      final (h2, trip2, _, _) = matchHarness(
          config: const MatchConfig(maxDistanceM: 50, minConfidence: 0.95));
      addTearDown(h2.dispose);
      final media2 =
          h2.insertAssetRow(trip2, t0 + 5 * minute, lat: 30.0008, lng: 120);
      h2.m3.matching.schedule(trip2, ctx: h2.ctx());
      h2.drainJobs();
      // 50m 阈值:90m 的 EXIF 距离不再支持。
      expect(
          h2.m3.matchingQuery.candidates(media2).first.rejectReason, isNotNull);
    });

    test('低置信不自动选定;候选保留原因供手动选择', () {
      final (h, trip, _, _) =
          matchHarness(config: const MatchConfig(minConfidence: 0.99));
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      final media =
          h.insertAssetRow(trip, t0 + 5 * minute, lat: 30.0001, lng: 120.0);

      final ref = h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final result = h.m3.matchingQuery.runResult(ref.jobId)!;
      expect(result.autoSelectableMediaIds, isEmpty);
      final c = h.m3.matchingQuery.candidates(media).first;
      expect(c.rejectReason, 'low_confidence');
      expect(c.confidence, lessThan(0.99));
    });

    test('重复执行幂等:候选不堆积', () {
      final (h, trip, _, _) = matchHarness();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      final media =
          h.insertAssetRow(trip, t0 + 5 * minute, lat: 30.0001, lng: 120.0);
      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final count1 = h.m3.matchingQuery.candidates(media).length;
      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final count2 = h.m3.matchingQuery.candidates(media).length;
      expect(count2, count1);
      expect(count2, greaterThan(0));
    });
  });

  group('匹配决定', () {
    test('保存/更新/幂等/并发冲突;重算不覆盖已决定,只提示差异', () {
      final (h, trip, runId, stayId) = matchHarnessWithMedia();
      addTearDown(h.dispose);
      final t0 = day + 10 * 60 * minute;
      final media =
          h.insertAssetRow(trip, t0 + 5 * minute, lat: 30.0001, lng: 120.0);
      h.m3.matching.schedule(trip, ctx: h.ctx());
      h.drainJobs();
      final candidate = h.m3.matchingQuery.candidates(media).first;

      // 保存决定。
      final ctx1 = h.ctx();
      final d1 = h.m3.matching.recordDecision(
          trip,
          media,
          DecisionInput(
              decision: DecisionKind.accepted,
              candidateId: candidate.id,
              source: DecisionSource.user),
          ctx1);
      expect(d1.decision, DecisionKind.accepted);
      expect(d1.revision, 1);
      // 同 requestId 同输入幂等。
      final d1Again = h.m3.matching.recordDecision(
          trip,
          media,
          DecisionInput(
              decision: DecisionKind.accepted,
              candidateId: candidate.id,
              source: DecisionSource.user),
          ctx1);
      expect(d1Again.revision, 1);
      // 同 requestId 不同输入拒绝。
      expect(
        () => h.m3.matching.recordDecision(
            trip, media, DecisionInput(decision: DecisionKind.rejected), ctx1),
        throwsA(isA<InvalidInput>()),
      );
      // 乐观并发:过期 revision 冲突。
      expect(
        () => h.m3.matching.recordDecision(
            trip,
            media,
            DecisionInput(decision: DecisionKind.rejected),
            h.ctx(expectedRevision: 0)),
        throwsA(isA<ConflictError>()),
      );
      // 正确 revision 更新(保留候选引用,便于差异比对)。
      final d2 = h.m3.matching.recordDecision(
          trip,
          media,
          DecisionInput(
              decision: DecisionKind.rejected,
              candidateId: candidate.id,
              source: DecisionSource.user),
          h.ctx(expectedRevision: 1));
      expect(d2.revision, 2);

      // 重算:新分析版本换了停留锚点 → 决定保留 + 差异提示。
      final newRun = h.analysisWithStay(
        trip,
        arrivalUtc: t0,
        departureUtc: t0 + 10 * minute,
        lat: 30.0002,
      );
      expect(newRun.$1, isNot(equals(runId)));
      final ref = h.m3.matching.schedule(trip, mediaIds: [media], ctx: h.ctx());
      h.drainJobs();
      final result = h.m3.matchingQuery.runResult(ref.jobId)!;
      expect(result.diffs, hasLength(1));
      expect(result.diffs.first.decidedAnchor, 'stay:$stayId');
      expect(result.diffs.first.newAnchor, isNot('stay:$stayId'));
      final kept = h.m3.matchingQuery.decisionOf(media)!;
      expect(kept.decision, DecisionKind.rejected);
      expect(kept.revision, 2, reason: '重算不覆盖用户决定');
    });
  });
}

/// 匹配测试公共装配(带媒体)。
(Harness, String, String, String) matchHarnessWithMedia() {
  final h = Harness();
  final trip = h.newTrip('杭州慢游',
      startUtc: day + 9 * 60 * minute, endUtc: day + 18 * 60 * minute);
  final session = h.newSession(trip);
  final t0 = day + 10 * 60 * minute;
  for (var i = 0; i < 10; i++) {
    h.pt(trip, session, t0 + i * minute, lat: 30 + degForM(3 * i));
  }
  final (runId, stayId) = h.analysisWithStay(
    trip,
    arrivalUtc: t0,
    departureUtc: t0 + 10 * minute,
  );
  return (h, trip, runId, stayId);
}

void setAvailability(Harness h, String mediaId, MediaAvailability a) {
  h.adb.db.execute('UPDATE media_asset SET availability = ? WHERE id = ?',
      [a.name, mediaId]);
}

String _sha256Of(List<int> bytes) => crypto.sha256.convert(bytes).toString();

/// 写盘损坏注入:writeBytes 落盘的字节与源不一致(模拟掉电/坏块)。
class _CorruptingFiles extends ManagedFiles {
  _CorruptingFiles(super.rootDir);

  @override
  void writeBytes(String path, List<int> bytes) {
    final corrupted = List<int>.of(bytes);
    if (corrupted.isNotEmpty) corrupted[0] ^= 0xFF;
    super.writeBytes(path, corrupted);
  }
}
