import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:inkpaper/utils/live_photo_utils.dart';
import 'package:inkpaper/utils/media_paths.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';

/// 备份包内部的内容格式。
///
/// 无论选哪种格式，导出的都是同一个 ZIP 容器，区别只在正文以什么文件存：
/// - [json] → `notes.json`
/// - [markdown] → `note_1.md`、`note_2.md` …
/// - [txt] → `notes.txt`
/// - [html] → `notes.html`（只读，不可再导入）
enum BackupContentFormat {
  json('JSON'),
  markdown('Markdown'),
  txt('TXT'),
  html('HTML');

  const BackupContentFormat(this.label);

  /// 对外展示 / 历史记录里用的名字。
  final String label;

  static BackupContentFormat? fromLabel(String? value) {
    if (value == null) {
      return null;
    }
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty) {
      return null;
    }
    for (final format in BackupContentFormat.values) {
      if (format.label.toLowerCase() == normalized ||
          format.name == normalized) {
        return format;
      }
    }
    return null;
  }
}

/// 随 JSON 备份迁移的 Obsidian 来源身份。
class BackupObsidianRegistry {
  BackupObsidianRegistry({
    required Iterable<ObsidianImportSource> sources,
    required Iterable<ObsidianImportBinding> bindings,
  })  : sources = List<ObsidianImportSource>.unmodifiable(sources),
        bindings = List<ObsidianImportBinding>.unmodifiable(bindings);

  final List<ObsidianImportSource> sources;
  final List<ObsidianImportBinding> bindings;
}

/// 打包结果。
class BackupArchiveBuildResult {
  const BackupArchiveBuildResult({
    required this.bytes,
    required this.format,
    required this.noteCount,
    required this.imageCount,
    required this.missingImageCount,
    this.videoCount = 0,
    this.missingVideoCount = 0,
    this.skippedVideoCount = 0,
    this.recordingCount = 0,
    this.missingRecordingCount = 0,
  });

  final Uint8List bytes;
  final BackupContentFormat format;
  final int noteCount;

  /// 真正塞进包里的图片数量。
  final int imageCount;

  /// 正文引用了、但本地找不到文件的图片数量。
  final int missingImageCount;

  /// 真正塞进包里的视频数量。
  final int videoCount;

  /// 正文引用了、但本地找不到文件的视频数量。
  final int missingVideoCount;

  /// 因为体积超过上限而没打包的视频数量。
  final int skippedVideoCount;

  /// 真正塞进包里的录音数量。
  final int recordingCount;

  /// 有引用、但本地找不到文件的录音数量。
  final int missingRecordingCount;
}

/// 落盘版打包结果：字节在 [file] 里，计数与 [BackupArchiveBuildResult] 一致。
///
/// 只有能给「文件路径」的调用方（分享、复制到应用目录）才用得上它；
/// 需要整包字节的入口走 [BackupArchiveService.buildArchive]。
class BackupArchiveFileResult {
  const BackupArchiveFileResult({
    required this.file,
    required this.format,
    required this.noteCount,
    required this.imageCount,
    required this.missingImageCount,
    this.videoCount = 0,
    this.missingVideoCount = 0,
    this.skippedVideoCount = 0,
    this.recordingCount = 0,
    this.missingRecordingCount = 0,
  });

  final File file;
  final BackupContentFormat format;
  final int noteCount;
  final int imageCount;
  final int missingImageCount;
  final int videoCount;
  final int missingVideoCount;
  final int skippedVideoCount;
  final int recordingCount;
  final int missingRecordingCount;
}

/// 解包后的一份正文文件（图片路径已重写成本地可读路径）。
class BackupArchiveEntry {
  const BackupArchiveEntry({required this.name, required this.content});

  final String name;
  final String content;
}

/// 备份包里还原出来的一段录音（尚未落库，由调用方写进 note_recordings）。
///
/// noteId 是备份包里的**原** noteId；调用方按导入后「原 id → 新 id」的映射
/// 改写后再入库（`asNewNotes` 会换新 id）。
class RestoredRecording {
  const RestoredRecording({
    required this.recordingId,
    required this.noteId,
    required this.relativePath,
    required this.mimeType,
    required this.durationMs,
    required this.byteLength,
    required this.sha256,
    required this.sortOrder,
    required this.transcriptionStatus,
    this.createdAt,
    this.modelVersion,
  });

  final String recordingId;
  final String noteId;
  final String relativePath;
  final String mimeType;
  final int durationMs;
  final int byteLength;
  final String sha256;
  final int sortOrder;
  final String transcriptionStatus;
  final DateTime? createdAt;
  final String? modelVersion;
}

/// 解包结果。
class DecodedBackupArchive {
  const DecodedBackupArchive({
    required this.format,
    required this.entries,
    required this.restoredImageCount,
    this.restoredVideoCount = 0,
    this.restoredLocalPaths = const [],
    this.obsidianRegistry,
    this.restoredRecordings = const [],
    this.restoredRecordingCount = 0,
  });

  final BackupContentFormat format;
  final List<BackupArchiveEntry> entries;

  /// 从包里还原到本地的图片数量。
  final int restoredImageCount;

  /// 从包里还原到本地的视频数量。
  final int restoredVideoCount;

  /// 本次解包新写进本机磁盘的资源文件（绝对路径，不带 `file://`）。
  ///
  /// 导入失败或一条笔记都没落库时按这份清单回滚，因此写入时必须保证
  /// 「清单里的都是本次新建的文件」——文件名在落盘前先做过查重。
  final List<String> restoredLocalPaths;

  /// JSON 备份里的来源与映射；旧备份没有这个保留文件时为 null。
  final BackupObsidianRegistry? obsidianRegistry;

  /// 还原出来的录音（文件已写入 recordings 目录），待调用方写回 note_recordings。
  final List<RestoredRecording> restoredRecordings;

  /// 从包里还原到本地的录音数量。
  final int restoredRecordingCount;
}

/// 把笔记打包成「正文 + 图片」的 ZIP，以及把 ZIP 解回可导入的正文。
///
/// 之所以所有格式统一走 ZIP：JSON / TXT 这类纯文本格式本身没法携带二进制图片，
/// 之前只有 Markdown 分支会把图片写进包，其余格式的「包含图片」开关等于摆设。
class BackupArchiveService {
  BackupArchiveService({
    Future<Directory> Function()? imagesDirectoryProvider,
    Future<Directory> Function()? recordingsDirectoryProvider,
    Future<Directory> Function()? tempDirectoryProvider,
    DateTime Function()? now,
    int? maxSingleVideoBytes,
    int? maxVideosTotalBytes,
    Future<void> Function()? beforeDecodeEntries,
    Future<void> Function(File file, List<int> bytes)? resourceWriter,
  })  : _imagesDirectoryProvider =
            imagesDirectoryProvider ?? _defaultImagesDirectory,
        _recordingsDirectoryProvider =
            recordingsDirectoryProvider ?? _defaultRecordingsDirectory,
        _tempDirectoryProvider = tempDirectoryProvider ?? getTemporaryDirectory,
        _now = now ?? DateTime.now,
        _maxSingleVideoBytes =
            maxSingleVideoBytes ?? defaultMaxSingleVideoBytes,
        _maxVideosTotalBytes =
            maxVideosTotalBytes ?? defaultMaxVideosTotalBytes,
        _beforeDecodeEntries = beforeDecodeEntries,
        _resourceWriter = resourceWriter;

  /// 图片落地目录（导出时找图、导入时存图都用它）。
  final Future<Directory> Function() _imagesDirectoryProvider;

  /// 录音目录（`<documents>/recordings`）：导出时找录音文件、导入时存回去。
  final Future<Directory> Function() _recordingsDirectoryProvider;

  /// 时间源。还原文件名用它拼时间戳，测试可以固定住验证同毫秒行为。
  final DateTime Function() _now;

  /// 仅供测试：资源落盘之后、正文读取之前插一个可能抛错的钩子，用来验证
  /// 「附件已写进磁盘、正文读取失败」时本批文件会被统一回滚。生产调用不传。
  final Future<void> Function()? _beforeDecodeEntries;

