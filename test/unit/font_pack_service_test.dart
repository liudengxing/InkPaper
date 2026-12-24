import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/font_pack_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('downloads default to Gitee and keeps an explicit GitHub choice',
      () async {
    SharedPreferences.setMockInitialValues({});
    final service = FontPackService();
    expect(await service.source(), FontSource.gitee);
    await service.setSource(FontSource.github);
    expect(await FontPackService().source(), FontSource.github);
  });

  group('downloads', () {
    const raw =
        'https://raw.githubusercontent.com/liudengxing/InkPaper/main/fonts/'
        'sourceHanSerif/SourceHanSerifCN-Regular.otf';
    const contents = 'https://api.github.com/repos/liudengxing/InkPaper/'
        'contents/fonts/sourceHanSerif/SourceHanSerifCN-Regular.otf?ref=main';
    late Directory support;
    late FontPackService service;
    late FontPack pack;
    late List<Uri> urls;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('font-pack-test-');
      addTearDown(() => support.delete(recursive: true));
      service = FontPackService(supportDirectory: () async => support);
      final original = (await service.find('sourceHanSerif'))!;
      final face = original.faces.first;
      pack = FontPack.fromJson({
        'id': original.id,
        'family': original.family,
        'label': original.label,
        'faces': [
          {'name': face.name, 'bytes': face.bytes, 'sha256': face.sha256},
        ],
      });
      urls = [];
    });

    Future<bool> prepare(
      FontSource source,
      Future<HttpClientResponse> Function(Uri, _FontHeaders) respond,
    ) =>
        HttpOverrides.runZoned(
          () => service.prepare(pack, downloadFrom: source),
          createHttpClient: (_) => _FontClient((uri) {
            urls.add(uri);
            return _FontRequest((headers) => respond(uri, headers));
          }),
        );

    test('GitHub raw timeout retries Contents API with raw media headers',
        () async {
      final font = File(p.join('fonts', pack.id, pack.faces.single.name));
      expect(
        await prepare(FontSource.github, (uri, headers) async {
          if (uri.toString() == raw) {
            throw TimeoutException('raw timed out');
          }
          expect(
            headers.values[HttpHeaders.acceptHeader],
            'application/vnd.github.raw+json',
          );
          expect(
            headers.values[HttpHeaders.userAgentHeader],
            'InkPaper-Release-Check',
          );
          return _FontResponse(await font.readAsBytes());
        }),
        isTrue,
      );
      expect(urls, [Uri.parse(raw), Uri.parse(contents)]);
    });

    test('Contents API bytes still have to pass SHA-256 validation', () async {
      final face = pack.faces.single;
      final bytes =
          await File(p.join('fonts', pack.id, face.name)).readAsBytes();
      bytes[bytes.length - 1] ^= 1;
      await expectLater(
        prepare(FontSource.github, (uri, _) async {
          if (uri.toString() == raw) {
            throw const SocketException('offline');
          }
          return _FontResponse(bytes);
        }),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Font checksum mismatch',
          ),
        ),
      );
      expect(urls, [Uri.parse(raw), Uri.parse(contents)]);
      expect(
        await Directory(p.join(support.path, 'font_packs')).exists(),
        isFalse,
      );
    });

    test('GitHub raw size mismatch stops without a retry', () async {
      await expectLater(
        prepare(FontSource.github, (_, __) async => _FontResponse([0])),
        throwsFormatException,
      );
      expect(urls, [Uri.parse(raw)]);
    });

    test('GitHub raw HTTP errors stop without a retry', () async {
      await expectLater(
        prepare(
          FontSource.github,
          (_, __) async => _FontResponse([], statusCode: HttpStatus.notFound),
        ),
        throwsFormatException,
      );
      expect(urls, [Uri.parse(raw)]);
    });

    test('GitHub connection failure retries only once', () async {
      await expectLater(
        prepare(FontSource.github, (_, __) async {
          throw const SocketException('offline');
        }),
        throwsA(isA<SocketException>()),
      );
      expect(urls, [Uri.parse(raw), Uri.parse(contents)]);
    });

    test('Gitee compressed font is verified after decompression', () async {
      final file =
          File(p.join('fonts', pack.id, '${pack.faces.single.name}.gz'));
      expect(
        await prepare(FontSource.gitee, (uri, _) async {
          expect(uri.path, endsWith('.gz'));
          return _FontResponse(await file.readAsBytes());
        }),
        isTrue,
      );
      expect(urls, hasLength(1));
    });

    test('Gitee connection failure stays on Gitee', () async {
      await expectLater(
        prepare(FontSource.gitee, (_, __) async {
          throw const SocketException('offline');
        }),
        throwsA(isA<SocketException>()),
      );
      expect(
        urls,
        [
          Uri.parse(
            '${FontSource.gitee.base}${pack.id}/${pack.faces.single.name}.gz',
          ),
        ],
      );
    });

    test('传输进度只增不减，校验成功才报告 100%', () async {
      final original = (await service.find('sourceHanSerif'))!;
      final face = original.faces.first;
      final bytes =
          await File(p.join('fonts', original.id, face.name)).readAsBytes();
      final cut = bytes.length ~/ 2;
      final filtered = FontPack.fromJson({
        'id': original.id,
        'family': original.family,
        'label': original.label,
        'faces': [
          {'name': face.name, 'bytes': bytes.length, 'sha256': face.sha256},
        ],
      });
      final reports = <double>[];
      final restore = HttpOverrides.current;
      HttpOverrides.global = _PartialFontOverrides(
        _PartialFontResponse(bytes, cut: cut),
      );
      try {
        final ready = await service.prepareWithProgress(
          filtered,
          downloadFrom: FontSource.github,
          onProgress: reports.add,
        );
        expect(ready, isTrue);
      } finally {
        HttpOverrides.global = restore;
      }
      expect(reports.first, 0);
      expect(reports.last, 1);
      expect(reports.length, greaterThan(2));
      for (var i = 1; i < reports.length; i++) {
        expect(reports[i], greaterThanOrEqualTo(reports[i - 1]));
      }
      expect(reports.where((value) => value == 1), hasLength(1));
      expect(reports.every((value) => value >= 0 && value <= 1), isTrue);
    });
  });

  test('loads old font IDs from offline cache and rejects damaged files',
      () async {
    final support = await Directory.systemTemp.createTemp('font-pack-test-');
    addTearDown(() => support.delete(recursive: true));

    FontPackService newSession() =>
        FontPackService(supportDirectory: () async => support);
    final service = newSession();
    final pack = (await service.find('sourceHanSerif'))!;
    expect((await service.find('InkPaperSourceHanSerif'))?.id, pack.id);
    expect(await service.prepare(pack), isFalse);
    expect(
      await Directory(p.join(support.path, 'font_packs')).exists(),
      isFalse,
    );

    final directory = Directory(p.join(support.path, 'font_packs', pack.id));
    await directory.create(recursive: true);
    for (final face in pack.faces) {
      await File(p.join('fonts', pack.id, face.name))
          .copy(p.join(directory.path, face.name));
    }
    final face = pack.faces.first;
    final file = File(p.join(directory.path, face.name));
    final bytes = await file.readAsBytes();
    bytes[0] ^= 1;
    await file.writeAsBytes(bytes);
    expect(await service.prepare(pack), isFalse);

    await File(p.join('fonts', pack.id, face.name)).copy(file.path);
    expect(await service.prepare(pack), isTrue);
    expect(await newSession().prepare(pack), isTrue);
  });
}

