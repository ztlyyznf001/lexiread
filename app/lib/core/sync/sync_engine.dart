import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../db/app_database.dart';
import '../db/models.dart';
import '../network/network_state.dart';
import 'conflict_resolver.dart';

class SyncResult {
  const SyncResult({
    required this.success,
    required this.pushedCount,
    required this.pulledCount,
    required this.conflictsResolved,
    required this.timestamp,
    required this.mode,
    this.message,
  });

  final bool success;
  final int pushedCount;
  final int pulledCount;
  final int conflictsResolved;
  final DateTime timestamp;
  final String mode;
  final String? message;
}

/// Offline-first Outbox & Bidirectional Sync Engine.
///
/// - Writes all local mutations into `sync_outbox` idempotently.
/// - In `mock` mode: simulates remote reconciliation and clears synced flags cleanly.
/// - In `localServer` mode: pushes pending `reading_progress` & `vocabulary` rows to
///   `POST /api/sync/push` and reconciles server-merged records using [ConflictResolver].
class SyncEngine extends ChangeNotifier {
  SyncEngine({
    required AppDatabase db,
    required NetworkConfigState Function() readNetwork,
    SharedPreferences? prefs,
    http.Client? httpClient,
  }) : _db = db,
       _readNetwork = readNetwork,
       _prefs = prefs,
       _http = httpClient ?? http.Client();

  static const _kSyncCursorPrefix = 'lexi_last_sync_ts_';

  final AppDatabase _db;
  final NetworkConfigState Function() _readNetwork;
  final SharedPreferences? _prefs;
  final http.Client _http;
  final _uuid = const Uuid();
  final Map<String, int> _cursorFallback = {};

  bool _isSyncing = false;
  SyncResult? _lastResult;
  int _pendingOutboxCount = 0;

  bool get isSyncing => _isSyncing;
  SyncResult? get lastResult => _lastResult;
  int get pendingOutboxCount => _pendingOutboxCount;

  /// Returns the last persisted incremental pull cursor (`since` epoch ms) for [userId].
  int lastSyncTimestamp(String userId) {
    final prefs = _prefs;
    if (prefs != null) {
      return prefs.getInt('$_kSyncCursorPrefix$userId') ?? 0;
    }
    return _cursorFallback[userId] ?? 0;
  }

  Future<void> _saveLastSyncTimestamp(String userId, int serverTs) async {
    _cursorFallback[userId] = serverTs;
    final prefs = _prefs;
    if (prefs != null) {
      await prefs.setInt('$_kSyncCursorPrefix$userId', serverTs);
    }
  }