  /// 仅供测试：替换单个资源文件的写入动作，用来模拟「写进去几个字节就抛
  /// 错」的真机磁盘异常（进程被杀、存储配额耗尽）。生产调用不传。
  final Future<void> Function(File file, List<int> bytes)? _resourceWriter;

  /// 打包时暂存 zip 的基准目录。
  ///
  /// 用 `getTemporaryDirectory()` 而不是 `Directory.systemTemp`：后者在授权
  /// 范围外（见 `apk_install_service` 的同类注释），写进去的文件再想分享出去
  /// 会被 FileProvider 拒掉。
  final Future<Directory> Function() _tempDirectoryProvider;

  static Future<Directory> _defaultImagesDirectory() async {
    final docs = await getAppDataDirectory();
    return Directory('${docs.path}/images');
  }

  static Future<Directory> _defaultRecordingsDirectory() async {
    final docs = await getAppDataDirectory();
    return Directory('${docs.path}/recordings');
  }

  static const String archiveVersion = '2.0';
  static const String manifestName = 'backup_manifest.json';
  static const String resourceManifestName = 'resource_manifest.json';
  static const String recordingManifestName = 'recording_manifest.json';
  static const String obsidianRegistryName = 'obsidian_import_registry.json';
  static const String obsidianRegistryVersion = '1.0';
  static const String resourceDirName = 'resources';
  static const String recordingDirName = 'recordings';

  static const Set<String> _reservedNames = {
    manifestName,
    resourceManifestName,
    recordingManifestName,
    obsidianRegistryName,
  };

  /// 单段视频进本地备份包的上限。
  ///
  /// ZIP 是在内存里整块编码的（`ZipEncoder().encode`），视频本身又压不动，
  /// 不设限等于拿低端机的堆在赌。超过上限的视频跳过并计数，
  /// 用户改用 WebDAV 备份即可（那条链路是按文件流式上传的）。
  static const int defaultMaxSingleVideoBytes = 150 * 1024 * 1024;

  /// 一次备份里所有视频的合计上限。
  static const int defaultMaxVideosTotalBytes = 200 * 1024 * 1024;

  final int _maxSingleVideoBytes;
  final int _maxVideosTotalBytes;

  // ---------------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------------

  /// 生成备份 ZIP。
  ///
  /// [markdownExporter] 由调用方注入（复用数据库层的 Markdown 序列化），
  /// 不传时退化成带 Front Matter 的简单实现。
  ///
  /// 打包本身全程落盘（见 [buildArchiveToFile]），只有最后要交给系统选择器或
  /// 加密时才把整包读成字节 —— 那一次副本无法避免，但组装阶段的中间数组
  /// 已经省掉了。
  Future<BackupArchiveBuildResult> buildArchive({
    required List<Note> notes,
    required BackupContentFormat format,
    required bool includeImages,
    bool includeVideos = false,
    bool includeRecordings = false,
    List<NoteRecording> recordings = const [],
    BackupObsidianRegistry? obsidianRegistry,
    String Function(Note note)? markdownExporter,
    DateTime? now,
  }) async {
    final baseDir = await _tempDirectoryProvider();
    final tempDir = await baseDir.createTemp('inkpaper_backup_');
    final target = File('${tempDir.path}/backup.zip');
    try {
      final packed = await buildArchiveToFile(
        target: target,
        notes: notes,
        format: format,
        includeImages: includeImages,
        includeVideos: includeVideos,
        includeRecordings: includeRecordings,
        recordings: recordings,
        obsidianRegistry: obsidianRegistry,
        markdownExporter: markdownExporter,
        now: now,
      );
      return BackupArchiveBuildResult(
        bytes: await target.readAsBytes(),
        format: packed.format,
        noteCount: packed.noteCount,
        imageCount: packed.imageCount,
        missingImageCount: packed.missingImageCount,
        videoCount: packed.videoCount,
        missingVideoCount: packed.missingVideoCount,
        skippedVideoCount: packed.skippedVideoCount,
        recordingCount: packed.recordingCount,
        missingRecordingCount: packed.missingRecordingCount,
      );
    } finally {
      // 失败时临时目录里会留一个写了一半的 zip，按「本次新增」清掉。
      await _deleteQuietly(tempDir);
    }
  }

  static final RegExp _markdownMediaRegex = RegExp(r'!\[([^\]]*)\]\(([^)\s]+)');
  static final RegExp _windowsDrivePrefixRegex = RegExp(r'^[A-Za-z]:[\\/]');

