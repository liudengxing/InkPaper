import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 真实文件 SQLite + 本地 HTTP 的统计恢复回归。
///
/// 这里验证的是桌面可重建对象与磁盘持久化的组合：
/// - 真实 `analytics.db`，不是内存库；
/// - 真实 `analytics_consent.json` 与 `analytics_install_identity.json`；
/// - 生产 `AnalyticsCoordinator` 及其公开可注入依赖；
/// - 仅通过 `127.0.0.1` 的本地 mock 接收合成 install / active。
///
/// 不覆盖云端、手机、WorkManager、真实进程死亡或换机证据。
void main() {
  late Directory supportDirectory;
  late _LocalAnalyticsServer server;
  late _LoopbackHttpClient httpClient;
  late _MemoryPreferences preferences;
  late FakeAnalyticsClock clock;
  late List<String> generatedUuids;
  late List<_AnalyticsWorld> worlds;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    supportDirectory = await Directory.systemTemp.createTemp(
      'inkpaper_analytics_recovery_',
    );
    server = await _LocalAnalyticsServer.start();
    httpClient = _LoopbackHttpClient(expectedPort: server.port);
    preferences = _MemoryPreferences();
    clock = FakeAnalyticsClock(DateTime.utc(2026, 12, 9, 2));
    generatedUuids = <String>[];
    worlds = <_AnalyticsWorld>[];
  });

  tearDown(() async {
    for (final world in worlds.reversed) {
      await world.close();
    }
    httpClient.close();
    await server.close();
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  });

  _AnalyticsWorld buildWorld({required bool offline}) {
    httpClient.offline = offline;
    final world = _AnalyticsWorld(
      supportDirectory: supportDirectory,
      dbPath: p.join(supportDirectory.path, AnalyticsConfig.databaseName),
      clock: clock,
      preferences: preferences,
      httpClient: httpClient,
      server: server,
      endpoint: server.endpoint,
      uploadEnabled: true,
      generatedUuids: generatedUuids,
    );
    worlds.add(world);
    return world;
  }

  group('未授权状态不留下统计痕迹', () {
    test('unknown：启动、授权检查、后台补传和手动上传都不建库不建身份不联网', () async {
      final world = buildWorld(offline: true);

      await world.coordinator.start();
      expect(
        (await world.coordinator.consentState()).status,
        ConsentStatus.unknown,
        reason: '首次启动在用户作出选择前必须保持 unknown',
      );
      expect(await world.coordinator.isParticipationActive(), isFalse);
      await world.coordinator.requestUpload(reason: 'manual-unknown');
      await world.coordinator.runBackgroundUpload();
      world.coordinator.onAppResumed();
      world.coordinator.onAppPaused();
      expect(await world.coordinator.currentInstallId(), isNull);

      await _expectNoAnalyticsArtifacts(world, expectConsentFile: false);
    });

    test('declined：启动、授权检查、后台补传和手动上传都不建库不建身份不联网', () async {
      final world = buildWorld(offline: true);
      await world.consentManager.decline();

      await world.coordinator.start();
      expect(
        (await world.coordinator.consentState()).status,
        ConsentStatus.declined,
        reason: '明确拒绝后必须持久化为 declined',
      );
      expect(await world.coordinator.isParticipationActive(), isFalse);
      await world.coordinator.requestUpload(reason: 'manual-declined');
      await world.coordinator.runBackgroundUpload();
      world.coordinator.onAppResumed();
      world.coordinator.onAppPaused();
      expect(await world.coordinator.currentInstallId(), isNull);

      await _expectNoAnalyticsArtifacts(world, expectConsentFile: true);
      final raw = await world.consentFile.readAsString();
      expect(raw, contains('"status":"declined"'));
    });
  });

  test('同意后离线落文件，重建对象仍读到同一身份、队列和事件', () async {
    final world = buildWorld(offline: true);
    await world.coordinator.start();

    expect(await world.coordinator.grantConsent(), isTrue);
    final installId = await world.coordinator.currentInstallId();
    expect(installId, isNotNull, reason: '同意后必须生成安装身份');

    world.clock.advance(const Duration(seconds: 11));
    await world.observer.tick();

    expect(await world.consentFile.exists(), isTrue);
    expect(
      await world.consentFile.readAsString(),
      contains('"status":"accepted"'),
      reason: '授权文件必须真实写入 accepted',
    );
    expect(await world.identityFile.exists(), isTrue);
    expect(await world.databaseFile.exists(), isTrue);
    expect(
      world.dbPath,
      isNot(inMemoryDatabasePath),
      reason: '必须使用真实文件 SQLite，而不是内存库',
    );
    expect(
      await world.databaseFile.length(),
      greaterThan(0),
      reason: 'analytics.db 必须是真实有内容的文件',
    );
    expect(await _readInstallId(world.identityFile), installId);

    final before = await _readDbSnapshot(world.dbPath);
    expect(before.eventTypes, <String>['install', 'active']);
    expect(before.installIds, everyElement(installId));
    expect(before.events.first['stat_date'], isNull);
    expect(before.events.last['stat_date'], clock.todayStatDate());

    await world.close();
    final restarted = buildWorld(offline: true);
    await restarted.coordinator.start();

    expect(await restarted.identityManager.getInstallId(), installId);
    expect(
      (await restarted.consentManager.read()).status,
      ConsentStatus.accepted,
      reason: '授权状态必须从 analytics_consent.json 重新读回',
    );

    final after = await _readDbSnapshot(restarted.dbPath);
    expect(_stableEventRows(after), _stableEventRows(before));
    expect(after.installIds, everyElement(installId));
    _expectRequestsStayedLocal(restarted);
  });

  test('离线数天后一次后台补传 install + active，队列清空且同日不重复补 active', () async {
    final world = buildWorld(offline: true);
    await world.coordinator.start();
    expect(await world.coordinator.grantConsent(), isTrue);
    final installId = await world.coordinator.currentInstallId();
    expect(installId, isNotNull);

    world.clock.advance(const Duration(days: 3));
    await world.observer.tick();
    final queued = await _readDbSnapshot(world.dbPath);
    expect(queued.eventTypes, <String>['install', 'active']);
    expect(queued.installIds, everyElement(installId));
    expect(queued.events.last['stat_date'], clock.todayStatDate());

    // 活跃事件入队时也会尝试上传；离线失败后留出重试窗口，但仍保持同一天。
    world.clock.advance(const Duration(hours: 2));
    await world.close();

    httpClient.offline = false;
    final online = buildWorld(offline: false);
    final report = await online.coordinator.runBackgroundUpload();

    expect(report.sent, 2, reason: '一次后台补传必须同时发出 install 与 active');
    expect(report.accepted, 2);
    expect(await online.repository.count(), 0, reason: 'accepted 后队列必须清空');
    final afterUpload = await _readDbSnapshot(online.dbPath);
    expect(afterUpload.events, isEmpty);
    expect(
      afterUpload.reportedDates,
      clock.todayStatDate(),
      reason: 'active 上传成功后必须持久化已上报日期',
    );
    expect(online.server.requests, hasLength(1));
    expect(online.server.allEvents.map((e) => e['event_type']), <String>[
      'install',
      'active',
    ]);
    expect(
      online.server.allEvents.map((e) => e['install_id']),
      everyElement(installId),
    );
    _expectRequestsStayedLocal(online);

    final requestCountAfterUpload = online.server.requests.length;
    await online.close();

    final sameDay = buildWorld(offline: false);
    await sameDay.coordinator.start();
    sameDay.clock.advance(const Duration(seconds: 11));
    await sameDay.observer.tick();
    await sameDay.coordinator.runBackgroundUpload();

    expect(
      sameDay.server.requests.length,
      requestCountAfterUpload,
      reason: '同日重启并再次后台补传不得发送重复 active',
    );
    expect(
      sameDay.server.allEvents.where((e) => e['event_type'] == 'active'),
      hasLength(1),
    );
    expect((await _readDbSnapshot(sameDay.dbPath)).events, isEmpty);
    _expectRequestsStayedLocal(sameDay);
  });

  test('同一日重复 active、重启并再次后台上传，不产生也不发送第二条 active', () async {
    final world = buildWorld(offline: false);
    await world.coordinator.start();
    expect(await world.coordinator.grantConsent(), isTrue);

    world.clock.advance(const Duration(seconds: 11));
    await world.observer.tick();

    expect(
      await world.repository.count(),
      0,
      reason: '在线时 install 与 active 都应已上传',
    );
    expect(world.server.allEvents.map((e) => e['event_type']), <String>[
      'install',
      'active',
    ]);
    final requestCountAfterFirstActive = world.server.requests.length;

    for (var i = 0; i < 3; i++) {
      world.coordinator.onAppPaused();
      await _resumeAndSettle(world);
      world.clock.advance(const Duration(seconds: 11));
      await world.observer.tick();
    }
    expect(
      world.server.requests.length,
      requestCountAfterFirstActive,
      reason: '同一天重复前后台不得再次发送 active',
    );

    await world.close();
    final restarted = buildWorld(offline: false);
    await restarted.coordinator.start();
    restarted.clock.advance(const Duration(seconds: 11));
    await restarted.observer.tick();
    await restarted.coordinator.runBackgroundUpload();

    expect(
      restarted.server.requests.length,
      requestCountAfterFirstActive,
      reason: '重启后同日不得补发第二条 active',
    );
    expect(
      restarted.server.allEvents.where((e) => e['event_type'] == 'active'),
      hasLength(1),
    );
    expect((await _readDbSnapshot(restarted.dbPath)).events, isEmpty);
    _expectRequestsStayedLocal(restarted);
  });

  test('撤回后队列和身份清空，后台入口拒绝新请求且不恢复事件', () async {
    final world = buildWorld(offline: true);
    await world.coordinator.start();
    expect(await world.coordinator.grantConsent(), isTrue);
    final oldInstallId = await world.coordinator.currentInstallId();
    expect(oldInstallId, isNotNull);
    world.clock.advance(const Duration(seconds: 11));
    await world.observer.tick();
    expect((await _readDbSnapshot(world.dbPath)).eventTypes, <String>[
      'install',
      'active',
    ]);

    httpClient.offline = false;
    await world.coordinator.withdrawConsent();

    expect(
      (await world.coordinator.consentState()).status,
      ConsentStatus.declined,
    );
    expect(await world.coordinator.currentInstallId(), isNull);
    expect(await world.identityFile.exists(), isFalse);
    final cleared = await _readDbSnapshot(world.dbPath);
    expect(cleared.events, isEmpty, reason: '撤回必须清空待上传队列');
    expect(cleared.reportedDates, isNull, reason: '撤回必须清空已上报日期快照');
    final attemptsAfterWithdraw = world.httpClient.attempts.length;

    await world.coordinator.requestUpload(reason: 'manual-after-withdraw');
    await world.coordinator.runBackgroundUpload();
    world.coordinator.onAppResumed();
    world.coordinator.onAppPaused();
    world.clock.advance(const Duration(seconds: 30));
    await world.observer.tick();

    expect(
      world.httpClient.attempts.length,
      attemptsAfterWithdraw,
      reason: '撤回后手动上传和后台入口都不得再尝试联网',
    );
    expect(world.server.requests, isEmpty);
    expect((await _readDbSnapshot(world.dbPath)).events, isEmpty);
    _expectRequestsStayedLocal(world);
  });

  test('撤回后重开生成新 UUID，不补传旧队列，旧身份和旧 active 不出现', () async {
    final first = buildWorld(offline: true);
    await first.coordinator.start();
    expect(await first.coordinator.grantConsent(), isTrue);
    final oldInstallId = await first.coordinator.currentInstallId();
    expect(oldInstallId, isNotNull);
    first.clock.advance(const Duration(seconds: 11));
    await first.observer.tick();
    expect((await _readDbSnapshot(first.dbPath)).eventTypes, <String>[
      'install',
      'active',
    ]);

    await first.coordinator.withdrawConsent();
    expect((await _readDbSnapshot(first.dbPath)).events, isEmpty);
    expect(await first.identityFile.exists(), isFalse);
    await first.close();

    final second = buildWorld(offline: true);
    await second.coordinator.start();
    expect(
      (await second.coordinator.consentState()).status,
      ConsentStatus.declined,
    );
    expect(await second.coordinator.grantConsent(), isTrue);
    final newInstallId = await second.coordinator.currentInstallId();
    expect(newInstallId, isNotNull);
    expect(newInstallId, isNot(oldInstallId), reason: '重新开启必须生成新身份');
    expect(await _readInstallId(second.identityFile), newInstallId);

    second.clock.advance(const Duration(seconds: 11));
    await second.observer.tick();
    final requeued = await _readDbSnapshot(second.dbPath);
    expect(requeued.eventTypes, <String>['install', 'active']);
    expect(requeued.installIds, everyElement(newInstallId));
    expect(requeued.installIds, isNot(contains(oldInstallId)));

    // 活跃事件入队时的离线尝试会设置重试时间；推进到窗口外再联网。
    second.clock.advance(const Duration(hours: 2));
    httpClient.offline = false;
    final report = await second.coordinator.runBackgroundUpload();
    expect(report.sent, 2);
    expect(report.accepted, 2);

    final sentEvents = second.server.allEvents;
    expect(sentEvents, hasLength(2));
    expect(sentEvents.map((e) => e['install_id']), everyElement(newInstallId));
    expect(
      sentEvents.map((e) => e['install_id']),
      isNot(contains(oldInstallId)),
    );
    expect(
      sentEvents.where((e) => e['event_type'] == 'active'),
      hasLength(1),
      reason: '旧 active 不得被补传',
    );
    expect((await _readDbSnapshot(second.dbPath)).events, isEmpty);
    _expectRequestsStayedLocal(second);
  });
}

