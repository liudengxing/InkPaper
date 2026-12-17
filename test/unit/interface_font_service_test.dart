import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/services/interface_font_service.dart';
import 'package:inkpaper/themes/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late InterfaceFontService service;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('inkpaper-fonts-');
    service = InterfaceFontService(supportDirectory: () async => support);
  });

  tearDown(() async {
    await support.delete(recursive: true);
  });

  test('imports a real font, deduplicates it, and loads it again from disk',
      () async {
    final source = File('fonts/sourceHanSans/SourceHanSansCN-Regular.otf');
    final font = await service.importFile(source, '我的黑体.otf');
    final duplicate = await service.importFile(source, 'another.otf');
    expect(duplicate.id, font.id);

    final afterRestart =
        InterfaceFontService(supportDirectory: () async => support);
    final savedFont = (await afterRestart.list()).single;
    expect(savedFont.name, '我的黑体');
    expect(savedFont.id, font.id);
    await afterRestart.prepare(savedFont.id);
    final savedConfig = AppConfig.fromJson(
      AppConfig(fontFamily: savedFont.id).toJson(),
    );
    expect(
      AppTheme.lightTheme(fontFamily: savedConfig.fontFamily)
          .textTheme
          .bodyLarge
          ?.fontFamily,
      savedFont.family,
    );

    final bodyConfig = AppConfig.fromJson(
      AppConfig(importedNoteBodyFont: savedFont).toJson(),
    );
    expect(bodyConfig.noteBodyFontFamily, savedFont.family);
    expect(bodyConfig.noteBodyFontSelection, savedFont.id);
    expect(bodyConfig.fontFamily, AppConfig.FONT_FAMILY_DEFAULT);
    expect(
      bodyConfig.copyWith(fontScale: 1.2).noteBodyFontFamily,
      savedFont.family,
    );
    expect(
      bodyConfig
          .copyWith(noteBodyFont: NoteBodyFont.followInterface)
          .noteBodyFontFamily,
      isNull,
    );
  });

  test('rejects a PDF, even when renamed with a font extension', () async {
    final source = await File('${support.path}/sample.pdf')
        .writeAsString('%PDF-1.7\nnot a font');
    await expectLater(
      service.importFile(source, 'sample.pdf'),
      throwsFormatException,
    );
    await expectLater(
      service.importFile(source, 'sample.ttf'),
      throwsFormatException,
    );
    expect(await service.list(), isEmpty);
  });

  test('imports TrueType under a long multilingual file name', () async {
    final font = await service.importFile(
      File('fonts/lxgwWenKai/LXGWWenKaiLite-Regular.ttf'),
      '${List.filled(40, '文楷').join()}.TTF',
    );
    expect(font.name, startsWith('文楷'));
    expect(font.id.length, lessThan(256));
    expect((await service.list()).single.id, font.id);
  });

  test('retired interface fonts fall back and leave the body choice intact',
      () {
    final config = AppConfig.fromJson({
      'fontFamily': 'ma-shan-zheng',
      'noteBodyFont': 'sourceHanSerif',
    });
    expect(config.fontFamily, AppConfig.FONT_FAMILY_DEFAULT);
    expect(config.noteBodyFont, NoteBodyFont.sourceHanSerif);
    final family = NoteBodyFont.sourceHanSans.family!;
    final theme = AppTheme.darkTheme(fontFamily: family);
    expect(theme.textTheme.bodyLarge?.fontFamily, family);
    expect(theme.appBarTheme.titleTextStyle?.fontFamily, family);
  });
}
