// Real Dart client against the real server/server.py. Opt-in:
//   SCANNER_TEST_URL=http://127.0.0.1:8189 SCANNER_TEST_TOKEN=tok flutter test test/integration_test.dart
// (start the server with SCANNER_PIPELINE pointing at a stub that writes <work>/model.glb)
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/cloud/client.dart';
import 'package:scanner_app/cloud/sync.dart';

void main() {
  final url = Platform.environment['SCANNER_TEST_URL'];
  final token = Platform.environment['SCANNER_TEST_TOKEN'] ?? '';
  final skip = url == null ? 'set SCANNER_TEST_URL to run' : null;

  late Directory tmp;
  setUp(() async {
    HttpOverrides.global = null;
    tmp = await Directory.systemTemp.createTemp('integ');
  });
  tearDown(() => tmp.delete(recursive: true));

  ScannerClient client() => ScannerClient(CloudSettings(url: url!, token: token, quality: 'low'));

  Directory makeScan(int n, {int bytes = 2500000}) {
    final d = Directory('${tmp.path}/scan')..createSync();
    Directory('${d.path}/images').createSync();
    for (var i = 0; i < n; i++) {
      File('${d.path}/images/IMG_${(i + 1).toString().padLeft(4, '0')}.jpg')
          .writeAsBytesSync(List.generate(bytes, (k) => (k * 31 + i * 7) % 251));
    }
    return d;
  }

  Future<JobStatus> waitDone(ScannerClient c, String id) async {
    for (var i = 0; i < 60; i++) {
      final s = await c.status(id);
      if (s.status == 'done' || s.status == 'failed') return s;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    fail('job never finished');
  }

  test('sync, build, download, delete', skip: skip, () async {
    final c = client();
    final files = await scanFiles(makeScan(3), '{}');
    final id = await c.syncScan(files);
    await c.build(id);
    final job = await waitDone(c, id);
    expect(job.status, 'done', reason: job.error);
    final m = await c.downloadModel(id, File('${tmp.path}/m.glb'));
    expect(m.readAsBytesSync().isNotEmpty, true);
    await c.deleteJob(id);
    expect((await c.listJobs()).any((j) => j.id == id), false);
  });

  test('a photo cut half-way resumes; adding a photo sends only that photo', skip: skip, () async {
    final c = client();
    final dir = makeScan(2);
    final files = await scanFiles(dir, '{}');
    // First attempt by hand: create the job, send the note, and half of the first photo, then "die".
    final h = HttpClient();
    Future<Map<String, dynamic>> call(String method, String path, List<int> body, [Map<String, String>? hdr]) async {
      final r = await h.openUrl(method, Uri.parse('$url$path'));
      if (token.isNotEmpty) r.headers.set('Authorization', 'Bearer $token');
      hdr?.forEach(r.headers.set);
      r.contentLength = body.length;
      r.add(body);
      final resp = await r.close();
      return jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
    }

    final plan = await call('POST', '/scans?quality=low', utf8.encode(manifestJson(files)));
    final id = plan['id'] as String;
    final photo = files.last;
    final bytes = await File('${dir.path}/${photo.name}').readAsBytes();
    final half = bytes.length ~/ 2;
    final r = await call('PUT', '/scans/$id/files?name=${photo.name}', bytes.sublist(0, half), {'Upload-Offset': '0'});
    expect(r['offset'], half);
    h.close();

    // Second attempt resumes into the same job.
    final got = await c.syncScan(files, resumeId: id);
    expect(got, id);
    await c.build(id);
    expect((await waitDone(c, id)).status, 'done');

    // Add a photo and rebuild in the same job: the existing photos are not sent again.
    File('${dir.path}/images/IMG_0003.jpg').writeAsBytesSync(List.generate(2500000, (k) => (k * 5) % 251));
    final more = await scanFiles(dir, '{"more": true}');
    var sent = 0;
    await c.syncScan(more, resumeId: id, onProgress: (p) => sent = p.photosDone);
    expect(sent, 3);
    await c.build(id);
    expect((await waitDone(c, id)).status, 'done');
    await c.deleteJob(id);
  });
}