/// `AnalyticsCoordinator.onAppResumed` 在 main 上是 `void`（内部 `unawaited`）。
/// 这里等到它调度完前台计时器并跑完那一轮上传，再让测试推进时钟与 `tick`。
Future<void> _resumeAndSettle(_AnalyticsWorld world) async {
  world.coordinator.onAppResumed();
  final expectsForeground =
      world.consentManager.cachedState?.isAccepted ?? false;
  for (var i = 0; i < 400; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (expectsForeground) {
      if (world.observer.isInForeground && !world.uploader.isRunning) {
        return;
      }
    } else if (!world.uploader.isRunning) {
      return;
    }
  }
}

Future<void> _expectNoAnalyticsArtifacts(
  _AnalyticsWorld world, {
  required bool expectConsentFile,
}) async {
  expect(
    await world.consentFile.exists(),
    expectConsentFile,
    reason: expectConsentFile ? '已拒绝的用户应有授权状态文件' : 'unknown 用户不应产生授权状态文件',
  );
  expect(
    await world.identityFile.exists(),
    isFalse,
    reason: '未授权时不得生成 analytics_install_identity.json',
  );
  expect(
    await world.databaseFile.exists(),
    isFalse,
    reason: '未授权时不得创建 analytics.db',
  );
  expect(world.httpClient.attempts, isEmpty, reason: '未授权时不得尝试任何统计请求');
  expect(world.server.requests, isEmpty, reason: '未授权时本地 mock 不应收到请求');
  _expectRequestsStayedLocal(world);
}

