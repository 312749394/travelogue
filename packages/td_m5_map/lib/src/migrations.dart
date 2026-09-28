library;

import 'package:td_core/td_core.dart';

const List<Migration> m5Migrations = [
  Migration(1, 'm5_map_recap', [
    '''
CREATE TABLE place (
  id TEXT PRIMARY KEY,
  lat REAL NOT NULL,
  lng REAL NOT NULL,
  display_name TEXT NOT NULL,
  source TEXT NOT NULL,
  vendor_place_id TEXT,
  is_manual INTEGER NOT NULL DEFAULT 0,
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE place_query_cache (
  query_key TEXT PRIMARY KEY,
  response TEXT NOT NULL,
  fetched_at_utc INTEGER NOT NULL,
  expires_at_utc INTEGER NOT NULL
)''',
    '''
CREATE TABLE recap_definition (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  title TEXT,
  options TEXT NOT NULL,
  step_order TEXT,
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE export_record (
  id TEXT PRIMARY KEY,
  trip_id TEXT NOT NULL,
  format TEXT NOT NULL,
  recap_id TEXT,
  preview_json TEXT NOT NULL,
  file_name TEXT,
  state TEXT NOT NULL,
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE m5_cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)''',
  ]),
];
