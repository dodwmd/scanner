import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';

void main() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('sess'));
  tearDown(() => root.delete(recursive: true));

  Future<CaptureSession> scanWithPhotos(int n) async {
    final s = await CaptureSession.create(root, name: 'Kitchen');
    for (var i = 0; i < n; i++) {
      final name = s.nextFileName();
      await File('${s.imagesDir.path}/$name').writeAsBytes([0xFF, 0xD8, i]);
      s.photos.add(PhotoMeta(file: 'images/$name', time: DateTime.now(), heading: 10.0 * i));
    }
    await s.save();
    return s;
  }

  test('save leaves no temp file and round-trips', () async {
    final s = await scanWithPhotos(3);
    expect(File('${s.dir.path}/session.json.tmp').existsSync(), isFalse);
    final back = (await CaptureSession.load(s.dir))!;
    expect(back.name, 'Kitchen');
    expect(back.photos.length, 3);
    expect(back.photos[2].heading, 20);
  });

  test('truncated session.json: photos are recovered from the images folder', () async {
    final s = await scanWithPhotos(4);
    await File('${s.dir.path}/session.json').writeAsString('{"version": 1, "name": "Kit'); // cut off
    final back = (await CaptureSession.load(s.dir))!;
    expect(back.photos.map((p) => p.file), [for (var i = 1; i <= 4; i++) 'images/IMG_000$i.jpg']);
    expect(back.nextFileName(), 'IMG_0005.jpg'); // never overwrites an existing photo
    // and the repaired file now loads normally
    expect((await CaptureSession.load(s.dir))!.photos.length, 4);
  });

  test('missing session.json with photos is recovered; empty folder is not a scan', () async {
    final s = await scanWithPhotos(2);
    File('${s.dir.path}/session.json').deleteSync();
    expect((await CaptureSession.load(s.dir))!.photos.length, 2);
    final empty = Directory('${root.path}/junk')..createSync();
    expect(await CaptureSession.load(empty), isNull);
  });

  test('listAll survives one corrupt scan and still lists the others', () async {
    final a = await scanWithPhotos(1);
    final b = await scanWithPhotos(2);
    await File('${a.dir.path}/session.json').writeAsString('not json');
    final all = await CaptureSession.listAll(root);
    expect(all.length, 2);
    expect(all.map((s) => s.photos.length).toSet(), {1, 2});
    expect(b.dir.path, isNotEmpty);
  });

  test('last coverage check is saved and loaded', () async {
    final s = await scanWithPhotos(2);
    s.lastCheck = CoverageCheck(time: DateTime.utc(2026, 1, 2), photos: 2, gapPct: 8, weakPct: 11);
    await s.save();
    final back = (await CaptureSession.load(s.dir))!;
    expect(back.lastCheck!.photos, 2);
    expect(back.lastCheck!.gapPct, 8);
  });

  test('uploaded photo count survives a restart', () async {
    final s = await scanWithPhotos(4);
    s.uploadedPhotos = 3;
    await s.save();
    final back = (await CaptureSession.load(s.dir))!;
    expect(back.uploadedPhotos, 3);
    expect(back.newSinceUpload, 1);
  });
}
