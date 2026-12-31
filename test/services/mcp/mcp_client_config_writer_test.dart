import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/mcp/mcp_client_config_writer.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('inkpaper_mcp_writer_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  String join(List<String> parts) => parts.join(Platform.pathSeparator);

  group('resolveConfigPath & inspect', () {
    test('按 Windows 环境变量解析 Claude Desktop 与 Cursor 默认路径', () {
      final writer = McpClientConfigWriter(
        environment: const <String, String>{
          'APPDATA': r'C:\Users\Demo\AppData\Roaming',
          'USERPROFILE': r'C:\Users\Demo',
        },
      );

      expect(
        writer.resolveConfigPath(McpClientTarget.claudeDesktop),
        join(const <String>[
          r'C:\Users\Demo\AppData\Roaming',
          'Claude',
          'claude_desktop_config.json',
        ]),
      );
      expect(
        writer.resolveConfigPath(McpClientTarget.cursor),
        join(const <String>[
          r'C:\Users\Demo',
          '.cursor',
          'mcp.json',
        ]),
      );
    });

    test('inspect 在文件不存在与已配置时返回正确状态', () async {
      final cursorPath = join(<String>[tempDir.path, '.cursor', 'mcp.json']);
      final writer = McpClientConfigWriter(
        customPaths: <McpClientTarget, String>{
          McpClientTarget.cursor: cursorPath,
        },
      );

      final before = writer.inspect(McpClientTarget.cursor);
      expect(before.fileExists, isFalse);
      expect(before.parentDirExists, isFalse);
      expect(before.alreadyConfigured, isFalse);

      await writer.applyConfig(
        target: McpClientTarget.cursor,
        port: 19876,
        token: 'tok-123',
        bridgePath: r'C:\bin\inkpaper-mcp.exe',
      );

      final after = writer.inspect(McpClientTarget.cursor);
      expect(after.fileExists, isTrue);
      expect(after.parentDirExists, isTrue);
      expect(after.alreadyConfigured, isTrue);
    });
  });

  group('applyConfig & previewMergedJson', () {
    test('全新写入 Claude Desktop 配置并自动创建父目录（无备份）', () async {
      final configPath = join(<String>[
        tempDir.path,
        'Claude',
        'claude_desktop_config.json',
      ]);
      final writer = McpClientConfigWriter(
        customPaths: <McpClientTarget, String>{
          McpClientTarget.claudeDesktop: configPath,
        },
      );

      final result = await writer.applyConfig(
        target: McpClientTarget.claudeDesktop,
        port: 19876,
        token: 'secret-token',
        bridgePath: r'C:\Program Files\InkPaper\inkpaper-mcp.exe',
      );

      expect(result.configPath, configPath);
      expect(result.backupPath, isNull);
      expect(File('$configPath.bak').existsSync(), isFalse);

      final decoded = jsonDecode(File(configPath).readAsStringSync())
          as Map<String, dynamic>;
      final servers = decoded['mcpServers'] as Map<String, dynamic>;
      final inkpaper = servers['inkpaper'] as Map<String, dynamic>;

      expect(
        inkpaper['command'],
        r'C:\Program Files\InkPaper\inkpaper-mcp.exe',
      );
      expect(inkpaper['env'], <String, dynamic>{
        'INKPAPER_MCP_URL': 'http://127.0.0.1:19876/mcp',
        'INKPAPER_MCP_TOKEN': 'secret-token',
      });
    });

    test('合并写入不破坏已有键和其他 MCP servers，并生成 .bak 备份', () async {
      final cursorPath = join(<String>[tempDir.path, '.cursor', 'mcp.json']);
      final file = File(cursorPath);
      file.parent.createSync(recursive: true);
      const originalContent = '''
{
  "customSetting": true,
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem"]
    }
  }
}''';
      file.writeAsStringSync(originalContent);

      final writer = McpClientConfigWriter(
        customPaths: <McpClientTarget, String>{
          McpClientTarget.cursor: cursorPath,
        },
      );

      final result = await writer.applyConfig(
        target: McpClientTarget.cursor,
        port: 23456,
        token: 'cursor-token',
        bridgePath: 'inkpaper-mcp.exe',
      );

      expect(result.configPath, cursorPath);
      expect(result.backupPath, '$cursorPath.bak');

      final backupFile = File(result.backupPath!);
      expect(backupFile.existsSync(), isTrue);
      expect(backupFile.readAsStringSync(), originalContent);

      final updatedRaw = file.readAsStringSync();
      expect(updatedRaw, contains('\n  "customSetting": true,'));

      final decoded = jsonDecode(updatedRaw) as Map<String, dynamic>;
      expect(decoded['customSetting'], isTrue);

      final servers = decoded['mcpServers'] as Map<String, dynamic>;
      expect(servers['filesystem'], <String, dynamic>{
        'command': 'npx',
        'args': <String>['-y', '@modelcontextprotocol/server-filesystem'],
      });
      expect(servers['inkpaper'], <String, dynamic>{
        'url': 'http://127.0.0.1:23456/mcp',
        'headers': <String, dynamic>{
          'Authorization': 'Bearer cursor-token',
        },
      });
    });

    test('非法原 JSON 拒绝覆盖且不创建 .bak 备份', () async {
      final configPath = join(<String>[tempDir.path, 'broken.json']);
      final file = File(configPath);
      const invalidJson = '{ "mcpServers": [not valid json';
      file.writeAsStringSync(invalidJson);

      final writer = McpClientConfigWriter(
        customPaths: <McpClientTarget, String>{
          McpClientTarget.claudeDesktop: configPath,
        },
      );

      expect(
        () => writer.previewMergedJson(
          target: McpClientTarget.claudeDesktop,
          port: 19876,
          token: 'tok',
          bridgePath: 'inkpaper-mcp.exe',
        ),
        throwsFormatException,
      );

      await expectLater(
        () => writer.applyConfig(
          target: McpClientTarget.claudeDesktop,
          port: 19876,
          token: 'tok',
          bridgePath: 'inkpaper-mcp.exe',
        ),
        throwsFormatException,
      );

      expect(file.readAsStringSync(), invalidJson);
      expect(File('$configPath.bak').existsSync(), isFalse);
      expect(
        writer.inspect(McpClientTarget.claudeDesktop).alreadyConfigured,
        isFalse,
      );
    });
  });
}