  Future<void> enqueueMutation({
    required String userId,
    required String entityType,
    required String entityKey,
    required String operation,
    required Map<String, dynamic> payload,
    required int baseVersion,
  }) async {
    final db = await _db.database;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Coalesce pending mutations for the same entity key to avoid redundant uploads.
    await db.delete(
      'sync_outbox',
      where:
          "user_id = ? AND entity_type = ? AND entity_key = ? AND status = 'pending'",
      whereArgs: [userId, entityType, entityKey],
    );
    await db.insert('sync_outbox', {
      'mutation_id': 'mut_${_uuid.v4()}',
      'user_id': userId,
      'entity_type': entityType,
      'entity_key': entityKey,
      'operation': operation,
      'payload_json': jsonEncode(payload),
      'base_version': baseVersion,
      'status': 'pending',
      'retry_count': 0,
      'next_retry_at': 0,
      'last_error': null,
      'created_at': now,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await refreshPendingCount();
  }

  Future<void> refreshPendingCount() async {
    final db = await _db.database;
    final res = await db.rawQuery(
      "SELECT COUNT(*) AS cnt FROM sync_outbox WHERE status = 'pending'",
    );
    _pendingOutboxCount = (res.first['cnt'] as int?) ?? 0;
    notifyListeners();
  }

  Future<SyncResult> syncNow({
    required String userId,
    String? accessToken,
  }) async {
    if (_isSyncing) {
      return _lastResult ??
          SyncResult(
            success: true,
            pushedCount: 0,
            pulledCount: 0,
            conflictsResolved: 0,
            timestamp: DateTime.now(),
            mode: 'busy',
            message: '同步进行中',
          );
    }

    _isSyncing = true;
    notifyListeners();

    try {
      final net = _readNetwork();
      if (net.isOffline) {
        final res = SyncResult(
          success: false,
          pushedCount: 0,
          pulledCount: 0,
          conflictsResolved: 0,
          timestamp: DateTime.now(),
          mode: 'offline',
          message: '离线状态：改动已安全缓存在本地 SQLite',
        );
        _lastResult = res;
        return res;
      }

      final db = await _db.database;
      final outboxRows = await db.query(
        'sync_outbox',
        where: "user_id = ? AND status = 'pending'",
        whereArgs: [userId],
        orderBy: 'created_at ASC',
      );

      if (net.transportMode == SyncTransportMode.mock) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        await db.transaction((txn) async {
          await txn.update(
            'sync_outbox',
            {
              'status': 'synced',
              'updated_at': DateTime.now().millisecondsSinceEpoch,
            },
            where: "user_id = ? AND status = 'pending'",
            whereArgs: [userId],
          );
          await txn.update(
            'reading_progress',
            {'sync_status': 'synced'},
            where: "user_id = ? AND sync_status = 'pending'",
            whereArgs: [userId],
          );
          await txn.update(
            'vocabulary',
            {'sync_status': 'synced'},
            where: "user_id = ? AND sync_status = 'pending'",
            whereArgs: [userId],
          );
        });
        await refreshPendingCount();
        final res = SyncResult(
          success: true,
          pushedCount: outboxRows.length,
          pulledCount: 0,
          conflictsResolved: 0,
          timestamp: DateTime.now(),
          mode: 'mock',
          message: outboxRows.isEmpty
              ? '本地数据已是最新（Mock 模式）'
              : '已通过 Mock 通道同步 ${outboxRows.length} 条离线变更',
        );
        _lastResult = res;
        return res;
      }

      // Real Local Node.js Server Push + Pull Sync
      final progressPayload = <Map<String, dynamic>>[];
      final vocabPayload = <Map<String, dynamic>>[];
      for (final row in outboxRows) {
        final decoded =
            jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
        if (row['entity_type'] == 'reading_progress') {
          progressPayload.add(decoded);
        } else if (row['entity_type'] == 'vocabulary') {
          vocabPayload.add(decoded);
        }
      }

      final headers = {
        'Content-Type': 'application/json',
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
      };

      final pushResp = await _http
          .post(
            Uri.parse('${net.serverBaseUrl}/api/sync/push'),
            headers: headers,
            body: jsonEncode({
              'user_id': userId,
              'reading_progress': progressPayload,
              'vocabulary': vocabPayload,
            }),
          )
          .timeout(const Duration(seconds: 5));

      if (pushResp.statusCode < 200 || pushResp.statusCode >= 300) {
        throw Exception('Sync push failed: HTTP ${pushResp.statusCode}');
      }

      final pushData = jsonDecode(pushResp.body) as Map<String, dynamic>;
      int conflictsResolved = (pushData['conflicts_resolved'] as int?) ?? 0;

      // Pull incremental delta since last persisted server cursor
      final sinceTs = lastSyncTimestamp(userId);
      final pullResp = await _http
          .get(
            Uri.parse(
              '${net.serverBaseUrl}/api/sync/pull?user_id=$userId&since=$sinceTs',
            ),
            headers: headers,
          )
          .timeout(const Duration(seconds: 5));

      if (pullResp.statusCode < 200 || pullResp.statusCode >= 300) {
        throw Exception('Sync pull failed: HTTP ${pullResp.statusCode}');
      }

      int pulled = 0;
      final pullData = jsonDecode(pullResp.body) as Map<String, dynamic>;
      final remoteProgress =
          (pullData['reading_progress'] as List<dynamic>? ?? []);
      final remoteVocab = (pullData['vocabulary'] as List<dynamic>? ?? []);
      final nextServerTs =
          (pullData['server_ts'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch;

      await db.transaction((txn) async {
        for (final item in remoteProgress) {
          final map = Map<String, Object?>.from(item as Map);
          final remote = ReadingProgress.fromDb(map);
          final localRows = await txn.query(
            'reading_progress',
            where: 'user_id = ? AND article_id = ?',
            whereArgs: [remote.userId, remote.articleId],
            limit: 1,
          );
          if (localRows.isEmpty) {
            await txn.insert(
              'reading_progress',
              remote.copyWith(syncStatus: 'synced').toDb(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          } else {
            final local = ReadingProgress.fromDb(localRows.first);
            final merged = ConflictResolver.mergeReadingProgress(
              local: local,
              remote: remote,
            );
            await txn.insert(
              'reading_progress',
              merged.toDb(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          pulled++;
        }

        for (final item in remoteVocab) {
          final map = Map<String, Object?>.from(item as Map);
          final remote = VocabularyEntry.fromDb(map);
          final localRows = await txn.query(
            'vocabulary',
            where: 'user_id = ? AND word_normalized = ? AND article_id = ?',
            whereArgs: [remote.userId, remote.wordNormalized, remote.articleId],
            limit: 1,
          );
          if (localRows.isEmpty) {
            await txn.insert(
              'vocabulary',
              remote.toDb()..['sync_status'] = 'synced',
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          } else {
            final local = VocabularyEntry.fromDb(localRows.first);
            final merged = ConflictResolver.mergeVocabulary(
              local: local,
              remote: remote,
            );
            await txn.insert(
              'vocabulary',
              merged.toDb(),
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
          pulled++;
        }

        await txn.update(
          'sync_outbox',
          {
            'status': 'synced',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: "user_id = ? AND status = 'pending'",
          whereArgs: [userId],
        );
      });
      await _saveLastSyncTimestamp(userId, nextServerTs);

      await refreshPendingCount();
      final res = SyncResult(
        success: true,
        pushedCount: outboxRows.length,
        pulledCount: pulled,
        conflictsResolved: conflictsResolved,
        timestamp: DateTime.now(),
        mode: 'local_server',
        message:
            '后端同步成功：上行 ${outboxRows.length} 条，合并下行 $pulled 条（冲突自动合并 $conflictsResolved 次）',
      );
      _lastResult = res;
      return res;
    } catch (e) {
      final res = SyncResult(
        success: false,
        pushedCount: 0,
        pulledCount: 0,
        conflictsResolved: 0,
        timestamp: DateTime.now(),
        mode: 'error',
        message: '同步暂未送达，已保留在本地队列：$e',
      );
      _lastResult = res;
      return res;
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }
}
