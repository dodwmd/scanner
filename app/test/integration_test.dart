// Real Dart client against the real server/server.py. Opt-in:
//   SCANNER_TEST_URL=http://127.0.0.1:8189 SCANNER_TEST_TOKEN=tok flutter test test/integration_test.dart
// (start the server with SCANNER_PIPELINE pointing at a stub that writes <work>/model.glb)
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/cloud/client.dart';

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

  // A valid zip (the server checks for images) big enough for 3 chunks.
  File makeZip() {
    final f = File('${tmp.path}/s.zip');
    final enc = ZipFileEncoder()..create(f.path, level: ZipFileEncoder.store);
    enc.addArchiveFile(ArchiveFile('session.json', 2, utf8.encode('{}')));
    final img = List.generate(9500000, (i) => i * 31 % 251);
    enc.addArchiveFile(ArchiveFile('images/IMG_0001.jpg', img.length, img));
    enc.closeSync();
    return f;
  }

  Future<JobStatus> waitDone(ScannerClient c, String id) async {
    for (var i = 0; i < 60; i++) {
      final s = await c.status(id);
      if (s.status == 'done' || s.status == 'failed') return s;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    fail('job never finished');
  }

  test('upload end to end', skip: skip, () async {
    final c = ScannerClient(CloudSettings(url: url!, token: token, quality: 'low'));
    final id = await c.uploadResumable(makeZip());
    final job = await waitDone(c, id);
    expect(job.status, 'done', reason: job.error);
    final m = await c.downloadModel(id, File('${tmp.path}/m.glb'));
    expect(m.readAsBytesSync().isNotEmpty, true);
    await c.deleteJob(id);
    expect((await c.listJobs()).any((j) => j.id == id), false);
  });

  test('resume a partly-uploaded file', skip: skip, () async {
    final zip = makeZip();
    final size = zip.lengthSync();
    final c = ScannerClient(CloudSettings(url: url!, token: token, quality: 'low'));
    // First attempt: create the upload and send one chunk by hand, then "die".
    final h = HttpClient();
    Future<Map<String, dynamic>> call(String method, String path, [List<int>? body, Map<String, String>? hdr]) async {
      final r = await h.openUrl(method, Uri.parse('$url$path'));
      if (token.isNotEmpty) r.headers.set('Authorization', 'Bearer $token');
      hdr?.forEach(r.headers.set);
      if (body != null) {
        r.contentLength = body.length;
        r.add(body);
      }
      final resp = await r.close();
      return jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
    }

    final created = await call('POST', '/uploads?quality=low&size=$size');
    final id = created['id'] as String;
    final first = zip.readAsBytesSync().sublist(0, ScannerClient.chunkSize);
    expect((await call('PUT', '/uploads/$id', first, {'Upload-Offset': '0'}))['offset'], first.length);
    h.close();

    // Second attempt: resumes at 4 MB instead of starting over.
    final got = await c.uploadResumable(zip, resumeId: id);
    expect(got, id);
    final job = await waitDone(c, id);
    expect(job.status, 'done', reason: job.error);
    await c.deleteJob(id);
  });
}