void _expectRequestsStayedLocal(_AnalyticsWorld world) {
  expect(
    world.httpClient.violations,
    isEmpty,
    reason: '统计请求必须只发向 127.0.0.1 的本地 mock，不能使用生产端点',
  );
  for (final uri in world.httpClient.attempts) {
    expect(uri.scheme, 'http', reason: '本地 mock 必须使用 http: $uri');
    expect(uri.host, '127.0.0.1', reason: '请求主机必须是 127.0.0.1: $uri');
    expect(uri.port, world.server.port, reason: '请求端口必须是本地 mock 端口: $uri');
    expect(uri.path, '/api/stat', reason: '请求路径必须是 /api/stat: $uri');
    expect(
      uri.toString(),
      isNot(AnalyticsConfig.endpoint),
      reason: '不得使用生产统计端点',
    );
  }
  for (final request in world.server.requests) {
    expect(request.remoteAddress, '127.0.0.1', reason: '本地 mock 只应收到来自回环地址的请求');
  }
  expect(
    world.server.protocolErrors,
    isEmpty,
    reason: '本地 mock 只接受合成的 install / active 事件',
  );
}

Future<String> _readInstallId(File file) async {
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map<String, dynamic>) {
    fail('安装身份文件不是 JSON 对象');
  }
  final value = decoded['install_id'];
  if (value is! String || value.isEmpty) {
    fail('安装身份文件缺少 install_id');
  }
  return value;
}

