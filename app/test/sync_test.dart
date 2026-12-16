import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/cloud/sync.dart';

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('sync_test'));
  tearDown(() => tmp.delete(recursive: true));

  Future<Directory> scan(Map<String, List<int>> images) async {
    final d = Directory('${tmp.path}/scan')..createSync();
    Directory('${d.path}/images').createSync();
    images.forEach((n, b) => File('${d.path}/images/$n').writeAsBytesSync(b));
    return d;
  }

  group('manifest', () {
    test('lists every file with size and sha256, session note first, photos in capture order', () async {
      final d = await scan({'IMG_0002.jpg': [2, 2], 'IMG_0001.jpg': [1, 1, 1], 'notes.txt': [9]});
      final files = await scanFiles(d, '{"a":1}');
      expect(files.map((f) => f.name), ['session.json', 'images/IMG_0001.jpg', 'images/IMG_0002.jpg']);
      final m = jsonDecode(manifestJson(files)) as Map;
      final list = m['files'] as List;
      expect(list[1], {'name': 'images/IMG_0001.jpg', 'size': 3, 'sha256': sha256Of([1, 1, 1])});
      expect(list[0]['size'], 7);
      expect(list[0]['sha256'], sha256Of(utf8.encode('{"a":1}')));
    });

    test('sha256 matches the well-known test vector', () {
      expect(sha256Of(utf8.encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });

    test('a photo can be read from any offset (resume)', () async {
      final d = await scan({'IMG_0001.jpg': List.generate(1000, (i) => i % 251)});
      final f = (await scanFiles(d, '{}')).last;
      Future<List<int>> read(int off) async => (await f.open(off).toList()).expand((x) => x).toList();
      expect(await read(0), List.generate(1000, (i) => i % 251));
      expect(await read(990), List.generate(10, (i) => (990 + i) % 251));
      final note = SyncFile.bytes('session.json', [1, 2, 3, 4]);
      expect(await note.open(2).expand((x) => x).toList(), [3, 4]);
    });
  });

  group('what to send', () {
    final all = [
      SyncFile.bytes('session.json', [1]),
      SyncFile.bytes('images/IMG_0002.jpg', [2, 2]),
      SyncFile.bytes('images/IMG_0001.jpg', [1, 1]),
      SyncFile.bytes('images/IMG_0003.jpg', [3, 3, 3]),
    ];

    test('only the files the server reports missing, note first, then photos in order', () {
      final plan = SyncPlan.fromJson({
        'id': 'a' * 16,
        'missing': ['images/IMG_0003.jpg', 'session.json', 'images/IMG_0001.jpg'],
        'total': 4,
        'bytes_missing': 6,
      });
      expect(plan.toSend(all).map((f) => f.name), ['session.json', 'images/IMG_0001.jpg', 'images/IMG_0003.jpg']);
    });

    test('nothing missing means nothing to send', () {
      final plan = SyncPlan.fromJson({'id': 'a' * 16, 'missing': [], 'total': 4, 'bytes_missing': 0});
      expect(plan.toSend(all), isEmpty);
    });

    test('a name the server asks for that the phone does not have is ignored, not invented', () {
      final plan = SyncPlan.fromJson({'id': 'a' * 16, 'missing': ['images/IMG_9999.jpg'], 'total': 1, 'bytes_missing': 5});
      expect(plan.toSend(all), isEmpty);
    });

    test('progress counts what the server already has plus what was sent', () {
      final p0 = progressFor(all, {'session.json', 'images/IMG_0001.jpg', 'images/IMG_0003.jpg'});
      expect((p0.photosDone, p0.photosTotal), (1, 3)); // IMG_0002 was already there
      expect((p0.bytesDone, p0.bytesTotal), (2, 8));
      final p1 = progressFor(all, {'images/IMG_0003.jpg'}, sentPhotos: 0, sentBytes: 0);
      expect((p1.photosDone, p1.bytesDone), (2, 5));
      final p2 = progressFor(all, {'images/IMG_0003.jpg'}, sentPhotos: 1, sentBytes: 3);
      expect((p2.photosDone, p2.bytesDone, p2.fraction), (3, 8, 1.0));
      expect(progressFor(all, {}, sentPhotos: 9, sentBytes: 99).bytesDone, 8); // never above the total
      expect(const SyncProgress().fraction, 0);
    });
  });

  group('hash cache', () {
    test('is used while size and modified time match, and ignored when the file changed', () {
      final c = HashCache(File('${tmp.path}/h.json'));
      c.store('images/a.jpg', 10, 1000, 'aa');
      expect(c.lookup('images/a.jpg', 10, 1000), 'aa');
      expect(c.lookup('images/a.jpg', 11, 1000), isNull);
      expect(c.lookup('images/a.jpg', 10, 2000), isNull);
      expect(c.lookup('images/b.jpg', 10, 1000), isNull);
    });

    test('survives a restart; a damaged file just means hashing again', () async {
      final f = File('${tmp.path}/h.json');
      final c = HashCache(f)..store('images/a.jpg', 10, 1000, 'aa');
      await c.save();
      expect((await HashCache.load(f)).lookup('images/a.jpg', 10, 1000), 'aa');
      f.writeAsStringSync('{broken');
      expect((await HashCache.load(f)).lookup('images/a.jpg', 10, 1000), isNull);
      expect((await HashCache.load(File('${tmp.path}/none.json'))).lookup('x', 1, 1), isNull);
    });

    test('scanFiles hashes a photo once, then trusts the cache until it changes', () async {
      final d = await scan({'IMG_0001.jpg': [1, 2, 3]});
      final cache = HashCache(File('${tmp.path}/h.json'));
      final first = await scanFiles(d, '{}', cache: cache);
      final stat = File('${d.path}/images/IMG_0001.jpg').statSync();
      expect(cache.lookup('images/IMG_0001.jpg', 3, stat.modified.millisecondsSinceEpoch), first.last.sha256);
      // poison the cache: the next call must use it (no re-hash), proving the cache is what answers
      cache.store('images/IMG_0001.jpg', 3, stat.modified.millisecondsSinceEpoch, 'cached');
      expect((await scanFiles(d, '{}', cache: cache)).last.sha256, 'cached');
      // the photo changes: hashed again
      File('${d.path}/images/IMG_0001.jpg').writeAsBytesSync([9, 9, 9, 9]);
      expect((await scanFiles(d, '{}', cache: cache)).last.sha256, sha256Of([9, 9, 9, 9]));
    });
  });

  group('session note for the server', () {
    test('has the photos but not the phone bookkeeping, so it only changes when the photos do', () async {
      final root = await Directory.systemTemp.createTemp('sess');
      addTearDown(() => root.delete(recursive: true));
      final s = await CaptureSession.create(root, name: 'Kitchen');
      final before = s.uploadJson();
      s.jobId = 'abcdef0123456789';
      s.uploadedPhotos = 12;
      s.lastCheck = CoverageCheck(time: DateTime.utc(2026), photos: 12, gapPct: 3);
      expect(s.uploadJson(), before);
      final j = jsonDecode(before) as Map;
      expect(j.keys, containsAll(['name', 'created', 'photos']));
      expect(j.containsKey('job_id'), isFalse);
      expect(j.containsKey('uploaded_photos'), isFalse);
      expect(j.containsKey('coverage_check'), isFalse);
    });
  });
}
