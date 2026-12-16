import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';

import 'analytics_test_harness.dart';

/// 安装身份的生成与持久化（任务书 §4.1 / §6）。
void main() {
  late AnalyticsTestHarness harness;
  late File identityFile;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    identityFile = File(
      '${harness.supportDirectory.path}${Platform.pathSeparator}'
      '${InstallIdentityManager.fileName}',
    );
  });

  tearDown(() async {
    await harness.tearDown();
  });

  group('首次安装', () {
    test('首次启动生成合法 UUID v4 并落盘', () async {
      final manager = harness.identityManager();
      expect(await manager.getInstallId(), isNull);

      final id = await manager.getOrCreateInstallId();

      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(id),
        isTrue,
        reason: '必须是服务端接受的 UUID v4 形状',
      );
      expect(await identityFile.exists(), isTrue, reason: '必须落盘');
      expect(harness.generatedUuids, hasLength(1));
    });

    test('身份文件内容包含 install_id 与首次启动时间', () async {
      final manager = harness.identityManager();
      final id = await manager.getOrCreateInstallId();

      final raw =
          jsonDecode(await identityFile.readAsString()) as Map<String, dynamic>;
      expect(raw['install_id'], id);
      expect(raw['first_launch_at'], isNotNull);
      expect(
        DateTime.parse(raw['first_launch_at'] as String),
        equals(harness.clock.now().toUtc()),
      );
    });

    test('首次安装只生成一个 UUID（并发调用也只生成一次）', () async {
      final manager = harness.identityManager();
      final results = await Future.wait([
        manager.getOrCreateInstallId(),
        manager.getOrCreateInstallId(),
        manager.getOrCreateInstallId(),
      ]);

      expect(results.toSet(), hasLength(1));
      expect(harness.generatedUuids, hasLength(1));
    });

    test('getOrCreateInstallIdWithState 明确告知本次是否新建', () async {
      final manager = harness.identityManager();
      final first = await manager.getOrCreateInstallIdWithState();
      expect(first.createdNow, isTrue);
      expect(first.installId, isNotEmpty);

      // 同进程内再次调用：复用，不再算新建。
      final second = await manager.getOrCreateInstallIdWithState();
      expect(second.createdNow, isFalse);
      expect(second.installId, first.installId);

      // 新实例（模拟重启）：同样不是新建。
      final reopened = harness.identityManager();
      final third = await reopened.getOrCreateInstallIdWithState();
      expect(third.createdNow, isFalse);
      expect(third.installId, first.installId);
      expect(third.firstLaunchAt, first.firstLaunchAt);
    });
  });

  group('重启与升级', () {
    test('APP 重启后沿用同一个 UUID', () async {
      final first = harness.identityManager();
      final id = await first.getOrCreateInstallId();
      first.debugResetCache();

      // 模拟进程重启：新实例、清空缓存、重新读盘。
      final second = harness.identityManager();
      expect(await second.getOrCreateInstallId(), id);
      expect(harness.generatedUuids, hasLength(1), reason: '不应再生成');
    });

    test('APP 升级后沿用同一个 UUID，且首次启动时间不变', () async {
      final first = harness.identityManager();
      final id = await first.getOrCreateInstallId();
      final firstLaunch = await first.getFirstLaunchAt();

      // 升级不触碰 files/ 目录，时钟推进 90 天后再读。
      harness.clock.advance(const Duration(days: 90));
      final afterUpgrade = harness.identityManager();
      expect(await afterUpgrade.getOrCreateInstallId(), id);
      expect(await afterUpgrade.getFirstLaunchAt(), firstLaunch);
    });

    test('长期离线期间反复读取不会改写首次启动时间', () async {
      final first = harness.identityManager();
      await first.getOrCreateInstallId();
      final before = await identityFile.readAsString();

      for (var i = 0; i < 5; i++) {
        harness.clock.advance(const Duration(hours: 6));
        final manager = harness.identityManager();
        await manager.getOrCreateInstallId();
        await manager.getFirstLaunchAt();
      }

      expect(await identityFile.readAsString(), before, reason: '文件不应被改写');
    });
  });

  group('卸载重装', () {
    test('清除私有目录后生成新的 UUID', () async {
      final first = harness.identityManager();
      final id = await first.getOrCreateInstallId();

      // 卸载会删掉整个私有 files 目录。
      await harness.supportDirectory.delete(recursive: true);
      await harness.supportDirectory.create(recursive: true);

      final second = harness.identityManager();
      final newId = await second.getOrCreateInstallId();

      expect(newId, isNot(id));
      expect(harness.generatedUuids, hasLength(2));
    });

    test('卸载重装后 getOrCreateInstallIdWithState 再次报告新建', () async {
      final first = harness.identityManager();
      await first.getOrCreateInstallId();
      await harness.supportDirectory.delete(recursive: true);
      await harness.supportDirectory.create(recursive: true);

      final second = harness.identityManager();
      expect(await second.getInstallId(), isNull);
      expect((await second.getOrCreateInstallIdWithState()).createdNow, isTrue);
    });
  });

  group('数据备份与恢复', () {
    test('身份文件被系统备份排除，因此新设备会得到新 UUID', () async {
      // 这条测试固化「备份排除规则生效后」的语义：新设备上没有这个文件。
      final first = harness.identityManager();
      final id = await first.getOrCreateInstallId();
      expect(await identityFile.exists(), isTrue);

      // 换机：新设备上不存在该文件。
      await identityFile.delete();
      final newDevice = harness.identityManager();
      final newId = await newDevice.getOrCreateInstallId();

      expect(newId, isNot(id));
    });

    test('备份规则文件确实排除了身份文件与统计库', () async {
      final rules = File(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      );
      expect(await rules.exists(), isTrue);
      final content = await rules.readAsString();
      expect(content, contains('analytics_install_identity.json'));
      expect(content, contains('analytics.db'));
      // 不能靠 allowBackup=false 一刀切：笔记仍然需要备份。
      expect(content, isNot(contains('allowBackup')));
    });
  });

  group('损坏与异常', () {
    test('身份文件内容非法时重建，并给出合法 UUID', () async {
      await identityFile.writeAsString('{"install_id":"not-a-uuid"}');

      final manager = harness.identityManager();
      final id = await manager.getOrCreateInstallId();

      expect(
        RegExp(r'^[0-9a-f-]{36}$').hasMatch(id),
        isTrue,
      );
      expect(harness.generatedUuids, hasLength(1));
    });

    test('身份文件不是 JSON 时重建，不会抛异常', () async {
      await identityFile.writeAsString('<<<garbage>>>');
      final manager = harness.identityManager();
      expect(await manager.getOrCreateInstallId(), isNotEmpty);
    });

    test('全零 UUID 被视为非法并重建', () async {
      await identityFile.writeAsString(
        '{"install_id":"00000000-0000-4000-8000-000000000000"}',
      );
      final manager = harness.identityManager();
      final id = await manager.getOrCreateInstallId();
      expect(id, isNot('00000000-0000-4000-8000-000000000000'));
    });

    test('写入失败时不抛出，仍返回内存中的身份', () async {
      // 用一个必然不可写的目录（文件路径当目录）。
      final bogus = File('${harness.supportDirectory.path}/blocker');
      await bogus.writeAsString('x');
      final manager = InstallIdentityManager(
        supportDirectoryProvider: () async => Directory(bogus.path),
        uuidGenerator: _CountingUuid(harness.generatedUuids),
      );

      final id = await manager.getOrCreateInstallId();
      expect(id, isNotEmpty);
    });
  });

  group('北京时间换算', () {
    test('statDateOf 按 UTC+8 计算自然日', () {
      // UTC 2026-12-09 15:59:59 → 北京 23:59:59，仍是 12-09。
      expect(
        AnalyticsClock.statDateOf(DateTime.utc(2026, 12, 9, 15, 59, 59)),
        '2026-12-09',
      );
      // UTC 2026-12-09 16:00:00 → 北京 12-10 00:00:00。
      expect(
        AnalyticsClock.statDateOf(DateTime.utc(2026, 12, 9, 16)),
        '2026-12-10',
      );
    });

    test('isoUtc 输出带 Z 的 ISO8601', () {
      expect(
        AnalyticsClock.isoUtc(DateTime.utc(2026, 12, 9, 1, 2, 3)),
        '2026-12-09T01:02:03.000Z',
      );
    });
  });
}

class _CountingUuid extends AnalyticsUuidGenerator {
  _CountingUuid(this.log);

  final List<String> log;

  @override
  String generate() {
    final value = '22222222-2222-4222-8222-'
        '${(log.length + 1).toString().padLeft(12, '0')}';
    log.add(value);
    return value;
  }
}
