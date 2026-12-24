import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _backupRulesPath = 'android/app/src/main/res/xml/backup_rules.xml';
const String _dataExtractionRulesPath =
    'android/app/src/main/res/xml/data_extraction_rules.xml';
const String _manifestPath = 'android/app/src/main/AndroidManifest.xml';

/// 必须被系统备份 / 换机迁移排除的统计文件路径。
const List<String> _requiredExcludedPaths = <String>[
  'analytics.db',
  'analytics.db-journal',
  'analytics.db-wal',
  'analytics.db-shm',
  'analytics_install_identity.json',
];

Future<String> _read(String path) async {
  final file = File(path);
  expect(await file.exists(), isTrue, reason: '配置文件应存在：$path');
  return file.readAsString();
}

/// 极简 XML 良构检查：去掉注释与声明后，用标签栈验证标签闭合与嵌套。
///
/// `package:xml` 在本项目里只是传递依赖、未写进 `pubspec.yaml`，因此按任务书
/// 要求回退到字符串 / 正则提取，同时用这个校验守住「良构」这一层。
bool _isWellFormed(String content, String rootTag) {
  final body = content
      .replaceAll(RegExp('<!--[^]*?-->'), '')
      .replaceAll(RegExp(r'<\?[^]*?\?>'), '')
      .trim();
  if (!body.startsWith('<$rootTag') || !body.endsWith('</$rootTag>')) {
    return false;
  }

  final stack = <String>[];
  final tagPattern = RegExp(r'<(/?)([a-zA-Z_][\w.\-:]*)([^>]*)>');
  for (final match in tagPattern.allMatches(body)) {
    final isClosing = match.group(1) == '/';
    final name = match.group(2)!;
    final selfClosing = match.group(3)!.trim().endsWith('/');
    if (isClosing) {
      if (stack.isEmpty || stack.last != name) {
        return false;
      }
      stack.removeLast();
    } else if (!selfClosing) {
      stack.add(name);
    }
  }
  return stack.isEmpty;
}

/// 提取整份文档里所有 `<exclude ...>` 的 `path` 集合。
Set<String> _allExcludePaths(String content) {
  final pattern = RegExp(r'<exclude\s+domain="([^"]+)"\s+path="([^"]+)"\s*/>');
  return <String>{
    for (final match in pattern.allMatches(content)) match.group(2)!,
  };
}

/// 提取某个 `<section>` 段内所有 `<exclude ...>` 的 `path` 集合。
Set<String> _sectionExcludePaths(String content, String sectionTag) {
  final open = content.indexOf('<$sectionTag');
  final close = content.indexOf('</$sectionTag>');
  expect(open, greaterThanOrEqualTo(0), reason: '应存在 <$sectionTag> 段');
  expect(close, greaterThanOrEqualTo(open), reason: '应存在 </$sectionTag>');
  final section = content.substring(open, close);
  return _allExcludePaths(section);
}

/// 统计身份与统计队列不得被 Android 系统备份 / 设备迁移带走，而笔记仍要备份。
void main() {
  late String backupRules;
  late String dataExtractionRules;
  late String manifest;

  setUp(() async {
    backupRules = await _read(_backupRulesPath);
    dataExtractionRules = await _read(_dataExtractionRulesPath);
    manifest = await _read(_manifestPath);
  });

  group('backup_rules.xml', () {
    test('良构，根节点为 full-backup-content，并排除 analytics.db 及其 journal/wal/shm', () {
      expect(backupRules, contains('<full-backup-content>'));
      expect(_isWellFormed(backupRules, 'full-backup-content'), isTrue);

      final paths = _allExcludePaths(backupRules);
      for (final path in _requiredExcludedPaths.take(4)) {
        expect(paths, contains(path), reason: '应排除统计库 $path');
      }
    });

    test('排除安装身份文件 analytics_install_identity.json 及其 .tmp 兄弟文件', () {
      final paths = _allExcludePaths(backupRules);
      expect(
        paths,
        contains('analytics_install_identity.json'),
        reason: '安装 UUID 不得随系统备份迁移',
      );
      expect(
        paths,
        contains('analytics_install_identity.json.tmp'),
        reason: '写入过程中的临时文件同样不得迁移',
      );
    });

    test('不排除笔记库 notes.db，笔记仍要备份', () {
      expect(
        _allExcludePaths(backupRules),
        isNot(contains('notes.db')),
        reason: '排除规则只针对统计文件，不能关掉笔记备份',
      );
    });
  });

  group('data_extraction_rules.xml', () {
    test('良构，根节点为 data-extraction-rules，且含 cloud-backup 与 device-transfer 段',
        () {
      expect(dataExtractionRules, contains('<data-extraction-rules>'));
      expect(
        _isWellFormed(dataExtractionRules, 'data-extraction-rules'),
        isTrue,
      );
      expect(dataExtractionRules, contains('<cloud-backup>'));
      expect(dataExtractionRules, contains('<device-transfer>'));
    });

    test('cloud-backup 与 device-transfer 都排除与 backup_rules 相同的五个路径', () {
      final cloud = _sectionExcludePaths(dataExtractionRules, 'cloud-backup');
      final transfer =
          _sectionExcludePaths(dataExtractionRules, 'device-transfer');

      for (final path in _requiredExcludedPaths) {
        expect(cloud, contains(path), reason: 'cloud-backup 应排除 $path');
        expect(
          transfer,
          contains(path),
          reason: 'device-transfer 应排除 $path',
        );
      }
    });

    test('cloud-backup 与 device-transfer 都不排除 notes.db', () {
      expect(
        _sectionExcludePaths(dataExtractionRules, 'cloud-backup'),
        isNot(contains('notes.db')),
      );
      expect(
        _sectionExcludePaths(dataExtractionRules, 'device-transfer'),
        isNot(contains('notes.db')),
      );
    });
  });

  group('AndroidManifest.xml', () {
    test('application 元素引用了 backup_rules 与 data_extraction_rules', () {
      final open = manifest.indexOf('<application');
      final close = manifest.indexOf('</application>');
      expect(open, greaterThanOrEqualTo(0), reason: '应存在 <application>');
      expect(close, greaterThanOrEqualTo(open), reason: '应存在 </application>');
      final applicationTag = manifest.substring(open, close);

      expect(
        applicationTag,
        contains('android:fullBackupContent="@xml/backup_rules"'),
      );
      expect(
        applicationTag,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
    });
  });

  group('一致性', () {
    test('backup_rules 与 data_extraction_rules 的排除路径集合完全相等', () {
      final backupSet = _allExcludePaths(backupRules);
      final extractionSet = _allExcludePaths(dataExtractionRules);

      expect(
        backupSet,
        equals(extractionSet),
        reason: '两个规则文件必须保持同一组排除项，避免只改一边',
      );
      expect(backupSet, hasLength(extractionSet.length));
    });
  });

  group('本地语音（方案 6.3）系统备份排除', () {
    test('backup_rules 排除 voice_models 与 recordings', () {
      final paths = _allExcludePaths(backupRules);
      expect(paths, contains('voice_models'), reason: '模型权重不进任何系统备份');
      expect(paths, contains('recordings'), reason: '录音属隐私音频');
    });

    test(
        'data_extraction_rules cloud-backup 与 device-transfer 都排除 voice_models 与 recordings',
        () {
      final cloud = _sectionExcludePaths(dataExtractionRules, 'cloud-backup');
      final transfer =
          _sectionExcludePaths(dataExtractionRules, 'device-transfer');
      for (final path in ['voice_models', 'recordings']) {
        expect(cloud, contains(path));
        expect(transfer, contains(path));
      }
    });
  });
}
