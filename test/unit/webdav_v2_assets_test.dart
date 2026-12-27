import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_assets.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:path/path.dart' as p;

class _Transport implements WebDavV2Transport {
  final objects = <String, List<int>>{};
  int gets = 0;
  int puts = 0;

  @override
  Future<WebDavV2Response> get(String path) async {
    gets++;
    final body = objects[path];
    return body == null
        ? const WebDavV2Response(statusCode: HttpStatus.notFound)
        : WebDavV2Response(statusCode: HttpStatus.ok, body: body);
  }

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    expect(ifMatch, isNull);
    expect(ifNoneMatch, '*');
    puts++;
    if (objects.containsKey(path)) {
      return const WebDavV2Response(statusCode: HttpStatus.preconditionFailed);
    }
    objects[path] = body;
    return const WebDavV2Response(statusCode: HttpStatus.created);
  }
}

void main() {
  late Directory workspace;
  late Directory first;
  late Directory second;
  late _Transport transport;
  late WebDavV2Assets sender;
  late WebDavV2Assets receiver;

  Future<File> writeAttachment(
    Directory root,
    String folder,
    String name,
    List<int> bytes,
  ) async {
    final file = File(p.join(root.path, folder, name));
    await file.parent.create(recursive: true);
    return file.writeAsBytes(bytes);
  }

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('webdav-v2-assets-');
    first = await Directory(p.join(workspace.path, 'first device')).create();
    second = await Directory(p.join(workspace.path, 'second device')).create();
    transport = _Transport();
    sender = WebDavV2Assets(transport, dataDirectory: () async => first);
    receiver = WebDavV2Assets(transport, dataDirectory: () async => second);
  });

  tearDown(() async {
    await workspace.delete(recursive: true);
  });

  test('uploads one object for shared bytes and round trips across roots',
      () async {
    const bytes = [3, 1, 4];
    final digest = sha256.convert(bytes);
    final image = await writeAttachment(first, 'images', 'image.PNG', bytes);
    final attachment =
        await writeAttachment(first, 'attachments', 'file (1).PDF', bytes);
    const external = '[remote](https://example.com/a?path=file://example)';
    final content = '![image](file://${image.path})\n'
        '[attachment](<file://${attachment.path}> "label")\n$external';
    final canonical = '![image](inkpaper-asset://$digest.png)\n'
        '[attachment](<inkpaper-asset://$digest.pdf> "label")\n$external';
    expect(await sender.encode(content), canonical);
    expect(transport.objects, {'assets/$digest': bytes});
    expect(transport.puts, 1);
    final localized = await receiver.decode(canonical);
    final resolvedImagesDir =
        await Directory(p.join(second.path, 'images')).resolveSymbolicLinks();
    final expectedImagesUri = toLocalFileUri(resolvedImagesDir);
    expect(localized, contains('$expectedImagesUri/'));
    expect(localized, contains('sync_v2_$digest.png'));
    expect(localized, contains('sync_v2_$digest.pdf'));
    expect(localized, endsWith(external));
    expect(await receiver.encode(localized), canonical);
    expect(transport.objects, hasLength(1));
  });

  test('denies other paths and neutralizes incoming local destinations',
      () async {
    final private = await writeAttachment(first, '', 'private.txt', [1]);
    await Directory(p.join(first.path, 'images')).create();
    final traversal =
        'file://${p.join(first.path, 'images', '..', 'private.txt')}';
    final content = '[private](file://${private.path})\n[other]($traversal)';
    const sanitized = '[private](inkpaper-asset-unavailable:)\n'
        '[other](inkpaper-asset-unavailable:)';
    await expectLater(
      sender.encode(content),
      throwsA(
        isA<WebDavV2AssetException>().having(
          (error) => error.failure,
          'failure',
          WebDavV2AssetFailure.unsafeLocalPath,
        ),
      ),
    );
    expect(await receiver.decode(content), sanitized);
    expect(transport.gets, 0);
    expect(transport.puts, 0);
  });

  test(
      'translates local relative media but preserves server and web references',
      () async {
    await writeAttachment(first, 'images', 'imported.jpg', [7]);
    final digest = sha256.convert([7]);
    const server = '![server](/o/r/id) [legacy](attachments/report.pdf) '
        '[docs](/docs/api) ![](//cdn.example.com/a.png) '
        '[next](./part2.md) [parent](../index.md)';
    const image = '![legacy local](images/imported.jpg)';
    expect(
      await sender.encode('$image $server'),
      '![legacy local](inkpaper-asset://$digest.jpg) $server',
    );
    expect(
      await receiver.decode(
        '$image ![windows](C:/private.jpg) $server',
      ),
      '![legacy local](inkpaper-asset-unavailable:) '
      '![windows](inkpaper-asset-unavailable:) $server',
    );
  });

  test('stops the upload when an attachment is missing or oversized', () async {
    await Directory(p.join(first.path, 'images')).create();
    await expectLater(
      sender.encodePath('images/missing.jpg'),
      throwsA(
        isA<WebDavV2AssetException>().having(
          (error) => error.failure,
          'failure',
          WebDavV2AssetFailure.unavailable,
        ),
      ),
    );
    final large = File(p.join(first.path, 'images', 'too-large.jpg'));
    final handle = await large.open(mode: FileMode.write);
    try {
      await handle.truncate(64 * 1024 * 1024 + 1);
    } finally {
      await handle.close();
    }
    await expectLater(
      sender.encodePath('images/too-large.jpg'),
      throwsA(
        isA<WebDavV2AssetException>().having(
          (error) => error.failure,
          'failure',
          WebDavV2AssetFailure.tooLarge,
        ),
      ),
    );
    expect(transport.puts, 0);
  });

  test('rejects corrupt bytes and invalid remote reference names', () async {
    final digest = sha256.convert([1]);
    transport.objects['assets/$digest'] = [2];
    final corruptData = throwsA(
      isA<WebDavV2Exception>().having(
        (error) => error.failure,
        'failure',
        WebDavV2Failure.corruptData,
      ),
    );
    await expectLater(
      receiver.decodePath('inkpaper-asset://$digest.jpg'),
      corruptData,
    );
    expect(await Directory(p.join(second.path, 'images')).list().toList(), []);
    await expectLater(
      receiver.decodePath('inkpaper-asset://$digest.jpg/../../manifest.json'),
      corruptData,
    );
    expect(transport.gets, 1);
  });

  test(
      'accepts 412 for content-addressed duplicate without re-downloading and caches digest',
      () async {
    final file = await writeAttachment(first, 'attachments', 'report.pdf', [1]);
    final digest = sha256.convert([1]);
    transport.objects['assets/$digest'] = [1];
    final ref = await sender.encodePath('file://${file.path}');
    expect(ref, 'inkpaper-asset://$digest.pdf');
    expect(transport.puts, 1);
    expect(transport.gets, 0);

    // Subsequent encode hits in-memory verified digest cache.
    expect(
      await sender.encodePath('file://${file.path}'),
      'inkpaper-asset://$digest.pdf',
    );
    expect(transport.puts, 1);
    expect(transport.gets, 0);
  });

  test('supports webdav_images/ relative attachment directory', () async {
    await writeAttachment(first, 'webdav_images', 'legacy.png', [9, 8]);
    final digest = sha256.convert([9, 8]);
    expect(
      await sender.encodePath('webdav_images/legacy.png'),
      'inkpaper-asset://$digest.png',
    );
  });
}
