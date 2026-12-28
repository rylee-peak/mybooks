import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'models.dart';

class LocalDb {
  static Database? _db;

  static Future<Database> instance() async {
    if (_db != null) return _db!;

    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }

    final dir = await getDatabasesPath();
    final path = join(dir, 'mybooks_offline.db');
    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE items (
            id TEXT PRIMARY KEY,
            media_type TEXT NOT NULL,
            barcode TEXT,
            title TEXT NOT NULL,
            creator TEXT,
            publisher_or_label TEXT,
            release_year INTEGER,
            format_notes TEXT,
            cover_path TEXT,
            updated_at TEXT NOT NULL,
            dirty INTEGER NOT NULL DEFAULT 0,
            deleted INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE meta (
            k TEXT PRIMARY KEY,
            v TEXT NOT NULL
          )
        ''');
      },
    );
    return _db!;
  }

  static Future<void> upsertItem(CollectionItem item) async {
    if (kIsWeb) return;
    final db = await instance();
    await db.insert('items', item.toDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<List<CollectionItem>> getItems({String? query}) async {
    if (kIsWeb) return [];
    final db = await instance();
    if (query != null && query.trim().isNotEmpty) {
      final q = '%${query.trim()}%';
      final rows = await db.query(
        'items',
        where: 'deleted = 0 AND (title LIKE ? OR creator LIKE ? OR barcode LIKE ?)',
        whereArgs: [q, q, q],
        orderBy: 'updated_at DESC',
      );
      return rows.map(CollectionItem.fromDbMap).toList();
    }
    final rows = await db.query(
      'items',
      where: 'deleted = 0',
      orderBy: 'updated_at DESC',
    );
    return rows.map(CollectionItem.fromDbMap).toList();
  }

  static Future<List<CollectionItem>> getDirtyItems() async {
    if (kIsWeb) return [];
    final db = await instance();
    final rows = await db.query('items', where: 'dirty = 1');
    return rows.map(CollectionItem.fromDbMap).toList();
  }

  static Future<String?> getLastSync() async {
    if (kIsWeb) return null;
    final db = await instance();
    final rows = await db.query('meta', where: 'k = ?', whereArgs: ['last_sync']);
    return rows.isEmpty ? null : rows.first['v'] as String;
  }

  static Future<void> setLastSync(String iso) async {
    if (kIsWeb) return;
    final db = await instance();
    await db.insert('meta', {'k': 'last_sync', 'v': iso},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> deleteItem(String id) async {
    if (kIsWeb) return;
    final db = await instance();
    await db.update('items', {'deleted': 1, 'dirty': 0}, where: 'id = ?', whereArgs: [id]);
  }
}
