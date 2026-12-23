// ============================================================
// B2 录音文件存储：RecordingStorageService
// ============================================================

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_writer.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('inkpaper_recstore_');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  RecordingStorageService make() =>
      RecordingStorageService(documentsDirectory: () async => tmp);

  test('relativePathFor 是 recordings/<id>.wav', () {
    expect(
      RecordingStorageService.relativePathFor('rec-1'),
      'recordings/rec-1.wav',
    );
  });

  test('newRecordingFile → RecordingWriter 写完 → exists 为 true', () async {
    final svc = make();
    final f = await svc.newRecordingFile('rec-1');
    expect(f.path, endsWith('rec-1.wav'));

    final w = RecordingWriter(file: f, sampleRate: 16000);
    await w.open();
    await w.add(Uint8List.fromList(List.filled(3200, 1)));
    await w.finish();

    expect(await svc.exists('recordings/rec-1.wav'), isTrue);
    expect(
      await svc.fileFor('recordings/rec-1.wav').then((x) => x.exists()),
      isTrue,
    );

    // sha256 与 byteLength 可算
    final digest = await svc.sha256Of(f);
    expect(digest.length, 64);
    expect(await svc.byteLengthOf(f), greaterThan(44));
  });

  test('exists 对不存在的路径返回 false', () async {
    expect(await make().exists('recordings/nope.wav'), isFalse);
  });

  test('delete 删文件，不报错', () async {
    final svc = make();
    final f = await svc.newRecordingFile('rec-del');
    await f.writeAsBytes(List<int>.filled(100, 0));
    await svc.delete('recordings/rec-del.wav');
    expect(await f.exists(), isFalse);
    await svc.delete('recordings/rec-del.wav'); // 再删一次不报错
  });

  test('looksLikeWav 判断 magick', () {
    final wav = Uint8List(12)
      ..[0] = 0x52
      ..[1] = 0x49
      ..[2] = 0x46
      ..[3] = 0x46
      ..[8] = 0x57
      ..[9] = 0x41
      ..[10] = 0x56
      ..[11] = 0x45;
    expect(RecordingStorageService.looksLikeWav(wav), isTrue);
    expect(
      RecordingStorageService.looksLikeWav(Uint8List.fromList([1, 2, 3])),
      isFalse,
    );
  });

  test('listFileNames 列出 recordings 目录下的文件', () async {
    final svc = make();
    await (await svc.newRecordingFile('a')).writeAsBytes([1]);
    await (await svc.newRecordingFile('b')).writeAsBytes([1]);
    final names = await svc.listFileNames();
    expect(names.toSet(), {'a.wav', 'b.wav'});
  });
}
