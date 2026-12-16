import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/storage.dart';

void main() {
  test('parses Android and GNU df output', () {
    const android = 'Filesystem     1K-blocks     Used Available Use% Mounted on\n'
        '/dev/fuse        57000000 20000000  36500000  36% /storage/emulated\n';
    expect(parseDfFreeBytes(android), 36500000 * 1024);
    const wrapped = 'Filesystem 1K-blocks Used Available Use% Mounted on\n'
        '/dev/block/dm-48-a-very-long-name\n'
        '     100 50 40 50% /data\n';
    expect(parseDfFreeBytes(wrapped), 40 * 1024);
    expect(parseDfFreeBytes(''), isNull);
    expect(parseDfFreeBytes('Filesystem 1K-blocks Used Available Use% Mounted on\n'), isNull);
    expect(parseDfFreeBytes('junk\nmore junk\n'), isNull);
  });

  test('freeBytes works on this machine (df exists) or returns null, never throws', () async {
    final v = await freeBytes(Directory.systemTemp.path);
    expect(v == null || v > 0, isTrue);
  });

  test('space levels', () {
    const mb = 1024 * 1024;
    expect(spaceLevel(null), SpaceLevel.ok);
    expect(spaceLevel(2000 * mb), SpaceLevel.ok);
    expect(spaceLevel(400 * mb), SpaceLevel.low);
    expect(spaceLevel(100 * mb), SpaceLevel.critical);
  });

  test('export needs a bit more than the photos', () {
    expect(exportNeedBytes(100 * 1024 * 1024), greaterThan(130 * 1024 * 1024));
  });

  test('formatBytes', () {
    expect(formatBytes(512), '1 KB');
    expect(formatBytes(150 * 1024), '150 KB');
    expect(formatBytes(210 * 1024 * 1024), '210 MB');
    expect(formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');
  });

  test('sessionBytes sums the images', () async {
    final d = await Directory.systemTemp.createTemp('sz');
    addTearDown(() => d.delete(recursive: true));
    final s = await CaptureSession.create(d);
    File('${s.imagesDir.path}/IMG_0001.jpg').writeAsBytesSync(List.filled(1000, 1));
    File('${s.imagesDir.path}/IMG_0002.jpg').writeAsBytesSync(List.filled(500, 1));
    expect(await sessionBytes(s), 1500);
  });
}