Future<_DbSnapshot> _readDbSnapshot(String path) async {
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  try {
    final events = await db.rawQuery('''
      SELECT
        id,
        event_type,
        install_id,
        app_version,
        occurred_at,
        created_at,
        stat_date,
        retry_count,
        next_retry_at,
        last_error
      FROM analytics_events
      ORDER BY CASE event_type WHEN 'install' THEN 0 ELSE 1 END, occurred_at
    ''');
    final meta = await db.query(
      'analytics_meta',
      columns: const <String>['value'],
      where: 'key = ?',
      whereArgs: const <Object?>['reported_active_dates'],
      limit: 1,
    );
    return _DbSnapshot(
      events: events,
      reportedDates: meta.isEmpty ? null : meta.first['value']?.toString(),
    );
  } finally {
    await db.close();
  }
}

List<Map<String, Object?>> _stableEventRows(_DbSnapshot snapshot) {
  return snapshot.events
      .map(
        (row) => <String, Object?>{
          'event_type': row['event_type'],
          'install_id': row['install_id'],
          'app_version': row['app_version'],
          'occurred_at': row['occurred_at'],
          'stat_date': row['stat_date'],
        },
      )
      .toList(growable: false);
}

class _DbSnapshot {
  const _DbSnapshot({required this.events, required this.reportedDates});

