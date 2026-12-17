// 🚀 性能监控看板
// 用于查看应用性能指标

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/services/observability_service.dart';
import 'package:inkpaper/services/performance_monitor_service.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

class PerformanceDashboardScreen extends StatefulWidget {
  const PerformanceDashboardScreen({super.key});

  @override
  State<PerformanceDashboardScreen> createState() =>
      _PerformanceDashboardScreenState();
}

class _PerformanceDashboardScreenState
    extends State<PerformanceDashboardScreen> {
  Map<String, dynamic> _performanceReport = {};
  List<Map<String, dynamic>> _logs = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  void _loadData() {
    setState(() {
      _performanceReport = PerformanceMonitorService().getPerformanceReport();
      _logs = StructuredLogger().getLogs();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsScaffold(
      title: l10n?.performanceMonitoring ?? '性能监控',
      actions: [
        IconButton(
          icon: const SettingsIcon(SettingsGlyph.refresh),
          onPressed: _loadData,
          tooltip: l10n?.refreshData ?? '刷新',
        ),
      ],
      children: [
        _buildPerformanceSection(),
        const SizedBox(height: 16),
        _buildLogsSection(),
        const SizedBox(height: 16),
        _buildTracingSection(),
      ],
    );
  }

  Widget _buildPerformanceSection() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.performanceMetrics ?? '性能指标',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.gauge,
          title: l10n?.currentFps ?? '当前FPS',
          value:
              (_performanceReport['current_fps'] as num?)?.toStringAsFixed(1) ??
                  '--',
        ),
        ..._buildMetricsList(),
      ],
    );
  }

  List<Widget> _buildMetricsList() {
    final metrics = <Widget>[];

    _performanceReport.forEach((key, value) {
      if (key == 'current_fps') {
        return;
      }
      if (value is! Map) {
        return;
      }

      final avgMs = value['avg_ms'] as num?;
      if (avgMs == null) {
        return;
      }

      final label = _formatMetricName(key);
      metrics.add(
        SettingsRow(
          glyph: SettingsGlyph.bolt,
          title: label,
          value: '${avgMs.toStringAsFixed(0)}ms',
        ),
      );
    });

    return metrics;
  }

  Widget _buildLogsSection() {
    final l10n = AppLocalizationsSimple.of(context);
    final errorLogs = _logs.where((log) => log['level'] == 'ERROR').toList();
    final warningLogs =
        _logs.where((log) => log['level'] == 'WARNING').toList();

    return SettingsSection(
      title: l10n?.logStats ?? '日志统计',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.warning,
          title: l10n?.errorCount ?? '错误',
          value: '${errorLogs.length}',
        ),
        SettingsRow(
          glyph: SettingsGlyph.info,
          title: l10n?.warningCount ?? '警告',
          value: '${warningLogs.length}',
        ),
        SettingsRow(
          glyph: SettingsGlyph.draft,
          title: l10n?.totalCount ?? '总计',
          value: '${_logs.length}',
        ),

        // 最近的错误
        if (errorLogs.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(
              l10n?.recentErrors ?? '最近错误:',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          ...errorLogs.take(3).map(_buildLogItem),
        ],
      ],
    );
  }

  Widget _buildLogItem(Map<String, dynamic> log) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              log['message'] as String,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              log['timestamp'] as String,
              style: TextStyle(
                fontSize: 12,
                color: SettingsPalette.subtitle(context),
              ),
            ),
          ],
        ),
      );

  Widget _buildTracingSection() {
    final spans = TracingService().getCompletedSpans();
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsSection(
      title: l10n?.tracing ?? '链路追踪',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.activity,
          title: '最近操作',
          value: '${spans.length} 个',
        ),
        ...spans.take(10).map(_buildSpanItem),
      ],
    );
  }

  Widget _buildSpanItem(Span span) {
    final duration = span.duration?.inMilliseconds ?? 0;

    return SettingsRow(
      glyph: SettingsGlyph.clock,
      title: span.operationName,
      value: '${duration}ms',
    );
  }

  String _formatMetricName(String key) {
    final nameMap = {
      'MetricType.appLaunch':
          AppLocalizationsSimple.of(context)?.metricAppLaunch ?? '应用启动',
      'MetricType.pageLoad':
          AppLocalizationsSimple.of(context)?.metricPageLoad ?? '页面加载',
      'MetricType.networkRequest':
          AppLocalizationsSimple.of(context)?.metricNetworkRequest ?? '网络请求',
      'MetricType.databaseQuery':
          AppLocalizationsSimple.of(context)?.metricDatabaseQuery ?? '数据库查询',
      'MetricType.imageLoad':
          AppLocalizationsSimple.of(context)?.metricImageLoad ?? '图片加载',
    };

    return nameMap[key] ?? key.split('.').last;
  }
}
