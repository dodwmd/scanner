import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/shrink.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('shrink'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Directory session(int n) {
    final d = Directory('${tmp.path}/s/images')..createSync(recursive: true);
    File('${tmp.path}/s/session.json').writeAsStringSync('{}');
    for (var i = 0; i < n; i++) {
      File('${d.path}/IMG_000$i.jpg').writeAsBytesSync(List.filled(1000, i));
    }
    return d.parent;
  }

  test('writes smaller copies and leaves the originals alone', () async {
    final s = session(6);
    final seen = <int>[];
    final fallbacks = await shrinkSessionTo(
      s.path,
      '${tmp.path}/out',
      maxEdge: 800,
      shrink: (src, dst, edge) async {
        expect(edge, 800);
        File(dst).writeAsBytesSync(List.filled(10, 7));
        return true;
      },
      onProgress: (d, t) => seen.add(d),
    );
    expect(fallbacks, 0);
    expect(seen.last, 6);
    expect(File('${tmp.path}/out/session.json').existsSync(), isTrue);
    expect(Directory('${tmp.path}/out/images').listSync().length, 6);
    expect(File('${tmp.path}/out/images/IMG_0000.jpg').lengthSync(), 10);
    expect(File('${s.path}/images/IMG_0000.jpg').lengthSync(), 1000);
  });

  test('a photo that cannot be shrunk is copied unchanged, not dropped', () async {
    final s = session(5);
    final fallbacks = await shrinkSessionTo(
      s.path,
      '${tmp.path}/out',
      shrink: (src, dst, edge) async => !src.path.endsWith('0002.jpg'),
    );
    expect(fallbacks, 1);
    expect(File('${tmp.path}/out/images/IMG_0002.jpg').lengthSync(), 1000);
  });
}