  final List<Map<String, Object?>> events;
  final String? reportedDates;

  List<String> get eventTypes =>
      events.map((row) => row['event_type']! as String).toList(growable: false);

  List<String> get installIds =>
      events.map((row) => row['install_id']! as String).toList(growable: false);
}

class _AnalyticsWorld {
  _AnalyticsWorld({
    required this.supportDirectory,
    required this.dbPath,
    required this.clock,
    required this.preferences,
    required this.httpClient,
    required this.server,
    required this.endpoint,
    required this.uploadEnabled,
    required this.generatedUuids,
  }) {
    repository = AnalyticsEventRepository(
      clock: clock,
      databaseProvider: _openDatabase,
    );
    identityManager = InstallIdentityManager(
      supportDirectoryProvider: () async => supportDirectory,
      uuidGenerator: _SequentialUuidGenerator(generatedUuids),
      clock: clock,
    );
    consentManager = AnalyticsConsentManager(
      supportDirectoryProvider: () async => supportDirectory,
      clock: clock,
    );
    gate = AnalyticsUploadGate(clock: clock, preferences: preferences);
    apiClient = AnalyticsApiClient(client: httpClient, endpoint: endpoint);
    observer = AnalyticsLifecycleObserver(
      repository: repository,
      installIdResolver: () => coordinator.currentInstallId(),
      appVersionResolver: () => _appVersion,
      clock: clock,
      timerFactory: (delay, callback) => _ManualTimer(),
      onActiveRecorded: () =>
          coordinator.requestUpload(reason: 'active-recorded'),
      isAllowed: () =>
          uploadEnabled && (consentManager.cachedState?.isAccepted ?? false),
    );
    uploader = AnalyticsUploader(
      repository: repository,
      apiClient: apiClient,
      gate: gate,
      clock: clock,
      isAllowed: () => coordinator.isParticipationActive(),
    );
    coordinator = AnalyticsCoordinator(
      identityManager: identityManager,
      repository: repository,
      consentManager: consentManager,
      apiClient: apiClient,
      gate: gate,
      clock: clock,
      uploader: uploader,
      observer: observer,
      worker: AnalyticsUploadWorker(supported: false),
      uploadEnabled: uploadEnabled,
      appVersion: _appVersion,
    );
  }

