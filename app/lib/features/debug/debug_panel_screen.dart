import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/ai/glm_key_store.dart';
import '../../core/db/models.dart';
import '../../core/network/network_state.dart';
import '../insights/insights_repository.dart';

/// Live Debug & Verification Panel:
/// - Toggle Simulated Airplane Mode & Server 503 Outage (for exponential backoff testing)
/// - Switch between Pure Client Mock Mode and Optional Local Node.js Sync Server
/// - Inspect real-time Frame Timing metrics (FPS, Build/Raster P95, Jank %, Cold Start)
/// - Inspect SQLite `analytics_events` queue, last upload batch receipt, and JSON payloads
class DebugPanelScreen extends ConsumerStatefulWidget {
  const DebugPanelScreen({super.key});

  @override
  ConsumerState<DebugPanelScreen> createState() => _DebugPanelScreenState();
}

class _DebugPanelScreenState extends ConsumerState<DebugPanelScreen> {
  late final TextEditingController _urlCtrl;
  final TextEditingController _glmKeyCtrl = TextEditingController();
  List<SqlReportTable> _sqlReports = const [];
  bool _runningSql = false;
  bool _testingGlm = false;
  String? _glmProbeResult;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(
      text: ref.read(networkProvider).serverBaseUrl,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(analyticsServiceProvider).refreshStats();
      ref.read(syncEngineProvider).refreshPendingCount();
      ref.read(aiServiceProvider).refreshConfig();
      _runSqlReports();
    });
  }

  Future<void> _runSqlReports() async {
    if (_runningSql) return;
    setState(() => _runningSql = true);
    try {
      await ref.read(analyticsServiceProvider).flushWriteBuffer();
      final reports = await ref
          .read(insightsRepositoryProvider)
          .runLiveSqlReports();
      if (mounted) {
        setState(() {
          _sqlReports = reports;
          _runningSql = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _runningSql = false);
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _glmKeyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(readerPreferencesProvider);
    final palette = LexiPalette.of(context, prefs.themeMode);
    final net = ref.watch(networkProvider);
    final netCtrl = ref.read(networkProvider.notifier);
    final analytics = ref.watch(analyticsServiceProvider);
    final syncEngine = ref.watch(syncEngineProvider);
    final ai = ref.watch(aiServiceProvider);
    final perf = ref.watch(performanceMonitorProvider);
    final auth = ref.watch(authProvider);
    final authRepo = ref.read(authRepositoryProvider);
    final activeUid = auth.user?.id ?? '';
    final syncCursor = activeUid.isEmpty
        ? 0
        : syncEngine.lastSyncTimestamp(activeUid);

    final q = analytics.stats;
    final fps = perf.snapshot;
    final lastBatch = q.lastBatchResult;
    final lastSync = syncEngine.lastResult;

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(title: const Text('埋点、离线与性能调试面板')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          // 1. Offline & Sync Controls
          _card(
            palette,
            title: '网络状态与同步通道控制',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile.adaptive(
                  key: const Key('debug_airplane_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '模拟飞行模式（纯离线测试）',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: palette.inkPrimary,
                    ),
                  ),
                  subtitle: Text(
                    net.isOffline
                        ? '已断开上报与远端同步 · 读写全量走本地 SQLite'
                        : '当前网络：${net.effectiveNetworkType}',
                    style: TextStyle(fontSize: 12, color: palette.inkMuted),
                  ),
                  value: net.simulatedAirplaneMode,
                  activeTrackColor: palette.warning,
                  onChanged: (v) async {
                    await netCtrl.setSimulatedAirplaneMode(v);
                    if (!v) {
                      await analytics.flushBatch(forceIgnoreBackoff: true);
                    }
                  },
                ),
                SwitchListTile.adaptive(
                  key: const Key('debug_failure_switch'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '模拟服务端 503 故障（验证退避重试）',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: palette.inkPrimary,
                    ),
                  ),
                  subtitle: Text(
                    '开启后上报将按 2s→4s→8s→16s→32s (±20% jitter) 退避',
                    style: TextStyle(fontSize: 12, color: palette.inkMuted),
                  ),
                  value: net.simulateServerFailure,
                  activeTrackColor: palette.danger,
                  onChanged: (v) => netCtrl.setSimulateServerFailure(v),
                ),
                const SizedBox(height: 8),
                SegmentedButton<SyncTransportMode>(
                  segments: const [
                    ButtonSegment(
                      value: SyncTransportMode.mock,
                      label: Text('纯客户端 Mock'),
                    ),
                    ButtonSegment(
                      value: SyncTransportMode.localServer,
                      label: Text('本地 Node 后端'),
                    ),
                  ],
                  selected: {net.transportMode},
                  onSelectionChanged: (sel) {
                    netCtrl.setTransportMode(sel.first);
                  },
                ),
                if (net.transportMode == SyncTransportMode.localServer) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _urlCtrl,
                          style: const TextStyle(fontSize: 13),
                          decoration: const InputDecoration(
                            labelText: '本地后端地址',
                            hintText: 'http://127.0.0.1:8787',
                            isDense: true,
                          ),
                          onSubmitted: netCtrl.setServerBaseUrl,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () async {
                          await netCtrl.setServerBaseUrl(_urlCtrl.text);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('后端地址已更新')),
                            );
                          }
                        },
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('debug_sync_now_btn'),
                        onPressed: syncEngine.isSyncing
                            ? null
                            : () async {
                                final uid = auth.user?.id;
                                if (uid == null) return;
                                final res = await syncEngine.syncNow(
                                  userId: uid,
                                  accessToken: auth.user?.accessToken,
                                );
                                if (context.mounted && res.message != null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(res.message!)),
                                  );
                                }
                              },
                        icon: const Icon(Icons.sync_rounded, size: 18),
                        label: Text(
                          '同步 Outbox (${syncEngine.pendingOutboxCount})',
                        ),
                      ),
                    ),
                  ],
                ),
                if (lastSync != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '最近同步：${lastSync.message ?? lastSync.mode}',
                    style: TextStyle(fontSize: 12, color: palette.inkSecondary),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'Token 安全存储：${authRepo.tokenStorageBackend} · 增量游标 since=$syncCursor',
                  style: TextStyle(
                    fontSize: 11,
                    fontFamily: 'Courier',
                    color: palette.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 1b. Zhipu GLM AI Dual-Channel & Keychain Settings
          _card(
            palette,
            title: '智谱 GLM AI 引擎配置（双通道 · Keychain 存储）',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前路由：${ai.activeChannelSummary}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: palette.inkPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '个人直连 Key（原生 Keychain）：${ai.maskedDirectKey} · 模型：${ai.activeModel}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'Courier',
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: GlmKeyStore.recommendedModels.map((m) {
                    final selected = ai.activeModel == m;
                    return ChoiceChip(
                      label: Text(m),
                      selected: selected,
                      selectedColor: palette.accentSoft,
                      labelStyle: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'Courier',
                        color: selected ? palette.accent : palette.inkSecondary,
                      ),
                      onSelected: (_) => ai.setModel(m),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('debug_glm_key_field'),
                        controller: _glmKeyCtrl,
                        obscureText: true,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          labelText: '个人智谱 API Key（可选，用于免后端直连）',
                          hintText: '留空则优先走 Node 后端或离线兜底',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const Key('debug_glm_save_btn'),
                      onPressed: () async {
                        await ai.saveDirectApiKey(_glmKeyCtrl.text);
                        _glmKeyCtrl.clear();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('GLM API Key 已加密写入本机 Keychain'),
                            ),
                          );
                        }
                      },
                      child: const Text('保存'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('debug_glm_test_btn'),
                        onPressed: _testingGlm
                            ? null
                            : () async {
                                setState(() {
                                  _testingGlm = true;
                                  _glmProbeResult = null;
                                });
                                final res = await ai.testGlmConnection();
                                if (mounted) {
                                  setState(() {
                                    _testingGlm = false;
                                    _glmProbeResult = res.message;
                                  });
                                }
                              },
                        icon: _testingGlm
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.bolt_rounded, size: 17),
                        label: const Text('测试 GLM 连通性'),
                      ),
                    ),
                    if (ai.hasDirectKey) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () async {
                          await ai.clearDirectApiKey();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已清除本机 GLM Key')),
                            );
                          }
                        },
                        child: Text(
                          '清除 Key',
                          style: TextStyle(color: palette.danger),
                        ),
                      ),
                    ],
                  ],
                ),
                if (_glmProbeResult != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _glmProbeResult!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.inkSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 2. Real-time Frame Timing & Startup Performance Evidence
          _card(
            palette,
            title: '渲染帧率与性能证据（SchedulerBinding）',
            child: Column(
              children: [
                Row(
                  children: [
                    _metricTile(
                      '估算帧率',
                      '${fps.estimatedFps.toStringAsFixed(1)} fps',
                      palette.success,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      'P95 总耗时',
                      '${fps.p95TotalMs.toStringAsFixed(1)} ms',
                      palette.inkPrimary,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      '掉帧率',
                      '${fps.jankRatePercent.toStringAsFixed(1)}%',
                      fps.jankRatePercent < 5
                          ? palette.success
                          : palette.warning,
                      palette,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _metricTile(
                      'Build P95',
                      '${fps.p95BuildMs.toStringAsFixed(1)} ms',
                      palette.inkSecondary,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      'Raster P95',
                      '${fps.p95RasterMs.toStringAsFixed(1)} ms',
                      palette.inkSecondary,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      '冷启动',
                      '${fps.coldStartMs} ms',
                      palette.accent,
                      palette,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '采样窗口：最近 ${fps.sampleCount} 帧（帧预算 16.67ms @ 60Hz / 8.33ms @ 120Hz）',
                    style: TextStyle(fontSize: 11.5, color: palette.inkMuted),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 3. Analytics Queue & Upload Receipt
          _card(
            palette,
            title: '本地 SQLite 埋点上报队列',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'session_id: ${q.sessionId}\ndevice_id:  ${q.deviceId}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: 'Courier',
                    color: palette.inkSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _metricTile(
                      '待上报',
                      '${q.pendingCount}',
                      palette.warning,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      '已送达',
                      '${q.sentCount}',
                      palette.success,
                      palette,
                    ),
                    const SizedBox(width: 8),
                    _metricTile(
                      '死信失败',
                      '${q.failedCount}',
                      palette.danger,
                      palette,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('debug_flush_btn'),
                        onPressed: () async {
                          final res = await analytics.flushBatch(
                            forceIgnoreBackoff: true,
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  res == null
                                      ? '当前没有待上报事件'
                                      : res.success
                                      ? '批量上报成功：送达 ${res.acceptedCount} 条（去重 ${res.duplicateCount}）'
                                      : '上报失败：${res.errorMessage}',
                                ),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                        label: const Text('立即批量上报'),
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.accent,
                        ),
                      ),
                    ),
                    if (q.failedCount > 0) ...[
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () => analytics.retryFailedEvents(),
                        child: const Text('重推失败'),
                      ),
                    ],
                  ],
                ),
                if (lastBatch != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: palette.background,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    child: Text(
                      '最近批次 [${lastBatch.transportLabel}] · '
                      '${lastBatch.success ? "SUCCESS" : "FAILED"}\n'
                      '尝试 ${lastBatch.attemptedCount} · 接收 ${lastBatch.acceptedCount} · '
                      '幂等去重 ${lastBatch.duplicateCount} · ${lastBatch.latencyMs}ms'
                      '${lastBatch.errorMessage != null ? "\nError: ${lastBatch.errorMessage}" : ""}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'Courier',
                        color: lastBatch.success
                            ? palette.success
                            : palette.danger,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 4. Live On-Device SQL Analytics Runner (mirrors analytics/queries.sql)
          _card(
            palette,
            title: '实时执行 4 条分析 SQL 报表（含 GLM 缓存与测验）',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '直连端侧 analytics_events 实时执行与 analytics/queries.sql 同构的分析 SQL',
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.inkSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      key: const Key('debug_run_sql_btn'),
                      onPressed: _runningSql ? null : _runSqlReports,
                      icon: _runningSql
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_rounded, size: 17),
                      label: const Text('刷新报表'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                for (final report in _sqlReports)
                  _SqlReportBlock(report: report, palette: palette),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // 5. Recent 50 Analytics Events Inspector
          _card(
            palette,
            title: '最近埋点事件明细（最新 ${q.recentEvents.length} 条）',
            child: Column(
              children: q.recentEvents
                  .map((evt) => _EventTile(event: evt, palette: palette))
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(
    LexiPalette palette, {
    required String title,
    required Widget child,
  }) {
    return Material(
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: palette.inkPrimary,
              ),
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }

  Widget _metricTile(
    String label,
    String value,
    Color valueColor,
    LexiPalette palette,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: palette.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: palette.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, color: palette.inkMuted),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: valueColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EventTile extends StatelessWidget {
  const _EventTile({required this.event, required this.palette});

  final AnalyticsEventRecord event;
  final LexiPalette palette;

  @override
  Widget build(BuildContext context) {
    final dt = DateTime.fromMillisecondsSinceEpoch(event.ts);
    final timeStr =
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';

    Color badgeColor = palette.warning;
    if (event.status == 'sent') badgeColor = palette.success;
    if (event.status == 'failed') badgeColor = palette.danger;

    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 10),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: badgeColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              event.status,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: badgeColor,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              event.eventName,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                fontFamily: 'Courier',
                color: palette.inkPrimary,
              ),
            ),
          ),
          Text(
            timeStr,
            style: TextStyle(fontSize: 11, color: palette.inkMuted),
          ),
        ],
      ),
      subtitle: Text(
        '${event.networkType} · retry=${event.retryCount} · '
        '${event.eventId.length > 12 ? event.eventId.substring(0, 12) : event.eventId}',
        style: TextStyle(fontSize: 11, color: palette.inkMuted),
      ),
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: palette.background,
            borderRadius: BorderRadius.circular(10),
          ),
          child: SelectableText(
            const JsonEncoder.withIndent('  ').convert(event.toUploadJson()),
            style: TextStyle(
              fontSize: 11,
              fontFamily: 'Courier',
              color: palette.inkSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

class _SqlReportBlock extends StatelessWidget {
  const _SqlReportBlock({required this.report, required this.palette});

  final SqlReportTable report;
  final LexiPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  report.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: palette.inkPrimary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: palette.success.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '${report.queryMs.toStringAsFixed(2)} ms',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Courier',
                    color: palette.success,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            report.subtitle,
            style: TextStyle(fontSize: 11.5, color: palette.inkMuted),
          ),
          const SizedBox(height: 8),
          if (report.rows.isEmpty)
            Text(
              '暂无匹配样本（阅读/查词/完读文章后点击「刷新报表」即可生成数据）',
              style: TextStyle(fontSize: 11.5, color: palette.inkMuted),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 30,
                dataRowMinHeight: 28,
                dataRowMaxHeight: 32,
                columnSpacing: 16,
                horizontalMargin: 6,
                headingTextStyle: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  fontFamily: 'Courier',
                  color: palette.inkPrimary,
                ),
                dataTextStyle: TextStyle(
                  fontSize: 11.5,
                  fontFamily: 'Courier',
                  color: palette.inkSecondary,
                ),
                columns: report.columns
                    .map((col) => DataColumn(label: Text(col)))
                    .toList(),
                rows: report.rows
                    .map(
                      (row) => DataRow(
                        cells: row.map((v) => DataCell(Text(v))).toList(),
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }
}
