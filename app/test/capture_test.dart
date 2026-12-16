import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:archive/archive_io.dart';
import 'package:scanner_app/capture/export.dart';
import 'package:scanner_app/capture/orientation.dart';
import 'package:scanner_app/capture/quality.dart';
import 'package:scanner_app/capture/session.dart';

void main() {
  group('cameraHeadingDegrees', () {
    // Phone upright: y = up, camera looks along -z. Gravity reads +up at rest.
    const up = [0.0, 9.8, 0.0];

    test('camera facing magnetic north -> 0', () {
      // north = -z, down = -y
      expect(cameraHeadingDegrees(up, [0, -20, -30])!, closeTo(0, 0.5));
    });
    test('camera facing east -> 90', () {
      // facing east: north is to the phone's left (-x)
      expect(cameraHeadingDegrees(up, [-30, -20, 0])!, closeTo(90, 0.5));
    });
    test('camera facing south -> 180', () {
      expect(cameraHeadingDegrees(up, [0, -20, 30])!, closeTo(180, 0.5));
    });
    test('camera facing west -> 270', () {
      expect(cameraHeadingDegrees(up, [30, -20, 0])!, closeTo(270, 0.5));
    });
    test('zero vectors -> null', () {
      expect(cameraHeadingDegrees([0, 0, 0], [1, 1, 1]), isNull);
      expect(cameraHeadingDegrees(up, [0, 0, 0]), isNull);
    });
  });

  group('HeadingCoverage', () {
    test('bins wrap and fill', () {
      final c = HeadingCoverage(bins: 4); // 90deg sectors: 0..90, 90..180, ...
      c.add(10);
      c.add(359.9);
      c.add(-10); // == 350
      expect(c.filled, 2);
      c.add(100);
      expect(c.fraction, 0.75);
      c.add(200);
      expect(c.fraction, 1.0);
      expect(c.binOf(360), 0);
    });
  });

  group('laplacianVariance', () {
    img.Image checker() {
      final im = img.Image(width: 320, height: 240);
      for (var y = 0; y < 240; y++) {
        for (var x = 0; x < 320; x++) {
          final v = ((x ~/ 4 + y ~/ 4) % 2) * 255;
          im.setPixelRgb(x, y, v, v, v);
        }
      }
      return im;
    }

    test('blurred image scores lower than sharp, flat scores ~0', () {
      final sharp = checker();
      final blurred = img.gaussianBlur(checker(), radius: 4);
      final flat = img.Image(width: 320, height: 240)..clear(img.ColorRgb8(120, 120, 120));
      final s = laplacianVariance(sharp), b = laplacianVariance(blurred), f = laplacianVariance(flat);
      expect(s, greaterThan(b * 3));
      expect(f, closeTo(0, 1e-6));
      expect(s, greaterThan(kBlurWarnThreshold));
    });
  });

  group('CaptureSession', () {
    test('save/load roundtrip, ordered filenames, listing', () async {
      final root = await Directory.systemTemp.createTemp('scanner_test');
      addTearDown(() => root.delete(recursive: true));
      final s = await CaptureSession.create(root, name: 'Yard');
      expect(s.nextFileName(), 'IMG_0001.jpg');
      s.photos.add(PhotoMeta(file: 'images/IMG_0001.jpg', time: DateTime.utc(2026, 1, 2, 3), lat: -33.9, lon: 151.2, heading: 42.5, blurScore: 123.4, width: 4000, height: 3000));
      s.photos.add(PhotoMeta(file: 'images/IMG_0002.jpg', time: DateTime.utc(2026, 1, 2, 3, 0, 5)));
      expect(s.nextFileName(), 'IMG_0003.jpg');
      await s.save();

      final back = await CaptureSession.load(s.dir);
      expect(back!.name, 'Yard');
      expect(back.photos.length, 2);
      expect(back.photos[0].heading, 42.5);
      expect(back.photos[0].width, 4000);
      expect(back.photos[1].lat, isNull);
      expect((await CaptureSession.listAll(root)).length, 1);
    });
  });

  group('zipSessionTo', () {
    test('contains session.json + ordered images, bytes intact, ignores other files', () async {
      final root = await Directory.systemTemp.createTemp('scanner_zip');
      addTearDown(() => root.delete(recursive: true));
      final s = await CaptureSession.create(root, name: 'Z');
      final a = List<int>.generate(1000, (i) => i % 251);
      final b = List<int>.generate(500, (i) => (i * 7) % 251);
      await File('${s.imagesDir.path}/IMG_0002.jpg').writeAsBytes(b);
      await File('${s.imagesDir.path}/IMG_0001.jpg').writeAsBytes(a);
      await File('${s.imagesDir.path}/notes.txt').writeAsString('skip me');
      await s.save();

      final zipPath = '${root.path}/out.zip';
      zipSessionTo(s.dir.path, zipPath);

      final arc = ZipDecoder().decodeBytes(await File(zipPath).readAsBytes());
      expect(arc.files.map((f) => f.name).toList(), ['session.json', 'images/IMG_0001.jpg', 'images/IMG_0002.jpg']);
      expect(arc.findFile('images/IMG_0001.jpg')!.content, a);
      expect(arc.findFile('images/IMG_0002.jpg')!.content, b);
    });
  });

  test('CoverageCheck keeps gap bearings through JSON; old files without them still load', () {
    final c = CoverageCheck(time: DateTime.utc(2026, 1, 1), photos: 40, gapPct: 9, gapBearings: [74, 337]);
    expect(CoverageCheck.fromJson(c.toJson()).gapBearings, [74, 337]);
    final old = c.toJson()..remove('gap_bearings');
    expect(CoverageCheck.fromJson(old).gapBearings, isEmpty);
  });
}
