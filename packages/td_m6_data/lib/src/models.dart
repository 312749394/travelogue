library;

import 'dart:convert';

import 'db_util.dart';

class SettingsSnapshot {
  final Map<String, Object?> values;
  final int revision;
  const SettingsSnapshot(this.values, this.revision);
  Map<String, Object?> toJson() => {'values': values, 'revision': revision};
}

class PrivacyZone {
  final String id;
  final String? name;
  final double lat;
  final double lng;
  final double radius;
  final int createdAt;
  final int updatedAt;
  const PrivacyZone(
      {required this.id,
      required this.name,
      required this.lat,
      required this.lng,
      required this.radius,
      required this.createdAt,
      required this.updatedAt});
  factory PrivacyZone.fromRow(Map<String, Object?> r) => PrivacyZone(
      id: r['id'] as String,
      name: dbText(r['name']),
      lat: dbDouble(r['lat'])!,
      lng: dbDouble(r['lng'])!,
      radius: dbDouble(r['radius'])!,
      createdAt: dbInt(r['created_at'])!,
      updatedAt: dbInt(r['updated_at'])!);
}

class PrivacyZoneInput {
  final String? name;
  final double lat;
  final double lng;
  final double radius;
  const PrivacyZoneInput(
      {this.name, required this.lat, required this.lng, required this.radius});
}

class StorageBreakdown {
  final int databaseBytes;
  final int managedMediaBytes;
  final int thumbnailBytes;
  final int exportBytes;
  final int mapCacheBytes;
  const StorageBreakdown(
      {required this.databaseBytes,
      required this.managedMediaBytes,
      required this.thumbnailBytes,
      required this.exportBytes,
      required this.mapCacheBytes});
  int get totalBytes =>
      databaseBytes +
      managedMediaBytes +
      thumbnailBytes +
      exportBytes +
      mapCacheBytes;
}

class CleanupResult {
  final int removedFiles;
  final int freedBytes;
  const CleanupResult(this.removedFiles, this.freedBytes);
}

enum CacheScope { thumbnails, exports, map, all }

class BackupOptions {
  final String outputDirectory;
  final bool allowIncomplete;
  final bool includeTrashed;
  const BackupOptions(
      {required this.outputDirectory,
      this.allowIncomplete = false,
      this.includeTrashed = true});
  Map<String, Object?> toJson() => {
        'outputDirectory': outputDirectory,
        'allowIncomplete': allowIncomplete,
        'includeTrashed': includeTrashed
      };
  factory BackupOptions.fromJson(Map<String, Object?> j) => BackupOptions(
      outputDirectory: j['outputDirectory'] as String,
      allowIncomplete: j['allowIncomplete'] as bool? ?? false,
      includeTrashed: j['includeTrashed'] as bool? ?? true);
}

class BackupMediaItem {
  final String mediaId;
  final String relativePath;
  final int byteSize;
  final bool available;
  const BackupMediaItem(
      {required this.mediaId,
      required this.relativePath,
      required this.byteSize,
      required this.available});
  Map<String, Object?> toJson() => {
        'mediaId': mediaId,
        'relativePath': relativePath,
        'byteSize': byteSize,
        'available': available
      };
  factory BackupMediaItem.fromJson(Map<String, Object?> j) => BackupMediaItem(
      mediaId: j['mediaId'] as String,
      relativePath: j['relativePath'] as String,
      byteSize: (j['byteSize'] as num).toInt(),
      available: j['available'] as bool);
}

class BackupPreflight {
  final String planId;
  final BackupOptions options;
  final int tripCount;
  final List<BackupMediaItem> media;
  final List<String> missingMediaIds;
  final int estimatedBytes;
  const BackupPreflight(
      {required this.planId,
      required this.options,
      required this.tripCount,
      required this.media,
      required this.missingMediaIds,
      required this.estimatedBytes});
  bool get complete => missingMediaIds.isEmpty;
  Map<String, Object?> toJson() => {
        'planId': planId,
        'options': options.toJson(),
        'tripCount': tripCount,
        'media': [for (final m in media) m.toJson()],
        'missingMediaIds': missingMediaIds,
        'estimatedBytes': estimatedBytes
      };
  factory BackupPreflight.fromJson(Map<String, Object?> j) => BackupPreflight(
      planId: j['planId'] as String,
      options:
          BackupOptions.fromJson((j['options'] as Map).cast<String, Object?>()),
      tripCount: (j['tripCount'] as num).toInt(),
      media: [
        for (final v in j['media'] as List)
          BackupMediaItem.fromJson((v as Map).cast<String, Object?>())
      ],
      missingMediaIds: [
        for (final v in j['missingMediaIds'] as List) v as String
      ],
      estimatedBytes: (j['estimatedBytes'] as num).toInt());
}

class BackupValidation {
  final String filePath;
  final bool valid;
  final bool complete;
  final List<String> errors;
  final List<String> missingItems;
  final Map<String, Object?>? manifest;
  const BackupValidation(
      {required this.filePath,
      required this.valid,
      required this.complete,
      required this.errors,
      required this.missingItems,
      this.manifest});
  Map<String, Object?> toJson() => {
        'filePath': filePath,
        'valid': valid,
        'complete': complete,
        'errors': errors,
        'missingItems': missingItems,
        'manifest': manifest
      };
}

class RestorePlan {
  final String planId;
  final String backupFile;
  final BackupValidation validation;
  const RestorePlan(
      {required this.planId,
      required this.backupFile,
      required this.validation});
  Map<String, Object?> toJson() => {
        'planId': planId,
        'backupFile': backupFile,
        'validation': validation.toJson()
      };
}

class PurgeResult {
  final String tripId;
  final int removedManagedFiles;
  final List<String> retainedSharedMediaIds;
  const PurgeResult(
      this.tripId, this.removedManagedFiles, this.retainedSharedMediaIds);
  Map<String, Object?> toJson() => {
        'tripId': tripId,
        'removedManagedFiles': removedManagedFiles,
        'retainedSharedMediaIds': retainedSharedMediaIds
      };
}

String encodeJson(Object? value) => jsonEncode(value);
