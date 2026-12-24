// ============================================================================
// WP-16 · DesktopDiagnosticsService 服务层单测
// 覆盖：快照组装与日志容错、导出产物结构与落盘、失败降级、输出目录透传、
// 真实 zip 编码器产出可被解压、环境值脱敏。全程内存 fake 适配器，不触真实磁盘。
// ============================================================================

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_diagnostics_service.dart';
import 'package:path/path.dart' as p;

/// 内存 fake 适配器：记录落盘内容，可模拟各环节失败。
class FakeDiagnosticsAdapter implements DiagnosticsAdapter {
  FakeDiagnosticsAdapter({
    this.environment = const <String, String>{},
    this.errorLog,
    this.syncConflictLog,
    this.failCollectEnvironment = false,
    this.failReadErrorLog = false,
    this.failReadConflictLog = false,
    this.failPrepareOutput = false,
    this.failWrite = false,
    this.failEncodeZip = false,
  });

  Map<String, String> environment;
  String? errorLog;
  String? syncConflictLog;

  bool failCollectEnvironment;
  bool failReadErrorLog;
  bool failReadConflictLog;
  bool failPrepareOutput;
  bool failWrite;
  bool failEncodeZip;

  final Map<String, List<int>> written = <String, List<int>>{};
  final Map<String, List<int>> zipEntries = <String, List<int>>{};
  String? preparedDirectory;
  String? requestedOutputDirectory;

  @override
  Map<String, String> collectEnvironment() {
    if (failCollectEnvironment) {
      throw StateError('collect environment failed');
    }
    return environment;
  }

  @override
  Future<String?> readErrorLog() async {
    if (failReadErrorLog) {
      throw StateError('read error log failed');
    }
    return errorLog;
  }

  @override
  Future<String?> readSyncConflictLog() async {
    if (failReadConflictLog) {
      throw StateError('read conflict log failed');
    }
    return syncConflictLog;
  }

  @override
  Future<String> prepareOutputDirectory(String? overrideDir) async {
    requestedOutputDirectory = overrideDir;
    if (failPrepareOutput) {
      throw StateError('prepare output failed');
    }
    preparedDirectory = overrideDir ?? '/fake/tmp';
    return preparedDirectory!;
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    if (failWrite) {
      throw StateError('write failed');
    }
    written[path] = List<int>.of(bytes);
  }

  @override
  List<int> encodeZip(Map<String, List<int>> entries) {
    if (failEncodeZip) {
      throw StateError('encode zip failed');
    }
    zipEntries.addAll(entries);
    final body = entries.entries
        .map((e) => '${e.key}=${utf8.decode(e.value)}')
        .join('\n');
    return utf8.encode('ZIP::$body');
  }
}