  /// 生成备份 ZIP 并直接写到 [target]。
  ///
  /// 和 `ZipEncoder().encode(archive)` 的关键差别是**不把整包攒在内存里**：
  /// 视频条目按 1MB 块从源文件流进 zip 的输出流，峰值只跟单块缓冲有关，
  /// 不再随附件总量线性上涨。图片仍读成字节再压缩 —— 动图的片段要从字节里
  /// 切，本来就得整张读出来，而单张图片的额外拷贝只在处理它自己那一瞬间存在。
  ///
  /// 视频必须走 STORE（不压缩）：`ZipEncoder` 的压缩分支会先把整个条目读成
  /// 一个 `Uint8List` 再压，正好把刚省下的内存又拿回来；150MB 的视频在那条
  /// 路上要两份 150MB。视频本来就压不动，存原样体积几乎不变。
  Future<BackupArchiveFileResult> buildArchiveToFile({
    required File target,
    required List<Note> notes,
    required BackupContentFormat format,
    required bool includeImages,
    bool includeVideos = false,
    bool includeRecordings = false,
    List<NoteRecording> recordings = const [],
    BackupObsidianRegistry? obsidianRegistry,
    String Function(Note note)? markdownExporter,
    DateTime? now,
  }) async {
    final exportedAt = now ?? DateTime.now();
    final encoder = ZipFileEncoder();
    encoder.create(target.path);
    try {
      final resources = <Map<String, dynamic>>[];
      final archivedByOriginal = <String, String>{};
      // 只统计正文里真正引用到的图片，resourceList 里只是附件元数据，
      // 找不到也不影响阅读，不拿它去打扰用户
      final missingPaths = <String>{};
      final missingVideoPaths = <String>{};
      final skippedVideoPaths = <String>{};
      var videoCount = 0;
      var videoBytesTotal = 0;

      Future<void> archiveMedia({
        required int noteIndex,
        required Note note,
        required String originalPath,
        required bool isVideo,
        required bool referencedInBody,
        String? liveOf,
      }) async {
        // 同一份媒体被多条笔记引用时只打一份
        if (archivedByOriginal.containsKey(originalPath)) {
          return;
        }
        final file = await _resolveMediaFile(originalPath);
        if (file == null) {
          if (referencedInBody) {
            (isVideo ? missingVideoPaths : missingPaths).add(originalPath);
          }
          return;
        }
        final size = file.lengthSync();
        if (size == 0) {
          if (referencedInBody) {
            (isVideo ? missingVideoPaths : missingPaths).add(originalPath);
          }
          return;
        }
        if (isVideo) {
          if (size > _maxSingleVideoBytes ||
              videoBytesTotal + size > _maxVideosTotalBytes) {
            // 单包体积上限：视频进包后不压缩，而最终交付（系统选择器 / 加密）
            // 还是要一份整包字节，不设限等于拿低端机的堆在赌。跳过并计数，
            // 交给界面提示用户改用 WebDAV 备份。
            skippedVideoPaths.add(originalPath);
            return;
          }
          videoBytesTotal += size;
        }
        final ext = extensionOf(file.path);
        final prefix = isVideo ? 'video' : 'note';
        final archivePath =
            '$resourceDirName/${prefix}_${noteIndex + 1}_${resources.length + 1}.$ext';

        // 视频只按块过一遍，不进堆；图片要读出来，动图的片段还得从字节里切。
        Uint8List? bytes;
        if (isVideo) {
          _addFileEntry(encoder, file, archivePath);
        } else {
          bytes = await file.readAsBytes();
          encoder.addArchiveFile(ArchiveFile(archivePath, bytes.length, bytes));
        }
        resources.add({
          'noteId': note.id,
          'originalPath': originalPath,
          'archivePath': archivePath,
          if (isVideo) 'isVideo': true,
          if (isVideo) 'sizeBytes': size,
          // Live 图的动态片段：还原时要贴着同名静图落盘（`<图>.live.mp4`），
          // 否则动图会退化成静态图。
          if (liveOf != null) 'liveOf': liveOf,
        });
        archivedByOriginal[originalPath] = archivePath;
        if (isVideo) {
          videoCount++;
        }

        // 动图没播放过时旁边还没有 `<图>.live.mp4`（播放才会抽出片段），
        // 但片段就嵌在刚读到的字节里。直接切出来当 sidecar 落包，
        // 否则备份出来的动图会退化成静态图。仅对 JPEG/HEIC/HEIF 扫描，PNG/WebP/GIF 跳过。
        final mayBeMotionPhoto =
            ext == 'jpg' || ext == 'jpeg' || ext == 'heic' || ext == 'heif';
        if (!isVideo &&
            mayBeMotionPhoto &&
            !LivePhotoUtils.hasLiveVideo(originalPath)) {
          final liveBytes =
              LivePhotoUtils.extractMotionPhoto(bytes!)?.videoBytes;
          if (liveBytes != null &&
              liveBytes.isNotEmpty &&
              liveBytes.length <= _maxSingleVideoBytes &&
              videoBytesTotal + liveBytes.length <= _maxVideosTotalBytes) {
            videoBytesTotal += liveBytes.length;
            final liveArchivePath = '$resourceDirName/'
                'video_${noteIndex + 1}_${resources.length + 1}.mp4';
            encoder.addArchiveFile(
              ArchiveFile(liveArchivePath, liveBytes.length, liveBytes)
                ..compress = false,
            );
            final livePath = LivePhotoUtils.videoPathFor(originalPath);
            resources.add({
              'noteId': note.id,
              'originalPath': livePath,
              'archivePath': liveArchivePath,
              'isVideo': true,
              'sizeBytes': liveBytes.length,
              'liveOf': originalPath,
            });
            archivedByOriginal[livePath] = liveArchivePath;
            videoCount++;
          }
        }
      }

      if (includeImages || includeVideos) {
        for (var i = 0; i < notes.length; i++) {
          final note = notes[i];
          final refs = contentMediaRefs(note);
          final bodyImages = <String>[];
          final bodyImageSet = <String>{};
          final bodyVideos = <String>[];
          final bodyVideoSet = <String>{};
          for (final ref in refs) {
            if (ref.isVideo) {
              bodyVideos.add(ref.path);
              bodyVideoSet.add(ref.path);
            } else {
              bodyImages.add(ref.path);
              bodyImageSet.add(ref.path);
            }
          }

          if (includeImages) {
            final candidates = <String>[
              ...bodyImages,
              ..._extraResourceImagePaths(note, bodyImageSet),
            ];
            for (final originalPath in candidates) {
              await archiveMedia(
                noteIndex: i,
                note: note,
                originalPath: originalPath,
                isVideo: false,
                referencedInBody: bodyImageSet.contains(originalPath),
              );
              // Live 图的动态片段不写在正文里（正文只有一张静图），但少了它
              // 动图就退化成静态图。所以只要打了这张图，就顺手把旁边的
              // `<图>.live.mp4` 一起收进包，并记下它属于哪张图。
              if (LivePhotoUtils.hasLiveVideo(originalPath)) {
                await archiveMedia(
                  noteIndex: i,
                  note: note,
                  originalPath: LivePhotoUtils.videoPathFor(originalPath),
                  isVideo: true,
                  referencedInBody: false,
                  liveOf: originalPath,
                );
              }
            }
          }

          if (includeVideos) {
            final candidates = <String>[
              ...bodyVideos,
              ..._extraResourceVideoPaths(note, bodyVideoSet),
            ];
            for (final originalPath in candidates) {
              await archiveMedia(
                noteIndex: i,
                note: note,
                originalPath: originalPath,
                isVideo: true,
                referencedInBody: bodyVideoSet.contains(originalPath),
              );
            }
          }
        }
      }

      // 录音随包（6.3：完整本地 ZIP 默认包含保留的录音）。
      // 独立的 recording_manifest.json，不混进 resource_manifest（音频不是图片/视频）。
      final recordingEntries = <Map<String, dynamic>>[];
      var recordingCount = 0;
      final missingRecordings = <String>{};
      if (includeRecordings && recordings.isNotEmpty) {
        final recordingsDir = await _recordingsDirectoryProvider();
        final notesWithRecordings = {for (final n in notes) n.id};
        for (final rec in recordings) {
          if (!notesWithRecordings.contains(rec.noteId)) {
            continue;
          }
          // relativePath 形如 `recordings/<id>.wav`；备份里落到 `recordings/<archiveName>`
          final fileName = rec.relativePath.split('/').last;
          final file = File(
            '${recordingsDir.path}${Platform.pathSeparator}$fileName',
          );
          File? resolved;
          if (await file.exists()) {
            resolved = file;
          } else {
            // 兜底：直接以 relativePath 相对 documents 解析
            final parent = recordingsDir.parent.path;
            final alt = File(
              '$parent${Platform.pathSeparator}${rec.relativePath}',
            );
            if (await alt.exists()) {
              resolved = alt;
            }
          }
          if (resolved == null || resolved.lengthSync() == 0) {
            missingRecordings.add(rec.recordingId);
            continue;
          }
          final archivePath = '$recordingDirName/$fileName';
          // 录音和视频一样按块 STORE 写：几十 MB 的 WAV 不适合读进内存 deflate。
          _addFileEntry(encoder, resolved, archivePath);
          recordingCount++;
          recordingEntries.add({
            'recordingId': rec.recordingId,
            'noteId': rec.noteId,
            'archivePath': archivePath,
            'relativePath': rec.relativePath,
            'mimeType': rec.mimeType,
            'durationMs': rec.durationMs,
            'byteLength': rec.byteLength,
            'sha256': rec.sha256,
            'createdAt': rec.createdAt?.toIso8601String(),
            'sortOrder': rec.sortOrder,
            'transcriptionStatus': rec.transcriptionStatus,
            'modelVersion': rec.modelVersion,
          });
        }
        if (recordingEntries.isNotEmpty) {
          _addTextFile(
            encoder,
            recordingManifestName,
            jsonEncode({'version': '1.0', 'recordings': recordingEntries}),
          );
        }
      }

      // 正文文件
      switch (format) {
        case BackupContentFormat.json:
          final payload = jsonEncode({
            'version': '1.0',
            'exportTime': exportedAt.toIso8601String(),
            'notes': notes.map((note) => note.toJson()).toList(),
          });
          _addTextFile(encoder, 'notes.json', payload);
          if (obsidianRegistry != null) {
            _addTextFile(
              encoder,
              obsidianRegistryName,
              _encodeObsidianRegistry(obsidianRegistry, exportedAt),
            );
          }

        case BackupContentFormat.markdown:
          final exporter = markdownExporter ?? _defaultMarkdownExport;
          for (var i = 0; i < notes.length; i++) {
            _addTextFile(encoder, 'note_${i + 1}.md', exporter(notes[i]));
          }

        case BackupContentFormat.txt:
          _addTextFile(encoder, 'notes.txt', _buildTxt(notes));

        case BackupContentFormat.html:
          _addTextFile(
            encoder,
            'notes.html',
            _buildHtml(notes, archivedByOriginal, exportedAt),
          );
      }

      if (resources.isNotEmpty) {
        _addTextFile(
          encoder,
          resourceManifestName,
          jsonEncode({'version': '1.0', 'resources': resources}),
        );
      }

      _addTextFile(
        encoder,
        manifestName,
        jsonEncode({
          'version': archiveVersion,
          'format': format.label,
          'exportedAt': exportedAt.toIso8601String(),
          'noteCount': notes.length,
          'includeImages': includeImages,
          'includeVideos': includeVideos,
          'imageCount': resources.length - videoCount,
          'videoCount': videoCount,
          'missingImageCount': missingPaths.length,
          'missingVideoCount': missingVideoPaths.length,
          'skippedVideoCount': skippedVideoPaths.length,
          'includeRecordings': includeRecordings,
          'recordingCount': recordingCount,
          'missingRecordingCount': missingRecordings.length,
          'generator': 'InkPaper',
        }),
      );

      await encoder.close();

      return BackupArchiveFileResult(
        file: target,
        format: format,
        noteCount: notes.length,
        imageCount: resources.length - videoCount,
        missingImageCount: missingPaths.length,
        videoCount: videoCount,
        missingVideoCount: missingVideoPaths.length,
        skippedVideoCount: skippedVideoPaths.length,
        recordingCount: recordingCount,
        missingRecordingCount: missingRecordings.length,
      );
    } on Object {
      // 半成品不留：先收尾把文件句柄放掉（Windows 上不关删不掉），再删掉
      // 写了一半的 zip，最后把原始异常抛出去。
      try {
        await encoder.close();
      } on Object {
        // 流已经写坏时收尾本身也会抛，这里不再追究。
      }
      await _deleteQuietly(target);
      rethrow;
    }
  }

