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