  static const String _appVersion = '1.1.157+10260';

  final Directory supportDirectory;
  final String dbPath;
  final FakeAnalyticsClock clock;
  final _MemoryPreferences preferences;
  final _LoopbackHttpClient httpClient;
  final _LocalAnalyticsServer server;
  final Uri endpoint;
  final bool uploadEnabled;
  final List<String> generatedUuids;

  late final AnalyticsEventRepository repository;
  late final InstallIdentityManager identityManager;
  late final AnalyticsConsentManager consentManager;
  late final AnalyticsUploadGate gate;
  late final AnalyticsApiClient apiClient;
  late final AnalyticsLifecycleObserver observer;
  late final AnalyticsUploader uploader;
  late final AnalyticsCoordinator coordinator;

  Database? _database;
  bool _closed = false;

  File get consentFile =>
      File(p.join(supportDirectory.path, AnalyticsConsentManager.fileName));

  File get identityFile =>
      File(p.join(supportDirectory.path, InstallIdentityManager.fileName));

  File get databaseFile => File(dbPath);

  Future<Database> _openDatabase() async {
    final db = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: AnalyticsEventRepository.schemaVersion,
        singleInstance: false,
        onCreate: (db, version) =>
            AnalyticsEventRepository.debugCreateSchema(db),
      ),
    );
    _database = db;
    return db;
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    coordinator.dispose();
    final db = _database;
    _database = null;
    if (db != null) {
      try {
        await db.close();
      } on Object {
        // 测试收尾允许连接已被关闭。
      }
    }
  }
}

class _SequentialUuidGenerator extends AnalyticsUuidGenerator {
  _SequentialUuidGenerator(this.log);

  final List<String> log;

  @override
  String generate() {
    final index = log.length + 1;
    final value = '11111111-1111-4111-8111-'
        '${index.toString().padLeft(12, '0')}';
    log.add(value);
    return value;
  }
}

class _ManualTimer implements Timer {
  bool _cancelled = false;

  @override
  int get tick => 0;

  @override
  bool get isActive => !_cancelled;

  @override
  void cancel() {
    _cancelled = true;
  }
}

class _LoopbackHttpClient extends http.BaseClient {
  _LoopbackHttpClient({required this.expectedPort}) : _inner = http.Client();

  final int expectedPort;
  final http.Client _inner;
  final List<Uri> attempts = <Uri>[];
  final List<Uri> violations = <Uri>[];
  bool offline = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final uri = request.url;
    attempts.add(uri);
    final isLocal = uri.scheme == 'http' &&
        uri.host == '127.0.0.1' &&
        uri.port == expectedPort &&
        uri.path == '/api/stat' &&
        uri.toString() != AnalyticsConfig.endpoint;
    if (!isLocal) {
      violations.add(uri);
      throw StateError('统计请求未指向本地 mock：$uri');
    }
    if (offline) {
      throw const SocketException('模拟离线');
    }
    return _inner.send(request);
  }

  @override
  void close() {
    _inner.close();
  }
}