class _PartialFontOverrides extends HttpOverrides {
  _PartialFontOverrides(this.chunks);
  final HttpClientResponse chunks;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _PartialFontClient(chunks);
}

class _PartialFontClient extends _FontClient {
  _PartialFontClient(this.chunks) : super((_) => throw UnimplementedError());
  final HttpClientResponse chunks;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _PartialFontRequest(chunks);
  }
}

class _PartialFontRequest extends _FontRequest {
  _PartialFontRequest(this.chunks) : super((_) => throw UnimplementedError());
  final HttpClientResponse chunks;
  @override
  Future<HttpClientResponse> close() async {
    return chunks;
  }
}

class _PartialFontResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _PartialFontResponse(this.bytes, {required this.cut})
      : contentLength = bytes.length,
        super(
          Stream<List<int>>.multi((sink) async {
            sink.add(bytes.sublist(0, cut));
            await Future<void>.delayed(Duration.zero);
            sink.add(bytes.sublist(cut));
            await sink.close();
          }),
        );
  final List<int> bytes;
  final int cut;
  @override
  final int contentLength;
  @override
  final int statusCode = HttpStatus.ok;
  @override
  final _FontHeaders headers = _FontHeaders();
  @override
  bool get isRedirect => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FontClient extends Fake implements HttpClient {
  _FontClient(this.request);

  final HttpClientRequest Function(Uri) request;

  @override
  Duration? connectionTimeout;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => request(url);

  @override
  void close({bool force = false}) {}
}

class _FontRequest extends Fake implements HttpClientRequest {
  _FontRequest(this.respond);

  final Future<HttpClientResponse> Function(_FontHeaders) respond;

  @override
  final _FontHeaders headers = _FontHeaders();

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() => respond(headers);
}

class _FontHeaders extends Fake implements HttpHeaders {
  final values = <String, Object>{};

  @override
  ContentType? get contentType => null;

  @override
  String? value(String name) => values[name] as String?;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = value;
  }
}

class _FontResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _FontResponse(List<int> bytes, {this.statusCode = HttpStatus.ok})
      : contentLength = bytes.length,
        super(Stream.value(bytes));

  @override
  final int contentLength;

  @override
  final _FontHeaders headers = _FontHeaders();

  @override
  bool get isRedirect => false;

  @override
  final int statusCode;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
