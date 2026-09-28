library;

import 'package:td_core/td_core.dart';

const List<Migration> m6Migrations = [
  Migration(1, 'm6_data_settings', [
    '''
CREATE TABLE settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE privacy_zone (
  id TEXT PRIMARY KEY,
  name TEXT,
  lat REAL NOT NULL,
  lng REAL NOT NULL,
  radius REAL NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE backup_record (
  id TEXT PRIMARY KEY,
  plan_json TEXT NOT NULL,
  state TEXT NOT NULL,
  file_name TEXT,
  incomplete_report TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE restore_record (
  id TEXT PRIMARY KEY,
  backup_file TEXT NOT NULL,
  validation_json TEXT,
  plan_json TEXT,
  state TEXT NOT NULL,
  error TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE m6_cmd_dedupe (
  request_id TEXT PRIMARY KEY,
  input_hash TEXT NOT NULL,
  result_json TEXT,
  created_at INTEGER NOT NULL
)'''
  ])
];
