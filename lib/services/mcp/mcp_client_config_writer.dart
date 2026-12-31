import 'dart:convert';
import 'dart:io';

/// 支持一键写入本地 MCP 配置的桌面客户端目标。
enum McpClientTarget {
  claudeDesktop('Claude Desktop'),
  cursor('Cursor');

  const McpClientTarget(this.displayName);

  final String displayName;
}

/// 目标客户端 MCP 配置文件的当前状态。
class McpClientConfigStatus {
  const McpClientConfigStatus({
    required this.target,
    required this.configPath,
    required this.fileExists,
    required this.parentDirExists,
    required this.alreadyConfigured,
  });

  final McpClientTarget target;
  final String configPath;
  final bool fileExists;
  final bool parentDirExists;
  final bool alreadyConfigured;
}

/// 将 InkPaper MCP 服务配置安全合并写入第三方客户端配置文件。
class McpClientConfigWriter {
  McpClientConfigWriter({
    Map<McpClientTarget, String>? customPaths,
    Map<String, String>? environment,
  })  : _customPaths = customPaths,
        _environment = environment ?? Platform.environment;

  static const String _serverKey = 'inkpaper';
  static const String _serversField = 'mcpServers';

  final Map<McpClientTarget, String>? _customPaths;
  final Map<String, String> _environment;

  /// 解析目标客户端在当前环境下的配置文件路径。
  String resolveConfigPath(McpClientTarget target) {
    final override = _customPaths?[target];
    if (override != null && override.isNotEmpty) {
      return override;
    }

    switch (target) {
      case McpClientTarget.claudeDesktop:
        final appData = _environment['APPDATA'];
        if (appData == null || appData.trim().isEmpty) {
          throw StateError('无法解析 APPDATA 环境变量，无法定位 Claude Desktop 配置文件');
        }
        return _joinPath(appData, <String>[
          'Claude',
          'claude_desktop_config.json',
        ]);
      case McpClientTarget.cursor:
        final userProfile = _environment['USERPROFILE'];
        if (userProfile == null || userProfile.trim().isEmpty) {
          throw StateError('无法解析 USERPROFILE 环境变量，无法定位 Cursor 配置文件');
        }
        return _joinPath(userProfile, <String>[
          '.cursor',
          'mcp.json',
        ]);
    }
  }

  /// 检查目标客户端配置文件及 `inkpaper` 条目状态。
  McpClientConfigStatus inspect(McpClientTarget target) {
    final configPath = resolveConfigPath(target);
    final file = File(configPath);
    final fileExists = file.existsSync();
    final parentDirExists = file.parent.existsSync();
    var alreadyConfigured = false;

    if (fileExists) {
      try {
        final raw = file.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final servers = decoded[_serversField];
          if (servers is Map && servers.containsKey(_serverKey)) {
            alreadyConfigured = true;
          }
        }
      } on FormatException {
        alreadyConfigured = false;
      } on FileSystemException {
        alreadyConfigured = false;
      }
    }

    return McpClientConfigStatus(
      target: target,
      configPath: configPath,
      fileExists: fileExists,
      parentDirExists: parentDirExists,
      alreadyConfigured: alreadyConfigured,
    );
  }

  /// 预览合并后的完整 JSON（2 空格缩进）。
  ///
  /// 若原文件存在且包含非法 JSON（或根节点 / `mcpServers` 非对象），
  /// 将抛出 [FormatException]，不会覆盖原文件。
  String previewMergedJson({
    required McpClientTarget target,
    required int port,
    required String token,
    required String bridgePath,
  }) {
    final configPath = resolveConfigPath(target);
    final file = File(configPath);
    final Map<String, dynamic> root;

    if (file.existsSync()) {
      final raw = file.readAsStringSync();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('现有配置文件根节点必须是 JSON 对象');
      }
      root = Map<String, dynamic>.from(decoded);
    } else {
      root = <String, dynamic>{};
    }

    final existingServers = root[_serversField];
    final Map<String, dynamic> servers;
    if (existingServers == null) {
      servers = <String, dynamic>{};
    } else if (existingServers is Map) {
      servers = Map<String, dynamic>.from(existingServers);
    } else {
      throw const FormatException('现有配置文件中的 mcpServers 字段必须是 JSON 对象');
    }

    servers[_serverKey] = _buildServerEntry(
      target: target,
      port: port,
      token: token,
      bridgePath: bridgePath,
    );
    root[_serversField] = servers;

    return const JsonEncoder.withIndent('  ').convert(root);
  }

  /// 将合并后的配置写入目标客户端配置文件。
  ///
  /// 写入前会先校验并生成合并结果；若原文件存在则先备份至 `<configPath>.bak`。
  Future<({String configPath, String? backupPath})> applyConfig({
    required McpClientTarget target,
    required int port,
    required String token,
    required String bridgePath,
  }) async {
    final configPath = resolveConfigPath(target);
    final mergedJson = previewMergedJson(
      target: target,
      port: port,
      token: token,
      bridgePath: bridgePath,
    );

    final file = File(configPath);
    if (!file.parent.existsSync()) {
      await file.parent.create(recursive: true);
    }

    String? backupPath;
    if (file.existsSync()) {
      backupPath = '$configPath.bak';
      await file.copy(backupPath);
    }

    await file.writeAsString(mergedJson, flush: true);
    return (configPath: configPath, backupPath: backupPath);
  }

  static Map<String, dynamic> _buildServerEntry({
    required McpClientTarget target,
    required int port,
    required String token,
    required String bridgePath,
  }) {
    final url = 'http://127.0.0.1:$port/mcp';
    switch (target) {
      case McpClientTarget.claudeDesktop:
        return <String, dynamic>{
          'command': bridgePath,
          'env': <String, dynamic>{
            'INKPAPER_MCP_URL': url,
            'INKPAPER_MCP_TOKEN': token,
          },
        };
      case McpClientTarget.cursor:
        return <String, dynamic>{
          'url': url,
          'headers': <String, dynamic>{
            'Authorization': 'Bearer $token',
          },
        };
    }
  }

  static String _joinPath(String base, List<String> segments) {
    final trimmedBase = base.replaceAll(RegExp(r'[\\/]+$'), '');
    return <String>[trimmedBase, ...segments].join(Platform.pathSeparator);
  }
}
