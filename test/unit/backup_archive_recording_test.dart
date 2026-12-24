// ============================================================
// B3 完整备份与导出：录音随包（方案 6.3）
//   - includeRecordings 时把 note_recordings 的录音打进 recording_manifest.json
//   - 解包时把录音写回 recordings 目录，返回 RestoredRecording 清单
//   - 旧备份（无 recording_manifest.json）按无录音读取
//   - sha256 校验：损坏的条目跳过，不整包失败
// ============================================================

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/backup_archive_service.dart';

Note _note(String id, {String content = '正文'}) => Note(
      id: id,
      content: content,
      createdAt: DateTime(2026, 12, 19),
      updatedAt: DateTime(2026, 12, 19),
    );

/// 一段假 WAV（就 128 字节的随机数据 + 前缀）。
Uint8List _wav(int seed) =>
    Uint8List.fromList(List<int>.generate(128, (i) => (i + seed) & 0xFF));

void main() {
  late Directory imagesDir;
  late Directory recordingsDir;
  late BackupArchiveService service;

  setUp(() async {
    imagesDir = await Directory.systemTemp.createTemp('inkpaper_bk_img_');
    recordingsDir = await Directory.systemTemp.createTemp('inkpaper_bk_rec_');
    service = BackupArchiveService(
      imagesDirectoryProvider: () async => imagesDir,
      recordingsDirectoryProvider: () async => recordingsDir,
      tempDirectoryProvider: () async => Directory.systemTemp,
    );
  });

  tearDown(() async {
    for (final d in [imagesDir, recordingsDir]) {
      if (await d.exists()) {
        await d.delete(recursive: true);
      }
    }
  });

  Future<NoteRecording> addRecording(
    String id,
    String noteId, {
    int seed = 1,
    int sortOrder = 0,
  }) async {
    final bytes = _wav(seed);
    final file = File('${recordingsDir.path}/$id.wav');
    await file.writeAsBytes(bytes, flush: true);
    return NoteRecording(
      recordingId: id,
      noteId: noteId,
      relativePath: 'recordings/$id.wav',
      durationMs: 1500,
      byteLength: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      createdAt: DateTime(2026, 12, 19),
      sortOrder: sortOrder,
      modelVersion: 'v1',
    );
  }

  test('includeRecordings: 录音进 recording_manifest.json，解包还原到 recordings 目录',
      () async {
    final rec = await addRecording('rec-1', 'n1');
    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );

    expect(built.recordingCount, 1);
    expect(built.missingRecordingCount, 0);

    // 包里应该有 recording_manifest.json 与 recordings/rec-1.wav
    final archive = ZipDecoder().decodeBytes(built.bytes);
    final names = archive.files.map((f) => f.name).toList();
    expect(names, contains('recording_manifest.json'));
    expect(names, contains('recordings/rec-1.wav'));

    final decoded = await service.decodeArchive(built.bytes);
    expect(decoded.restoredRecordingCount, 1);
    final r = decoded.restoredRecordings.single;
    expect(r.recordingId, 'rec-1');
    expect(r.noteId, 'n1');
    expect(r.relativePath, 'recordings/rec-1.wav');
    expect(r.durationMs, 1500);
    expect(r.sortOrder, 0);
    expect(r.sha256, rec.sha256);
    expect(File('${recordingsDir.path}/rec-1.wav').existsSync(), isTrue);
  });

  test('不传 includeRecordings 时不打录音（旧行为不变）', () async {
    final rec = await addRecording('rec-1', 'n1');
    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      recordings: [rec],
    );

    expect(built.recordingCount, 0);
    final archive = ZipDecoder().decodeBytes(built.bytes);
    expect(
      archive.files.map((f) => f.name).contains('recording_manifest.json'),
      isFalse,
    );
  });

  test('旧备份（无 recording_manifest.json）按无录音读取', () async {
    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
    );
    final decoded = await service.decodeArchive(built.bytes);
    expect(decoded.restoredRecordingCount, 0);
    expect(decoded.restoredRecordings, isEmpty);
  });

  test('录音文件缺失 → missingRecordingCount 计数，不打断打包', () async {
    final rec = await addRecording('rec-1', 'n1');
    await File('${recordingsDir.path}/rec-1.wav').delete();

    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );
    expect(built.recordingCount, 0);
    expect(built.missingRecordingCount, 1);
    // 笔记本身照常导出
    final decoded = await service.decodeArchive(built.bytes);
    expect(decoded.entries, hasLength(1));
  });

  test('sha256 对不上 → 该段跳过，其它段照常还原', () async {
    final rec1 = await addRecording('rec-1', 'n1');
    final rec2 = await addRecording('rec-2', 'n1', seed: 2, sortOrder: 1);

    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec1, rec2],
    );

    // 篡改包里 rec-1 的字节后再解包
    final archive = ZipDecoder().decodeBytes(built.bytes);
    final out = Archive();
    for (final f in archive.files) {
      final content = f.content as List<int>;
      if (f.name == 'recordings/rec-1.wav') {
        final bad = Uint8List.fromList(content);
        bad[0] = (bad[0] + 1) & 0xFF;
        out.addFile(ArchiveFile(f.name, bad.length, bad));
      } else {
        out.addFile(ArchiveFile(f.name, content.length, content));
      }
    }
    final tampered = ZipEncoder().encode(out)!;

    final decoded = await service.decodeArchive(Uint8List.fromList(tampered));
    expect(decoded.restoredRecordings.map((r) => r.recordingId), ['rec-2']);

    // 另一段应该还在
    expect(File('${recordingsDir.path}/rec-2.wav').existsSync(), isTrue);
  });

  test('录音只打「笔记还在」的：已删的笔记录音不进包', () async {
    final rec = await addRecording('rec-1', 'n1');
    final built = await service.buildArchive(
      notes: [_note('other')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );
    expect(built.recordingCount, 0);
  });

  test('同 recordingId 已存在且内容不同 → 改名避让，不覆盖本机原文件', () async {
    final rec = await addRecording('rec-1', 'n1');

    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );

    // 本机已有一份同名但内容不同的 rec-1.wav
    await File('${recordingsDir.path}/rec-1.wav')
        .writeAsBytes(Uint8List.fromList(List<int>.filled(10, 9)));

    final decoded = await service.decodeArchive(built.bytes);
    expect(decoded.restoredRecordingCount, 1);
    final r = decoded.restoredRecordings.single;
    expect(r.recordingId, isNot('rec-1'));
    expect(r.relativePath, contains('rec-1_restored_'));
    // 原文件没被覆盖
    expect(
      await File('${recordingsDir.path}/rec-1.wav').readAsBytes(),
      Uint8List.fromList(List<int>.filled(10, 9)),
    );
  });

  test('manifest 记录全部字段（sortOrder/transcriptionStatus/modelVersion）', () async {
    final rec = await addRecording('rec-1', 'n1', seed: 5);
    await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );
    final built = await service.buildArchive(
      notes: [_note('n1')],
      format: BackupContentFormat.json,
      includeImages: false,
      includeRecordings: true,
      recordings: [rec],
    );
    final archive = ZipDecoder().decodeBytes(built.bytes);
    final manifestFile =
        archive.files.firstWhere((f) => f.name == 'recording_manifest.json');
    final json = jsonDecode(
      utf8.decode(manifestFile.content as List<int>),
    ) as Map<String, dynamic>;
    final item = (json['recordings'] as List).single as Map<String, dynamic>;
    expect(item['recordingId'], 'rec-1');
    expect(item['noteId'], 'n1');
    expect(item['sortOrder'], 0);
    expect(item['transcriptionStatus'], 'done');
    expect(item['modelVersion'], 'v1');
    expect(item['durationMs'], 1500);
  });
}
