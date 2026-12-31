import 'package:flutter/foundation.dart';

/// 单条 MCP 调用审计记录。
@immutable
class McpAuditEntry {
  const McpAuditEntry({
    required this.timestamp,
    required this.method,
    required this.summary,
    required this.durationMs,
    required this.success,
    this.toolName,
    this.affectedNoteIds = const <String>[],
    this.errorMessage,
  });

  final DateTime timestamp;
  final String method;
  final String? toolName;
  final String summary;
  final List<String> affectedNoteIds;
  final int durationMs;
  final bool success;
  final String? errorMessage;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'timestamp': timestamp.toIso8601String(),
        'method': method,
        if (toolName != null) 'toolName': toolName,
        'summary': summary,
        'affectedNoteIds': List<String>.from(affectedNoteIds),
        'durationMs': durationMs,
        'success': success,
        if (errorMessage != null) 'errorMessage': errorMessage,
      };
}

/// MCP 内存调用审计日志（定长保留最新记录，最新在前）。
class McpAuditLog extends ChangeNotifier {
  McpAuditLog({this.maxEntries = defaultMaxEntries})
      : assert(maxEntries > 0, 'maxEntries must be positive');

  static const int defaultMaxEntries = 100;

  final int maxEntries;
  final List<McpAuditEntry> _entries = <McpAuditEntry>[];

  /// 不可修改的审计记录列表（最新在前）。
  List<McpAuditEntry> get entries => List<McpAuditEntry>.unmodifiable(_entries);

  /// 记录一条 MCP 调用日志。
  void record({
    required String method,
    required String summary,
    required int durationMs,
    required bool success,
    DateTime? timestamp,
    String? toolName,
    List<String> affectedNoteIds = const <String>[],
    String? errorMessage,
  }) {
    final entry = McpAuditEntry(
      timestamp: timestamp ?? DateTime.now(),
      method: method,
      toolName: toolName,
      summary: summary,
      affectedNoteIds: List<String>.unmodifiable(affectedNoteIds),
      durationMs: durationMs,
      success: success,
      errorMessage: errorMessage,
    );
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
  }

  /// 清空所有审计记录。
  void clear() {
    if (_entries.isEmpty) {
      return;
    }
    _entries.clear();
    notifyListeners();
  }
}