  /// 把一个媒体文件按块写进 zip（STORE，不压缩）。
  ///
  /// 不用 `ZipFileEncoder.addFile` 的压缩分支：那条路会先把整个条目读成一个
  /// `Uint8List` 再 deflate，150MB 的视频等于把刚省下的内存又拿回来。STORE
  /// 分支直接从 [InputFileStream] 按 1MB 块写到输出流，峰值与文件大小无关。
  void _addFileEntry(ZipFileEncoder encoder, File file, String name) {
    final entry = ArchiveFile.stream(
      name,
      file.lengthSync(),
      InputFileStream(file.path),
    )
      ..compress = false
      ..lastModTime = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
    // addArchiveFile 写完条目会自己关掉输入流，这里不要再 close 一次。
    encoder.addArchiveFile(entry);
  }

  /// 清理打包留下的临时文件/目录。
  ///
  /// 删不掉只是留垃圾，不该把「备份其实成功了」判成失败，所以吞掉异常。
  static Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (await entity.exists()) {
        await entity.delete(recursive: true);
      }
    } on Object {
      // 见上
    }
  }

  void _addTextFile(ZipFileEncoder encoder, String name, String content) {
    final bytes = utf8.encode(content);
    encoder.addArchiveFile(ArchiveFile(name, bytes.length, bytes));
  }

  String _defaultMarkdownExport(Note note) {
    final metadata = <String, dynamic>{
      'InkPaperNote': true,
      'id': note.id,
      'createdAt': note.createdAt.toIso8601String(),
      'updatedAt': note.updatedAt.toIso8601String(),
      'displayTime': note.displayTime.toIso8601String(),
      'tags': note.tags,
      'creator': note.creator,
    };
    final buffer = StringBuffer('---\n');
    metadata.forEach((key, value) {
      buffer.writeln('$key: ${jsonEncode(value)}');
    });
    buffer.writeln('---');
    buffer.write(note.content);
    return buffer.toString();
  }

  String _buildTxt(List<Note> notes) {
    final formatter = DateFormat('yyyy-MM-dd HH:mm:ss');
    final buffer = StringBuffer();
    for (final note in notes) {
      buffer.writeln('--- 笔记 ${note.id} ---');
      buffer.writeln('创建时间: ${formatter.format(note.createdAt)}');
      buffer.writeln('更新时间: ${formatter.format(note.updatedAt)}');
      buffer.writeln('标签: ${note.tags.join(', ')}');
      buffer.writeln('内容:');
      buffer.writeln(note.content);
      buffer.writeln('\n--------------------\n');
    }
    return buffer.toString();
  }

  String _buildHtml(
    List<Note> notes,
    Map<String, String> archivedByOriginal,
    DateTime exportedAt,
  ) {
    final formatter = DateFormat('yyyy-MM-dd HH:mm:ss');
    final buffer = StringBuffer()
      ..writeln('<!DOCTYPE html>')
      ..writeln('<html lang="zh"><head>')
      ..writeln('<meta charset="UTF-8">')
      ..writeln('<title>InkPaper 备份</title>')
      ..writeln('<style>')
      ..writeln(
        'body { font-family: -apple-system, "PingFang SC", Arial, sans-serif;'
        ' max-width: 800px; margin: 0 auto; padding: 24px; line-height: 1.7; }',
      )
      ..writeln(
        '.note { border: 1px solid #e0e0e0; padding: 16px;'
        ' margin-bottom: 20px; border-radius: 8px; }',
      )
      ..writeln(
        '.note-meta { color: #666; font-size: 0.9em; margin-bottom: 10px; }',
      )
      ..writeln(
        '.note-content { white-space: pre-wrap; word-break: break-word; }',
      )
      ..writeln('.note-content img { max-width: 100%; border-radius: 6px; }')
      ..writeln(
        '.note-content video { max-width: 100%; border-radius: 6px; }',
      )
      ..writeln('.tags { color: #007bff; }')
      ..writeln(
        '.missing-image { color: #b26a00; background: #fff4e5;'
        ' padding: 2px 6px; border-radius: 4px; font-size: 0.9em; }',
      )
      ..writeln('</style>')
      ..writeln('</head><body>')
      ..writeln('<h1>InkPaper 备份</h1>')
      ..writeln('<p>导出时间: ${formatter.format(exportedAt)}</p>')
      ..writeln('<p>笔记总数: ${notes.length}</p>');

    for (final note in notes) {
      buffer.writeln('<div class="note">');
      buffer.writeln('<div class="note-meta">');
      buffer.writeln('创建时间: ${formatter.format(note.createdAt)}<br>');
      buffer.writeln('更新时间: ${formatter.format(note.updatedAt)}<br>');
      if (note.tags.isNotEmpty) {
        buffer.writeln(
          '标签: <span class="tags">'
          '${note.tags.map((tag) => _escapeHtml('#$tag')).join(' ')}</span>',
        );
      }
      buffer.writeln('</div>');
      buffer.writeln('<div class="note-content">');
      buffer.writeln(_renderHtmlContent(note.content, archivedByOriginal));
      buffer.writeln('</div>');
      buffer.writeln('</div>');
    }

    buffer.writeln('</body></html>');
    return buffer.toString();
  }

  /// 把 Markdown 正文转成可读 HTML：先整体转义，再把图片语法换成 `<img>`。
  ///
  /// HTML 备份是「只读导出」，图片用包内相对路径（`resources/xxx.jpg`），
  /// 解压后双击 html 就能直接看到图。找不到本地文件的图片降级成占位文字，
  /// 不会留下一个打不开的空图。
  String _renderHtmlContent(String markdown, Map<String, String> archived) {
    return _escapeHtml(markdown).replaceAllMapped(_markdownMediaRegex, (match) {
      final alt = match.group(1) ?? '';
      final originalPath = match.group(2) ?? '';
      final archivePath = archived[originalPath];
      if (archivePath != null) {
        // 视频和图片共用一套 Markdown 语法，HTML 里得渲染成 <video>
        if (MediaPaths.isVideoPath(archivePath)) {
          return '<video controls preload="metadata" src="$archivePath">'
              '不支持内嵌播放，可直接打开 $archivePath</video>';
        }
        return '<img src="$archivePath" alt="$alt">';
      }
      final label = MediaPaths.isVideoPath(originalPath) ? '视频' : '图片';
      return '<span class="missing-image">[$label未随备份打包：$originalPath]</span>';
    });
  }

  String _escapeHtml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  // ---------------------------------------------------------------------------
  // 导入
  // ---------------------------------------------------------------------------

  /// 解开备份 ZIP：还原图片到本地、重写正文里的图片路径，按内容格式返回文件。
  Future<DecodedBackupArchive> decodeArchive(Uint8List bytes) =>
      _decodeArchive(InputStream(bytes));

  /// 从磁盘读取 ZIP，避免先把整个压缩包复制进内存。
  Future<DecodedBackupArchive> decodeArchiveFile(File file) async {
    final input = InputFileStream(file.path);
    try {
      return await _decodeArchive(input);
    } finally {
      await input.close();
    }
  }

  String _encodeObsidianRegistry(
    BackupObsidianRegistry registry,
    DateTime exportedAt,
  ) {
    final sourceIds = {for (final source in registry.sources) source.sourceId};
    return jsonEncode({
      'version': obsidianRegistryVersion,
      'exportTime': exportedAt.toIso8601String(),
      'sources': [
        for (final source in registry.sources)
          {
            'sourceId': source.sourceId,
            'displayName': source.displayName,
          },
      ],
      'bindings': [
        for (final binding in registry.bindings)
          if (sourceIds.contains(binding.sourceId) &&
              binding.localNoteId.isNotEmpty)
            {
              'sourceId': binding.sourceId,
              'relativePath': binding.relativePath.value,
              'localNoteId': binding.localNoteId,
              'fileFingerprint': binding.fileFingerprint,
              'contentFingerprint': binding.contentFingerprint,
              'importedAt': binding.importedAt.toIso8601String(),
            },
      ],
    });
  }

  BackupObsidianRegistry? _decodeObsidianRegistry(ArchiveFile? file) {
    if (file == null || file.content is! List<int>) {
      return null;
    }
    try {
      final decoded = jsonDecode(
        utf8.decode(file.content as List<int>, allowMalformed: true),
      );
      if (decoded is! Map ||
          decoded['version']?.toString() != obsidianRegistryVersion ||
          decoded['sources'] is! List ||
          decoded['bindings'] is! List) {
        return null;
      }

      final sources = <String, ObsidianImportSource>{};
      for (final item in decoded['sources'] as List) {
        if (item is! Map) {
          continue;
        }
        try {
          final source = ObsidianImportSource(
            sourceId: item['sourceId']?.toString() ?? '',
            displayName: item['displayName']?.toString() ?? '',
          );
          sources.putIfAbsent(source.sourceId, () => source);
        } on Object {
          continue;
        }
      }

      final bindings = <ObsidianImportBinding>[];
      for (final item in decoded['bindings'] as List) {
        if (item is! Map) {
          continue;
        }
        final sourceId = item['sourceId']?.toString() ?? '';
        final relativePath = ObsidianRelativePath.tryParseScanned(
          item['relativePath']?.toString() ?? '',
        );
        final importedAt = DateTime.tryParse(
          item['importedAt']?.toString() ?? '',
        );
        if (!sources.containsKey(sourceId) ||
            relativePath == null ||
            importedAt == null) {
          continue;
        }
        final localNoteId = item['localNoteId']?.toString() ?? '';
        if (localNoteId.isEmpty) {
          continue;
        }
        bindings.add(
          ObsidianImportBinding(
            sourceId: sourceId,
            relativePath: relativePath,
            localNoteId: localNoteId,
            fileFingerprint: item['fileFingerprint']?.toString() ?? '',
            contentFingerprint: item['contentFingerprint']?.toString() ?? '',
            importedAt: importedAt,
          ),
        );
      }
      return BackupObsidianRegistry(
        sources: sources.values,
        bindings: bindings,
      );
    } on Object {
      // 元数据损坏时仍允许恢复 notes/resources，只是不恢复来源身份。
      return null;
    }
  }

  Future<DecodedBackupArchive> _decodeArchive(InputStreamBase input) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBuffer(input);
    } on Object catch (e) {
      throw Exception('无法解析备份压缩包：$e');
    }

    final files = <String, ArchiveFile>{
      for (final file in archive.files)
        if (file.isFile) file.name: file,
    };

    final format = _detectFormat(files);
    if (format == null) {
      throw Exception('压缩包里没有找到可导入的笔记内容');
    }

    // 本批新建的资源文件清单：资源落盘和正文读取两步都可能抛错，清单必须
    // 在 catch 里仍然可见，否则失败路径会把已经写进图片目录的文件留成孤儿
    // （用户看不见，也不会有任何笔记引用它们）。
    final createdPaths = <String>[];
    try {
      final restoredResources = await _restoreResources(files, createdPaths);
      final restoredPaths = restoredResources.paths;

      // 录音：旧备份没有 recording_manifest.json → 空列表，按无录音读取。
      final restoredRecordings = await _restoreRecordings(files, createdPaths);

      // 仅供测试注入「资源已落盘、正文读取失败」这条路径：真实的 ZIP 里
      // 条目内容一定是 List<int>，剩下的读取步骤在生产上不会自然抛错。
      final beforeDecodeEntries = _beforeDecodeEntries;
      if (beforeDecodeEntries != null) {
        await beforeDecodeEntries();
      }

      final entries = <BackupArchiveEntry>[];
      for (final name in files.keys) {
        if (_reservedNames.contains(name)) {
          continue;
        }
        if (!_matchesFormat(name.toLowerCase(), format)) {
          continue;
        }
        final raw = utf8.decode(
          files[name]!.content as List<int>,
          allowMalformed: true,
        );
        entries.add(
          BackupArchiveEntry(
            name: name,
            content: _rewriteImagePaths(
              raw,
              restoredPaths,
              jsonEncoded: format == BackupContentFormat.json,
            ),
          ),
        );
      }

      if (entries.isEmpty) {
        // 资源已经落盘但没有任何笔记会引用它们：抛错交给下面的 catch 回滚，
        // 否则这条失败路径会在图片目录里留下一批孤儿文件。
        throw Exception('压缩包里没有找到 ${format.label} 格式的笔记内容');
      }

      final obsidianRegistry = format == BackupContentFormat.json
          ? _decodeObsidianRegistry(files[obsidianRegistryName])
          : null;
      return DecodedBackupArchive(
        format: format,
        entries: entries,
        restoredImageCount: restoredPaths.length - restoredResources.videoCount,
        restoredVideoCount: restoredResources.videoCount,
        restoredLocalPaths: createdPaths,
        obsidianRegistry: obsidianRegistry,
        restoredRecordings: restoredRecordings,
        restoredRecordingCount: restoredRecordings.length,
      );
    } on Object {
      // 解码流程里任何一步失败，都把本批新建的文件删干净再抛原异常；
      // 清单外的文件（导入前就有的素材、上一次中断留下的残留）一个都不碰。
      await _discardPaths(createdPaths);
      rethrow;
    }
  }

  BackupContentFormat? _detectFormat(Map<String, ArchiveFile> files) {
    final manifest = files[manifestName];
    if (manifest != null) {
      try {
        final decoded = jsonDecode(
          utf8.decode(manifest.content as List<int>, allowMalformed: true),
        );
        if (decoded is Map) {
          final declared = BackupContentFormat.fromLabel(
            decoded['format']?.toString(),
          );
          if (declared != null) {
            return declared;
          }
        }
      } on Object {
        // manifest 损坏时退回按扩展名推断
      }
    }

    final names = files.keys
        .where((name) => !_reservedNames.contains(name))
        .map((name) => name.toLowerCase())
        .toList();
    if (names.any((name) => name.endsWith('.json'))) {
      return BackupContentFormat.json;
    }
    if (names.any(
      (name) => name.endsWith('.md') || name.endsWith('.markdown'),
    )) {
      return BackupContentFormat.markdown;
    }
    if (names.any((name) => name.endsWith('.txt'))) {
      return BackupContentFormat.txt;
    }
    if (names.any((name) => name.endsWith('.html') || name.endsWith('.htm'))) {
      return BackupContentFormat.html;
    }
    return null;
  }

  bool _matchesFormat(String lowerName, BackupContentFormat format) {
    switch (format) {
      case BackupContentFormat.json:
        return lowerName.endsWith('.json');
      case BackupContentFormat.markdown:
        return lowerName.endsWith('.md') || lowerName.endsWith('.markdown');
      case BackupContentFormat.txt:
        return lowerName.endsWith('.txt');
      case BackupContentFormat.html:
        return lowerName.endsWith('.html') || lowerName.endsWith('.htm');
    }
  }

  /// 把 `recordings/*` 落回录音目录，返回还原的录音清单（noteId 仍是原 id）。
  ///
  /// 兼容：没有 recording_manifest.json 的旧包 → 空列表，按「无录音」读取。
  /// 校验：sha256 / byteLength 对不上就跳过这一段（不删包里别的录音）。
  /// 文件名冲突：原 recordingId 已被本机占用且内容不同 → 换新 recordingId
  /// （`<id>_restored_<n>`）；内容一致 → 复用文件。
  Future<List<RestoredRecording>> _restoreRecordings(
    Map<String, ArchiveFile> files,
    List<String> createdPaths,
  ) async {
    final manifest = files[recordingManifestName];
    if (manifest == null) {
      return const [];
    }
    final List<dynamic> rawList;
    try {
      final decoded = jsonDecode(
        utf8.decode(manifest.content as List<int>, allowMalformed: true),
      );
      if (decoded is! Map || decoded['recordings'] is! List) {
        return const [];
      }
      rawList = decoded['recordings'] as List<dynamic>;
    } on Object {
      return const [];
    }
    final dir = await _recordingsDirectoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final useCounts = <String, int>{};
    for (final item in rawList) {
      if (item is Map) {
        final archivePath = item['archivePath']?.toString() ?? '';
        if (archivePath.isNotEmpty) {
          useCounts[archivePath] = (useCounts[archivePath] ?? 0) + 1;
        }
      }
    }
    void releaseArchiveFile(String archivePath, ArchiveFile archivedFile) {
      final remaining = (useCounts[archivePath] ?? 1) - 1;
      useCounts[archivePath] = remaining;
      if (remaining <= 0) {
        archivedFile.clear();
        files.remove(archivePath);
      }
    }

    final restored = <RestoredRecording>[];
    for (final item in rawList) {
      if (item is! Map) {
        continue;
      }
      final recordingId = item['recordingId']?.toString() ?? '';
      final noteId = item['noteId']?.toString() ?? '';
      final archivePath = item['archivePath']?.toString() ?? '';
      if (recordingId.isEmpty || noteId.isEmpty || archivePath.isEmpty) {
        continue;
      }
      final archivedFile = files[archivePath];
      if (archivedFile == null) {
        continue;
      }
      final bytes = archivedFile.content as List<int>;
      final expectedSha = item['sha256']?.toString() ?? '';
      if (expectedSha.isNotEmpty) {
        // 校验摘要：对不上说明条目损坏，跳过这一段（不整包失败）。
        final digest = sha256.convert(bytes).toString();
        if (digest != expectedSha) {
          releaseArchiveFile(archivePath, archivedFile);
          continue;
        }
      }
      // 文件名：<recordingId>.wav。若本机已有同名而内容不同，改名避让。
      var name = '$recordingId.wav';
      var candidate = File('${dir.path}${Platform.pathSeparator}$name');
      if (await candidate.exists()) {
        final existing = await candidate.readAsBytes();
        final same =
            existing.length == bytes.length && _bytesEqual(existing, bytes);
        if (!same) {
          final suffix = DateTime.now().microsecondsSinceEpoch;
          name = '${recordingId}_restored_$suffix.wav';
          candidate = File('${dir.path}${Platform.pathSeparator}$name');
        }
      }
      final byteLength = bytes.length;
      try {
        if (!await candidate.exists()) {
          await candidate.writeAsBytes(bytes);
          createdPaths.add(candidate.path);
        }
      } on Object {
        continue;
      } finally {
        releaseArchiveFile(archivePath, archivedFile);
      }
      restored.add(
        RestoredRecording(
          recordingId: name == '$recordingId.wav'
              ? recordingId
              : name.replaceAll('.wav', ''),
          noteId: noteId,
          relativePath: '$recordingDirName/$name',
          mimeType: item['mimeType']?.toString() ?? 'audio/wav',
          durationMs: (item['durationMs'] as num?)?.toInt() ?? 0,
          byteLength: byteLength,
          sha256: expectedSha,
          sortOrder: (item['sortOrder'] as num?)?.toInt() ?? 0,
          transcriptionStatus:
              item['transcriptionStatus']?.toString() ?? 'done',
          createdAt: item['createdAt'] == null
              ? null
              : DateTime.tryParse(item['createdAt']!.toString()),
          modelVersion: item['modelVersion']?.toString(),
        ),
      );
    }
    return restored;
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  /// 把 `resources/*` 写进应用图片目录，返回「原始路径 → file:// 本地路径」。
  ///
  /// 本次真正新建的文件路径会追加进调用方传进来的 [createdPaths]：清单
  /// 由调用方持有，中途写失败时调用方才能把已经落盘的文件一起回滚。
  Future<({Map<String, String> paths, int videoCount})> _restoreResources(
    Map<String, ArchiveFile> files,
    List<String> createdPaths,
  ) async {
    final restored = <String, String>{};
    var videoCount = 0;
    final manifest = files[resourceManifestName];
    if (manifest == null) {
      return (paths: restored, videoCount: videoCount);
    }

    final Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(
        utf8.decode(manifest.content as List<int>, allowMalformed: true),
      );
      if (raw is! Map<String, dynamic> || raw['resources'] is! List) {
        return (paths: restored, videoCount: videoCount);
      }
      decoded = raw;
    } on Object {
      return (paths: restored, videoCount: videoCount);
    }

    final imagesDir = await _imagesDirectoryProvider();
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }

    // Live 图的动态片段要贴在还原后的静图旁边（`<图>.live.mp4`），
    // 所以分两趟：先落静图与普通视频，再回头补侧车片段。
    final rawItems = decoded['resources'] as List<dynamic>;
    final useCounts = <String, int>{};
    for (final item in rawItems) {
      if (item is Map) {
        final archivePath = item['archivePath']?.toString();
        if (archivePath != null && archivePath.isNotEmpty) {
          useCounts[archivePath] = (useCounts[archivePath] ?? 0) + 1;
        }
      }
    }
    void releaseArchiveFile(String archivePath, ArchiveFile archivedFile) {
      final remaining = (useCounts[archivePath] ?? 1) - 1;
      useCounts[archivePath] = remaining;
      if (remaining <= 0) {
        archivedFile.clear();
        files.remove(archivePath);
      }
    }

    final liveSidecars = <({
      String originalPath,
      String archivePath,
      ArchiveFile file,
      String liveOf,
    })>[];

    for (final item in rawItems) {
      if (item is! Map) {
        continue;
      }
      final originalPath = item['originalPath']?.toString();
      final archivePath = item['archivePath']?.toString();
      if (originalPath == null ||
          originalPath.isEmpty ||
          archivePath == null ||
          archivePath.isEmpty) {
        continue;
      }
      final archivedFile = files[archivePath];
      if (archivedFile == null) {
        continue;
      }

      final liveOf = item['liveOf']?.toString();
      if (liveOf != null && liveOf.isNotEmpty) {
        liveSidecars.add(
          (
            originalPath: originalPath,
            archivePath: archivePath,
            file: archivedFile,
            liveOf: liveOf,
          ),
        );
        continue;
      }

      final ext = extensionOf(archivePath);
      final isVideo =
          item['isVideo'] == true || MediaPaths.isVideoPath(archivePath);
      final localFile = await _allocateRestoredFile(
        imagesDir,
        isVideo ? 'video' : 'image',
        ext,
      );
      try {
        await _writeResourceFile(
          localFile,
          archivedFile.content as List<int>,
        );
      } on Object {
        // 写失败时磁盘上可能已经留下半成品（写进几个字节后中断）。这个
        // 文件名在分配时刚确认过不存在，此刻出现在该路径上的只能是本次
        // 写入创建的，登记进清单跟着回滚；确认不了归属的就不碰。
        await _trackPartialWrite(localFile, createdPaths);
        rethrow;
      } finally {
        releaseArchiveFile(archivePath, archivedFile);
      }
      createdPaths.add(localFile.path);
      // 还原出来的图/视频也要进缩略图缓存，否则恢复后第一次浏览信息流
      // 全是原图解码（视频还会白等首帧）
      unawaited(ThumbCache.instance.ensure(localFile.path));
      restored[originalPath] = 'file://${localFile.path}';
      if (isVideo) {
        videoCount++;
      }
    }

    for (final sidecar in liveSidecars) {
      final imagePath = restored[sidecar.liveOf];
      if (imagePath == null) {
        // 静图没还原出来，孤立的动图片段没有意义
        releaseArchiveFile(sidecar.archivePath, sidecar.file);
        continue;
      }
      final localImage = imagePath.replaceFirst('file://', '');
      final target = LivePhotoUtils.videoPathFor(localImage);
      final targetFile = File(target);
      try {
        await _writeResourceFile(
          targetFile,
          sidecar.file.content as List<int>,
        );
        LivePhotoUtils.markLiveVideo(localImage, exists: true);
        createdPaths.add(target);
        restored[sidecar.originalPath] = 'file://$target';
        videoCount++;
      } on Object {
        // 单个片段写失败不该让整包恢复失败：正文和静图照样能导入。但磁盘上
        // 留下的半成品不能只登记进回滚清单，因为导入成功时清单整批保留，坏
        // 片段会一直占着 `<静图>.live.mp4` 这个名字。目标是解的当前就删。
        await _discardPartialWrite(targetFile, createdPaths);
      } finally {
        releaseArchiveFile(sidecar.archivePath, sidecar.file);
      }
    }

    return (paths: restored, videoCount: videoCount);
  }

  /// 给还原出来的资源分配一个**当前不存在**的文件名。
  ///
  /// 以前用「毫秒时间戳 + 本次已还原数量」拼名字：同一个包连导两次，时间戳
  /// 可能落在同一毫秒、序号又都从 0 开始，第二次会直接覆盖第一次还原的图，
  /// 第一次的笔记就指向了别的内容。查重后还有个好处——回滚删掉的一定是本
  /// 次新建的文件，不会误伤用户原有数据。
  Future<File> _allocateRestoredFile(
    Directory dir,
    String kind,
    String ext,
  ) async {
    final stamp = _now().millisecondsSinceEpoch;
    for (var attempt = 0; attempt < 1000; attempt++) {
      final suffix = attempt == 0 ? '' : '_$attempt';
      final file = File(
        '${dir.path}${Platform.pathSeparator}'
        'backup_${kind}_$stamp$suffix.$ext',
      );
      if (await file.exists()) {
        continue;
      }
      // Live 图的动图片段名由静图路径推出来，是固定值：静图名空闲、但
      // `<静图>.live.mp4` 已被占用时，还原会先覆盖那个已有文件、失败回滚
      // 时再把它删掉，所以这种名字同样不能用。
      if (kind == 'image' &&
          await File(LivePhotoUtils.videoPathFor(file.path)).exists()) {
        continue;
      }
      return file;
    }
    throw Exception('无法为还原的资源分配文件名');
  }

  /// 落盘一份还原出来的资源。
  ///
  /// 测试可以替换写入动作，模拟「写进去几个字节就抛错」这类真机磁盘异常
  /// （进程被杀、存储配额耗尽），真实路径仍然走 [File.writeAsBytes]。
  Future<void> _writeResourceFile(File file, List<int> bytes) {
    final writer = _resourceWriter;
    if (writer != null) {
      return writer(file, bytes);
    }
    return file.writeAsBytes(bytes);
  }

  /// 把一次失败写入留下的半成品登记进回滚清单。
  ///
  /// 只在目标文件确实落盘时登记：文件名在写之前刚由 [_allocateRestoredFile]
  /// 确认过不存在，能出现在这个路径上的只能是这次写入产生的，所以删它不会
  /// 误伤导入前就有的文件。确认不了归属就宁可不登记。
  Future<void> _trackPartialWrite(File file, List<String> createdPaths) async {
    try {
      if (await file.exists()) {
        createdPaths.add(file.path);
      }
    } on Object catch (e) {
      debugPrint('登记半成品资源失败: ${file.path} $e');
    }
  }

  /// 立刻清掉一次失败写入留下的半成品，尽量不让它活到导入收尾。
  ///
  /// 和 [_trackPartialWrite] 的区别在于用途：整包要失败时登记进清单就够了，
  /// 但 Live 片段写失败属于「降级保留」，整包仍会成功、清单会被整批保留，
  /// 所以这里必须当场删。删除的前提同样是归属可确认——文件名在分配时刚确认
  /// 过不存在，此刻出现在该路径上的只能是这次写入产生的，不会误伤导入前已有
  /// 的同名文件；真删不掉才退回登记，让整批回滚还有一次机会。
  Future<void> _discardPartialWrite(
    File file,
    List<String> createdPaths,
  ) async {
    try {
      if (!await file.exists()) {
        return;
      }
      await file.delete();
    } on Object catch (e) {
      debugPrint('清理半成品资源失败: ${file.path} $e');
      await _trackPartialWrite(file, createdPaths);
    }
  }

  /// 删掉某个解包批次新建的资源文件，返回真正删掉的数量。
  ///
  /// 只删 [DecodedBackupArchive.restoredLocalPaths] 里列出的文件，图片目录里
  /// 的其它内容一律不碰；单个删除失败只记日志，不覆盖调用方的原始异常。
  Future<int> discardRestoredResources(DecodedBackupArchive decoded) =>
      _discardPaths(decoded.restoredLocalPaths);

  /// 导入收尾：真落了笔记就保留本次还原的资源，一条都没进来就整批清掉。
  ///
  /// 「导入 0 条」既可能是格式不认，也可能是全部因已存在而跳过——两种情况
  /// 下本次新写的媒体副本都没有任何笔记引用，留着只会变成孤儿文件。
  /// 返回清理掉的文件数量（保留资源时为 0）。
  Future<int> finalizeRestore(
    DecodedBackupArchive decoded, {
    required int importedCount,
  }) {
    if (importedCount > 0) {
      return Future<int>.value(0);
    }
    return _discardPaths(decoded.restoredLocalPaths);
  }

  Future<int> _discardPaths(List<String> paths) async {
    var removed = 0;
    for (final path in paths) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
          removed++;
        }
      } on Object catch (e) {
        debugPrint('清理还原资源失败: $path $e');
      }
    }
    return removed;
  }

  /// 把正文里的旧图片路径替换成本地还原后的路径。
  ///
  /// [jsonEncoded] 为 true 时路径在正文里是 JSON 转义过的（Windows 反斜杠会变成
  /// `\\\\`），必须连同转义一起替换，否则 JSON 备份在 Windows 上还原不出图片。
  String _rewriteImagePaths(
    String content,
    Map<String, String> restored, {
    bool jsonEncoded = false,
  }) {
    if (restored.isEmpty || content.isEmpty) {
      return content;
    }
    // 长路径优先，避免 /file/a 把 /file/a.png 的前缀吃掉
    final keys = restored.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    if (keys.length <= 2) {
      var result = content;
      for (final key in keys) {
        if (key.isEmpty) {
          continue;
        }
        final from = jsonEncoded ? _jsonEscapePath(key) : key;
        final to =
            jsonEncoded ? _jsonEscapePath(restored[key]!) : restored[key]!;
        result = result.replaceAll(from, to);
      }
      return result;
    }

    final replacements = <String, String>{};
    final orderedFroms = <String>[];
    for (final key in keys) {
      if (key.isEmpty) {
        continue;
      }
      final from = jsonEncoded ? _jsonEscapePath(key) : key;
      if (replacements.containsKey(from)) {
        continue;
      }
      replacements[from] =
          jsonEncoded ? _jsonEscapePath(restored[key]!) : restored[key]!;
      orderedFroms.add(from);
    }
    if (orderedFroms.isEmpty) {
      return content;
    }

    // 单趟替换：同时保持最长前缀优先，且不会对已替换的新路径二次误替换。
    if (orderedFroms.length <= 300) {
      final pattern = RegExp(orderedFroms.map(RegExp.escape).join('|'));
      return content.replaceAllMapped(
        pattern,
        (match) => replacements[match.group(0)!] ?? match.group(0)!,
      );
    }

    // 超大批次按首字符分桶单趟扫描，避免构造超大 RegExp 状态机。
    final buckets = <int, List<String>>{};
    for (final from in orderedFroms) {
      (buckets[from.codeUnitAt(0)] ??= <String>[]).add(from);
    }
    final buffer = StringBuffer();
    var lastCopy = 0;
    var index = 0;
    final length = content.length;
    while (index < length) {
      final candidates = buckets[content.codeUnitAt(index)];
      if (candidates != null) {
        String? matched;
        for (final from in candidates) {
          if (content.startsWith(from, index)) {
            matched = from;
            break;
          }
        }
        if (matched != null) {
          if (index > lastCopy) {
            buffer.write(content.substring(lastCopy, index));
          }
          buffer.write(replacements[matched]);
          index += matched.length;
          lastCopy = index;
          continue;
        }
      }
      index++;
    }
    if (lastCopy == 0) {
      return content;
    }
    if (lastCopy < length) {
      buffer.write(content.substring(lastCopy));
    }
    return buffer.toString();
  }

  String _jsonEscapePath(String value) => value.replaceAll(r'\', r'\\');

  // ---------------------------------------------------------------------------
  // 图片解析
  // ---------------------------------------------------------------------------

  /// 正文 Markdown 语法里出现的所有媒体引用（图片 + 视频）。
  ///
  /// 视频和图片用的是同一套 `![alt](path)` 语法，必须靠 alt 约定与扩展名
  /// 分流：否则「包含图片」会把视频也当图片塞进包里，统计和提示全错。
  List<({String path, bool isVideo})> contentMediaRefs(Note note) {
    if (!note.content.contains('![')) {
      return const [];
    }
    final refs = <({String path, bool isVideo})>[];
    final seen = <String>{};
    for (final match in _markdownMediaRegex.allMatches(note.content)) {
      final path = match.group(2)?.trim() ?? '';
      if (path.isEmpty || !seen.add(path)) {
        continue;
      }
      final isVideo = MediaPaths.isVideoMarkdown(
        path: path,
        alt: match.group(1) ?? '',
      );
      refs.add((path: path, isVideo: isVideo));
    }
    return refs;
  }

  List<String> _extraResourceImagePaths(Note note, Set<String> bodyImageSet) {
    if (note.resourceList.isEmpty) {
      return const [];
    }
    final extra = <String>[];
    final seen = <String>{...bodyImageSet};

    void add(String? path) {
      final value = path?.trim();
      if (value == null || value.isEmpty || !seen.add(value)) {
        return;
      }
      if (MediaPaths.isVideoPath(value)) {
        return;
      }
      extra.add(value);
    }

    for (final resource in note.resourceList) {
      add(resource['localPath']?.toString());
      add(resource['path']?.toString());
      add(resource['filename']?.toString());
    }
    return extra;
  }

  List<String> _extraResourceVideoPaths(Note note, Set<String> bodyVideoSet) {
    if (note.resourceList.isEmpty) {
      return const [];
    }
    final extra = <String>[];
    final seen = <String>{...bodyVideoSet};

    void add(String? path, {String alt = ''}) {
      final value = path?.trim();
      if (value == null || value.isEmpty || !seen.add(value)) {
        return;
      }
      if (!MediaPaths.isVideoMarkdown(path: value, alt: alt)) {
        return;
      }
      extra.add(value);
    }

    for (final resource in note.resourceList) {
      final alt = resource['alt']?.toString() ?? '';
      add(resource['localPath']?.toString(), alt: alt);
      add(resource['path']?.toString(), alt: alt);
      add(resource['filename']?.toString());
    }
    return extra;
  }

  /// 正文 Markdown 语法里直接引用到的图片路径。
  List<String> contentImagePaths(Note note) => contentMediaRefs(note)
      .where((ref) => !ref.isVideo)
      .map((ref) => ref.path)
      .toList();

  /// 正文 Markdown 语法里直接引用到的视频路径。
  List<String> contentVideoPaths(Note note) => contentMediaRefs(note)
      .where((ref) => ref.isVideo)
      .map((ref) => ref.path)
      .toList();

  /// 从正文的 Markdown 图片语法和 resourceList 里收集所有图片引用。
  List<String> extractImagePaths(Note note) {
    final paths = <String>[...contentImagePaths(note)];

    void add(String? path) {
      final value = path?.trim();
      if (value == null || value.isEmpty || paths.contains(value)) {
        return;
      }
      // 视频有自己的分支，混进图片统计会让「图片 N 张」多算
      if (MediaPaths.isVideoPath(value)) {
        return;
      }
      paths.add(value);
    }

    for (final resource in note.resourceList) {
      add(resource['localPath']?.toString());
      add(resource['path']?.toString());
      add(resource['filename']?.toString());
    }

    return paths;
  }

  /// 从正文的 Markdown 语法和 resourceList 里收集所有视频引用。
  ///
  /// 服务端资源路径（`/o/r/<uid>`）没有扩展名，只能靠 resourceList 的
  /// `alt` 是不是「视频」来判，否则这类视频永远进不了备份。
  List<String> extractVideoPaths(Note note) {
    final paths = <String>[...contentVideoPaths(note)];

    void add(String? path, {String alt = ''}) {
      final value = path?.trim();
      if (value == null || value.isEmpty || paths.contains(value)) {
        return;
      }
      if (!MediaPaths.isVideoMarkdown(path: value, alt: alt)) {
        return;
      }
      paths.add(value);
    }

    for (final resource in note.resourceList) {
      final alt = resource['alt']?.toString() ?? '';
      add(resource['localPath']?.toString(), alt: alt);
      add(resource['path']?.toString(), alt: alt);
      add(resource['filename']?.toString());
    }

    return paths;
  }

  /// 把各种写法的图片 / 视频引用落到真实文件上。
  ///
  /// 已下载的服务端附件按查看器的缓存命名规则找本地副本。
  /// 其他引用依次尝试文件 URI、绝对路径和媒体目录内的相对路径。
  Future<File?> _resolveMediaFile(String path) async {
    Future<File?> exists(String candidate) async {
      if (candidate.isEmpty) {
        return null;
      }
      final file = File(candidate);
      return await file.exists() ? file : null;
    }

    if (path.startsWith('file://')) {
      final viaUri = Uri.tryParse(path)?.toFilePath() ?? '';
      final resolved = await exists(viaUri);
      if (resolved != null) {
        return resolved;
      }
      // 应用里本地媒体统一写成 `file://` + 原生路径（Windows 上是
      // `file://C:\...`），这不是合法 URI：`toFilePath()` 会得到
      // `\\c\...`。退回直接去掉协议头再试一次，否则备份打包不上自己
      // 解包时光是「还原成 file://」的那批图。
      return exists(path.substring('file://'.length));
    }
    if (isRemoteAttachmentPath(path)) {
      final imagesDir = await _imagesDirectoryProvider();
      final cached = await exists(
        '${imagesDir.path}/${localFileNameForAttachment(path)}',
      );
      if (cached != null) {
        return cached;
      }
    }
    if (path.startsWith('content://') ||
        path.startsWith('http://') ||
        path.startsWith('https://')) {
      return null;
    }
    final isAbsolute =
        path.startsWith('/') || _windowsDrivePrefixRegex.hasMatch(path);
    final direct = await exists(path);
    if (direct != null) {
      return direct;
    }
    if (isAbsolute) {
      return null;
    }

    // 相对文件名：先在应用图片目录里找，再尝试上层的 app_flutter 目录
    final imagesDir = await _imagesDirectoryProvider();
    final fromImages = await exists(
      '${imagesDir.path}${Platform.pathSeparator}$path',
    );
    if (fromImages != null) {
      return fromImages;
    }
    final parent = imagesDir.parent.path;
    return exists('$parent${Platform.pathSeparator}$path');
  }

  /// 取扩展名，找不到时给 `bin`。
  String extensionOf(String path) {
    final filename = path.split(Platform.pathSeparator).last.split('/').last;
    final dot = filename.lastIndexOf('.');
    if (dot == -1 || dot == filename.length - 1) {
      return 'bin';
    }
    return filename.substring(dot + 1).toLowerCase();
  }
}