void main() {
  group('buildDiagnosticsReport 快照组装', () {
    test('环境值逐项脱敏，日志缺失时填占位说明', () async {
      final adapter = FakeDiagnosticsAdapter(
        environment: const <String, String>{
          'os': 'windows',
          'home': r'C:\Users\张三\Documents',
          'token': 'raw-token-value',
        },
      );
      final service = DesktopDiagnosticsService(adapter: adapter);

      final snapshot = await service.buildDiagnosticsReport();

      expect(snapshot.environment['os'], 'windows');
      expect(snapshot.environment['home'], isNot(contains('张三')));
      expect(snapshot.environment['home'], contains('<user>'));
      expect(snapshot.environment['token'], '<redacted>');
      expect(snapshot.errorLog, contains('无错误日志'));
      expect(snapshot.syncConflictLog, contains('无同步冲突记录'));
      expect(
        snapshot.includedFiles,
        containsAll(<String>[
          'environment.txt',
          'error.log',
          'sync_conflicts.json',
          'manifest.txt',
        ]),
      );
    });

    test('错误日志与冲突日志读取失败不阻断，降级为占位说明', () async {
      final adapter = FakeDiagnosticsAdapter(
        failReadErrorLog: true,
        failReadConflictLog: true,
      );
      final service = DesktopDiagnosticsService(adapter: adapter);

      final snapshot = await service.buildDiagnosticsReport();

      expect(snapshot.errorLog, contains('无错误日志'));
      expect(snapshot.syncConflictLog, contains('无同步冲突记录'));
    });

    test('冲突日志原文被脱敏后进入快照', () async {
      final adapter = FakeDiagnosticsAdapter(
        syncConflictLog:
            '{"conflicts": [{"noteId": "n1", "token": "leak-token"}]}',
      );
      final service = DesktopDiagnosticsService(adapter: adapter);

      final snapshot = await service.buildDiagnosticsReport();

      expect(snapshot.syncConflictLog, contains('"noteId": "n1"'));
      expect(snapshot.syncConflictLog, isNot(contains('leak-token')));
    });
  });

  group('exportDiagnostics 导出', () {
    test('写出 zip 到指定目录，文件名带时间戳，包内条目齐全', () async {
      final tempDir = await Directory.systemTemp.createTemp('inkpaper_diag_');
      addTearDown(() => tempDir.delete(recursive: true));

      final adapter = FakeDiagnosticsAdapter(
        environment: const <String, String>{'os': 'windows'},
        errorLog: 'E: something went wrong',
        syncConflictLog: '{"conflicts": []}',
      );
      final service = DesktopDiagnosticsService(adapter: adapter);

      final result =
          await service.exportDiagnostics(outputDirectory: tempDir.path);

      expect(result.success, isTrue);
      expect(result.error, isNull);
      expect(result.outputPath, isNotNull);
      expect(result.sizeBytes, greaterThan(0));
      expect(result.includedFiles, contains('environment.txt'));
      expect(result.includedFiles, contains('error.log'));
      expect(result.includedFiles, contains('sync_conflicts.json'));
      expect(result.includedFiles, contains('manifest.txt'));

      expect(adapter.requestedOutputDirectory, tempDir.path);
      expect(adapter.written.containsKey(result.outputPath), isTrue);
      final writtenBytes = adapter.written[result.outputPath!]!;
      expect(writtenBytes, isNotEmpty);
      expect(
        p.basename(result.outputPath!),
        startsWith('InkPaper-diagnostics-'),
      );
      expect(
        p.basename(result.outputPath!),
        endsWith('.zip'),
      );
    });

    test('写入失败时返回失败结果，不向外抛异常', () async {
      final adapter = FakeDiagnosticsAdapter(failWrite: true);
      final service = DesktopDiagnosticsService(adapter: adapter);

      final result = await service.exportDiagnostics();

      expect(result.success, isFalse);
      expect(result.error, isNotNull);
      expect(result.outputPath, isNull);
    });

    test('zip 编码失败时返回失败结果，不向外抛异常', () async {
      final adapter = FakeDiagnosticsAdapter(failEncodeZip: true);
      final service = DesktopDiagnosticsService(adapter: adapter);

      final result = await service.exportDiagnostics();

      expect(result.success, isFalse);
      expect(result.error, contains('失败'));
    });

    test('产物文本不含原始敏感串', () async {
      final adapter = FakeDiagnosticsAdapter(
        environment: const <String, String>{
          'home': r'C:\Users\secretUser\notes',
        },
        errorLog: r'fail token=leak123 at C:\Users\secretUser\x.log',
        syncConflictLog: '{"conflicts": []}',
      );
      final service = DesktopDiagnosticsService(adapter: adapter);

      final result = await service.exportDiagnostics();

      expect(result.success, isTrue);
      final blob = adapter.written.values.map((b) => utf8.decode(b)).join('\n');
      expect(blob, isNot(contains('secretUser')));
      expect(blob, isNot(contains('leak123')));
      expect(blob, contains('<user>'));
    });

    test('真实 IoDiagnosticsAdapter 产出的 zip 可被解压并含条目名', () {
      const ioAdapter = IoDiagnosticsAdapter();
      final bytes = ioAdapter.encodeZip(<String, List<int>>{
        'environment.txt': utf8.encode('os: windows'),
        'error.log': utf8.encode('no error'),
      });

      final archive = ZipDecoder().decodeBytes(bytes);
      expect(
        archive.files.map((f) => f.name),
        containsAll(<String>[
          'environment.txt',
          'error.log',
        ]),
      );
    });
  });
}
