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
