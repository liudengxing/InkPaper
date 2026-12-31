import 'package:flutter/foundation.dart';

/// MCP Server 配置模型（不可变）。
///
/// Bearer Token 由 `flutter_secure_storage` 单独管理，不写入此类及 JSON 持久化字段。
@immutable
class McpConfig {
  const McpConfig({
    this.enabled = false,
    this.autoStart = false,
    this.port = defaultPort,
    this.allowWrite = false,
    this.excludedTags = defaultExcludedTags,
    this.includedTags = const <String>[],
    this.maskSensitiveData = true,
    this.requireUnlocked = true,
    this.notifyOnWrite = true,
  }) : assert(
          port >= minPort && port <= maxPort,
          'MCP port must be between $minPort and $maxPort',
        );

  factory McpConfig.fromJson(Map<String, dynamic> json) {
    final rawPort = json['port'];
    final parsedPort = rawPort is int
        ? rawPort
        : (rawPort is num ? rawPort.toInt() : defaultPort);
    final port = isValidPort(parsedPort) ? parsedPort : defaultPort;

    final rawExcludedTags = json['excludedTags'];
    final excludedTags = rawExcludedTags is List
        ? rawExcludedTags
            .whereType<String>()
            .map((tag) => tag.trim())
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false)
        : defaultExcludedTags;

    final rawIncludedTags = json['includedTags'];
    final includedTags = rawIncludedTags is List
        ? rawIncludedTags
            .whereType<String>()
            .map((tag) => tag.trim())
            .where((tag) => tag.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    return McpConfig(
      enabled: _readBool(json['enabled'], fallback: false),
      autoStart: _readBool(json['autoStart'], fallback: false),
      port: port,
      allowWrite: _readBool(json['allowWrite'], fallback: false),
      excludedTags: List<String>.unmodifiable(excludedTags),
      includedTags: List<String>.unmodifiable(includedTags),
      maskSensitiveData: _readBool(json['maskSensitiveData'], fallback: true),
      requireUnlocked: _readBool(json['requireUnlocked'], fallback: true),
      notifyOnWrite: _readBool(json['notifyOnWrite'], fallback: true),
    );
  }

  static bool _readBool(Object? value, {required bool fallback}) =>
      value is bool ? value : fallback;

  static const int defaultPort = 27123;
  static const int minPort = 1024;
  static const int maxPort = 65535;
  static const List<String> defaultExcludedTags = <String>['私密'];

  final bool enabled;
  final bool autoStart;
  final int port;
  final bool allowWrite;
  final List<String> excludedTags;
  final List<String> includedTags;
  final bool maskSensitiveData;
  final bool requireUnlocked;
  final bool notifyOnWrite;

  static bool isValidPort(int port) => port >= minPort && port <= maxPort;

  McpConfig copyWith({
    bool? enabled,
    bool? autoStart,
    int? port,
    bool? allowWrite,
    List<String>? excludedTags,
    List<String>? includedTags,
    bool? maskSensitiveData,
    bool? requireUnlocked,
    bool? notifyOnWrite,
  }) =>
      McpConfig(
        enabled: enabled ?? this.enabled,
        autoStart: autoStart ?? this.autoStart,
        port: port ?? this.port,
        allowWrite: allowWrite ?? this.allowWrite,
        excludedTags: excludedTags != null
            ? List<String>.unmodifiable(excludedTags)
            : this.excludedTags,
        includedTags: includedTags != null
            ? List<String>.unmodifiable(includedTags)
            : this.includedTags,
        maskSensitiveData: maskSensitiveData ?? this.maskSensitiveData,
        requireUnlocked: requireUnlocked ?? this.requireUnlocked,
        notifyOnWrite: notifyOnWrite ?? this.notifyOnWrite,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'autoStart': autoStart,
        'port': port,
        'allowWrite': allowWrite,
        'excludedTags': List<String>.from(excludedTags),
        'includedTags': List<String>.from(includedTags),
        'maskSensitiveData': maskSensitiveData,
        'requireUnlocked': requireUnlocked,
        'notifyOnWrite': notifyOnWrite,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is McpConfig &&
        other.enabled == enabled &&
        other.autoStart == autoStart &&
        other.port == port &&
        other.allowWrite == allowWrite &&
        other.maskSensitiveData == maskSensitiveData &&
        other.requireUnlocked == requireUnlocked &&
        other.notifyOnWrite == notifyOnWrite &&
        listEquals(other.excludedTags, excludedTags) &&
        listEquals(other.includedTags, includedTags);
  }

  @override
  int get hashCode => Object.hash(
        enabled,
        autoStart,
        port,
        allowWrite,
        maskSensitiveData,
        requireUnlocked,
        notifyOnWrite,
        Object.hashAll(excludedTags),
        Object.hashAll(includedTags),
      );
}