class _LocalAnalyticsServer {
  _LocalAnalyticsServer._(this._server) {
    _subscription = _server.listen((request) {
      unawaited(_handleRequest(request));
    });
  }

  static Future<_LocalAnalyticsServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _LocalAnalyticsServer._(server);
  }

  final HttpServer _server;
  late final StreamSubscription<HttpRequest> _subscription;
  final List<_CapturedAnalyticsRequest> _requests =
      <_CapturedAnalyticsRequest>[];
  final List<String> protocolErrors = <String>[];
  bool _closed = false;

  int get port => _server.port;

  Uri get endpoint => Uri.parse('http://127.0.0.1:$port/api/stat');

  List<_CapturedAnalyticsRequest> get requests =>
      List<_CapturedAnalyticsRequest>.unmodifiable(_requests);

  Iterable<Map<String, Object?>> get allEvents =>
      _requests.expand((request) => request.events);

  Future<void> _handleRequest(HttpRequest request) async {
    final remoteAddress =
        request.connectionInfo?.remoteAddress.address ?? 'unknown';
    try {
      if (request.method != 'POST' || request.uri.path != '/api/stat') {
        protocolErrors.add('收到非统计请求：${request.method} ${request.uri}');
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final raw = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['events'] is! List) {
        protocolErrors.add('请求体不是 {"events": [...]}：$raw');
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }

      final rawEvents = decoded['events']! as List<dynamic>;
      final events = <Map<String, Object?>>[];
      final rejected = <Map<String, Object?>>[];
      for (var i = 0; i < rawEvents.length; i++) {
        final item = rawEvents[i];
        if (item is! Map) {
          rejected.add(<String, Object?>{'index': i, 'code': 'INVALID_EVENT'});
          protocolErrors.add('第 $i 条事件不是对象：$item');
          continue;
        }
        final event = <String, Object?>{
          for (final entry in item.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
        final type = event['event_type'];
        final installId = event['install_id'];
        final exactFields =
            event.keys.toSet().length == analyticsWireFieldWhitelist.length &&
                event.keys.every(analyticsWireFieldWhitelist.contains);
        final syntheticInstallId = installId is String &&
            installId.startsWith('11111111-1111-4111-8111-');
        if ((type == 'install' || type == 'active') &&
            exactFields &&
            syntheticInstallId &&
            event['platform'] == AnalyticsConfig.platform) {
          events.add(event);
        } else {
          rejected.add(<String, Object?>{'index': i, 'code': 'INVALID_EVENT'});
          protocolErrors.add('第 $i 条不是合成 install/active：$event');
        }
      }

      _requests.add(
        _CapturedAnalyticsRequest(
          remoteAddress: remoteAddress,
          uri: request.uri,
          events: events,
        ),
      );

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, Object?>{
            'ok': true,
            'accepted': events.length,
            'rejected': rejected,
          }),
        );
      await request.response.close();
    } on Object catch (error) {
      protocolErrors.add('本地 mock 处理失败：$error');
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } on Object {
        // 响应已关闭时忽略收尾错误。
      }
    }
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _subscription.cancel();
    await _server.close(force: true);
  }
}

class _CapturedAnalyticsRequest {
  const _CapturedAnalyticsRequest({
    required this.remoteAddress,
    required this.uri,
    required this.events,
  });

  final String remoteAddress;
  final Uri uri;
  final List<Map<String, Object?>> events;
}

class _MemoryPreferences extends Fake implements SharedPreferences {
  final Map<String, Object?> _values = <String, Object?>{};

  @override
  String? getString(String key) => _values[key] as String?;

  @override
  int? getInt(String key) => _values[key] as int?;

  @override
  Future<bool> setString(String key, String value) async {
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> setInt(String key, int value) async {
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }
}
