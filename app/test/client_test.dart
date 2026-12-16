import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/cloud/client.dart';

const jobId = '0123456789abcdef';

/// In-process stand-in for server/server.py that speaks the same protocol and can
/// be told to misbehave: drop the connection on a given PUT, before or after the
/// chunk was stored (the "response lost" case).
class FakeServer {
  late HttpServer http;
  final seen = <String>[];
  final received = BytesBuilder();
  int size = 0;
  bool complete = false;
  int puts = 0;
  int? dropOnPut; // 1-based PUT number to cut off
  bool dropAfterStoring = false;
  int polls = 0;
  bool hasSmall = false;
  int? statusCode; // make /status fail with this code

  Future<void> start() async {
    http = await HttpServer.bind('127.0.0.1', 0);
    http.listen(_handle);
  }

  void json(HttpRequest req, int code, Object o) {
    req.response
      ..statusCode = code
      ..write(jsonEncode(o));
    req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final auth = req.headers.value('authorization');
    seen.add('${req.method} ${req.uri} $auth');
    if (auth != 'Bearer tok') return json(req, 401, {'error': 'unauthorized'});
    final path = req.uri.path;

    if (req.method == 'POST' && path == '/uploads') {
      size = int.parse(req.uri.queryParameters['size']!);
      received.clear();
      complete = false;
      return json(req, 201, {'id': jobId, 'offset': 0});
    }
    if (path == '/uploads/$jobId') {
      if (req.method == 'GET') {
        if (complete || size == 0) return json(req, 404, {'error': 'no such upload'});
        return json(req, 200, {'offset': received.length, 'size': size});
      }
      if (req.method == 'PUT') {
        puts++;
        final start = int.parse(req.headers.value('upload-offset')!);
        final body = await req.fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d));
        final cut = puts == dropOnPut;
        if (cut && !dropAfterStoring) {
          (await req.response.detachSocket()).destroy();
          return;
        }
        if (start != received.length) return json(req, 409, {'error': 'offset mismatch', 'offset': received.length});
        received.add(body.takeBytes());
        complete = received.length == size;
        if (cut) {
          (await req.response.detachSocket()).destroy();
          return;
        }
        return json(req, 200, {'offset': received.length, if (complete) 'complete': true});
      }
    }
    if (req.method == 'DELETE') return json(req, 200, {'deleted': 'x'});
    if (req.method == 'POST' && path.endsWith('/retry')) {
      return req.uri.path.contains('cccccccccccccccc')
          ? json(req, 409, {'error': 'job is running, only failed jobs can be retried'})
          : json(req, 202, {'id': 'x'});
    }
    if (req.method == 'GET' && path == '/jobs') {
      return json(req, 200, [
        {'id': 'aaaaaaaaaaaaaaaa', 'status': 'done', 'quality': 'low', 'created': 1797372916.5, 'size': 4533844, 'stage': 'done', 'error': null},
        {'id': 'bbbbbbbbbbbbbbbb', 'status': 'failed', 'quality': 'medium', 'created': 1.0, 'error': 'exit 1: boom'},
      ]);
    }
    if (path == '/status') {
      return statusCode == null
          ? json(req, 200, {'api': 2, 'queued': 1, 'running': 1, 'jobs': 4, 'free_bytes': 3 << 30})
          : json(req, statusCode!, {'error': 'x'});
    }
    if (path == '/health') return json(req, 200, {'ok': true});
    if (path.endsWith('model_obj.zip')) {
      req.response.add(utf8.encode('PK-obj'));
      return req.response.close();
    }
    if (hasSmall && path.endsWith('model_small.glb')) {
      req.response.add(utf8.encode('small'));
      return req.response.close();
    }
    if (path.endsWith('model.glb')) {
      req.response.add(utf8.encode('glTF-bytes'));
      return req.response.close();
    }
    if (path == '/jobs/$jobId') {
      polls++;
      final status = !complete ? 'uploading' : (polls < 3 ? 'running' : 'done');
      return json(req, 200, {'id': jobId, 'status': status, 'stage': 'colmap mapper'});
    }
    json(req, 404, {'error': 'not found'});
  }

  Future<void> close() => http.close(force: true);
}

Future<CloudException?> pollError(ScannerClient c, String id) async {
  try {
    await c.status(id);
  } on CloudException catch (e) {
    return e;
  }
  return null;
}

void main() {
  late FakeServer fake;
  late Directory tmp;

  setUp(() async {
    HttpOverrides.global = null; // flutter_test blocks real sockets by default
    tmp = await Directory.systemTemp.createTemp('client_test');
    fake = FakeServer();
    await fake.start();
  });

  tearDown(() async {
    await fake.close();
    await tmp.delete(recursive: true);
  });

  CloudSettings cfg({String token = 'tok'}) => CloudSettings(
    url: 'http://127.0.0.1:${fake.http.port}/',
    token: token,
    quality: 'low',
  );

  // ~9.5 MB: three chunks at 4 MB.
  File makeZip([int n = 9500000]) =>
      File('${tmp.path}/s.zip')..writeAsBytesSync(List.generate(n, (i) => i * 31 % 251));

  test('chunked upload, poll, download', () async {
    final zip = makeZip();
    final c = ScannerClient(cfg());
    var last = 0.0;
    String? created;
    final id = await c.uploadResumable(
      zip,
      onCreated: (i) async => created = i,
      onProgress: (p) => last = p,
    );
    expect(id, jobId);
    expect(created, jobId);
    expect(last, 1.0);
    expect(fake.puts, 3);
    expect(fake.received.toBytes(), zip.readAsBytesSync());
    expect(fake.seen.first, startsWith('POST /uploads?quality=low&size=9500000'));

    expect((await c.status(id)).status, 'running');
    expect((await c.status(id)).label, 'Step 3 of 9: Working out where each photo was taken');
    expect((await c.status(id)).status, 'done');

    final f = await c.downloadModel(id, File('${tmp.path}/m.glb'));
    expect(f.readAsStringSync(), 'glTF-bytes');
    expect(File('${tmp.path}/m.glb.part').existsSync(), false);
  });

  test('viewing copy: small model when the server has one, full model otherwise', () async {
    final c = ScannerClient(cfg());
    final f = File('${tmp.path}/v.glb');
    expect(await c.downloadViewModel(jobId, f), false);
    expect(f.readAsStringSync(), 'glTF-bytes');
    fake.hasSmall = true;
    expect(await c.downloadViewModel(jobId, f), true);
    expect(f.readAsStringSync(), 'small');
  });

  group('connection check', () {
    test('describes a healthy server, including low disk', () async {
      final r = await ScannerClient(cfg()).check();
      expect(r.ok, isTrue);
      expect(r.message, contains('2 jobs in progress'));
      expect(r.message, contains('3.0 GB free'));
      expect(r.message, contains('Disk space is low'));
    });
    test('wrong token, older server, unreachable server', () async {
      expect((await ScannerClient(cfg(token: 'bad')).check()).message, contains('rejected the access token'));
      fake.statusCode = 404;
      final old = await ScannerClient(cfg()).check();
      expect(old.ok, isTrue);
      expect(old.message, contains('older server'));
      final settings = cfg();
      await fake.close();
      final gone = await ScannerClient(settings).check();
      expect(gone.ok, isFalse);
      expect(gone.message, contains("Can't reach"));
      fake = FakeServer();
      await fake.start();
    });
    test('a server newer than the app asks for an update', () {
      expect(describeStatus({'api': 99}).message, contains('Update Meshwalk'));
      expect(describeStatus({'api': 99}).ok, isFalse);
      expect(describeStatus({'api': 2, 'running': 0, 'queued': 0}).message, contains('idle'));
    });
  });

  group('poll errors are told apart', () {
    test('revoked token, deleted job, dead server', () async {
      final bad = ScannerClient(cfg(token: 'revoked'));
      final e1 = await pollError(bad, jobId);
      expect(e1!.unauthorized, isTrue);
      expect(classifyPollError(e1), PollIssue.tokenRejected);
      final e2 = await pollError(ScannerClient(cfg()), 'ffffffffffffffff');
      expect(e2!.missing, isTrue);
      expect(classifyPollError(e2), PollIssue.goneFromServer);
      expect(classifyPollError(CloudException('x', retryable: true)), PollIssue.offline);
      expect(classifyPollError(CloudException('Server error 400: bad')), PollIssue.other);
    });
  });

  test('OBJ package downloads to the given file', () async {
    final f = await ScannerClient(cfg()).downloadObj(jobId, File('${tmp.path}/o.zip'));
    expect(f.readAsStringSync(), 'PK-obj');
  });

  test('scan report and small size parse from a job', () {
    final j = JobStatus.fromJson({
      'id': 'a',
      'status': 'done',
      'small_size': 7000000,
      'obj_size': 43000000,
      'report': {'photos': 90, 'blurry': 1, 'used': 88, 'unmatched': 0, 'stray': 3, 'models': 2},
    });
    expect(j.smallSize, 7000000);
    expect(j.objSize, 43000000);
    expect(j.report!.headline, 'Used 88 of 90 photos');
    expect(JobStatus.fromJson({'id': 'a', 'status': 'done'}).report, isNull);
  });

  test('quality override for a coverage check; coverage numbers parse', () async {
    final c = ScannerClient(cfg());
    await c.uploadResumable(makeZip(), quality: 'check');
    expect(fake.seen.first, startsWith('POST /uploads?quality=check&'));
    final st = JobStatus.fromJson({
      'id': jobId,
      'status': 'done',
      'coverage': {'good_pct': 80.0, 'weak_pct': 12.0, 'gap_pct': 8.0},
    });
    expect(st.coverage!['gap_pct'], 8.0);
    expect(JobStatus.fromJson({'id': jobId, 'status': 'done'}).coverage, isNull);
  });

  test('connection cut before the chunk is stored: resent, no duplication', () async {
    final zip = makeZip();
    fake.dropOnPut = 2;
    await ScannerClient(cfg()).uploadResumable(zip, retryDelay: Duration.zero);
    expect(fake.received.toBytes(), zip.readAsBytesSync());
    expect(fake.puts, 4); // 3 chunks + 1 retry
  });

  test('response lost after the chunk was stored: resyncs instead of resending', () async {
    final zip = makeZip();
    fake.dropOnPut = 2;
    fake.dropAfterStoring = true;
    await ScannerClient(cfg()).uploadResumable(zip, retryDelay: Duration.zero);
    expect(fake.received.toBytes(), zip.readAsBytesSync());
    expect(fake.puts, 3); // server's offset showed chunk 2 had landed
  });

  test('response lost on the final chunk: detects the job already started', () async {
    final zip = makeZip();
    fake.dropOnPut = 3;
    fake.dropAfterStoring = true;
    final id = await ScannerClient(cfg()).uploadResumable(zip, retryDelay: Duration.zero);
    expect(id, jobId);
    expect(fake.complete, true);
    expect(fake.puts, 3);
  });

  test('resumeId continues from the server offset; changed file restarts', () async {
    final zip = makeZip();
    final bytes = zip.readAsBytesSync();
    final c = ScannerClient(cfg());
    // An earlier attempt got 4 MB across, then the app died.
    fake.size = bytes.length;
    fake.received.add(bytes.sublist(0, ScannerClient.chunkSize));
    final id = await c.uploadResumable(zip, resumeId: jobId);
    expect(id, jobId);
    expect(fake.received.toBytes(), bytes);
    expect(fake.puts, 2); // only the missing 5.5 MB

    // Same id, but the file on the phone is a different size now: fresh upload.
    fake.puts = 0;
    final other = makeZip(5000000);
    await c.uploadResumable(other, resumeId: jobId);
    expect(fake.seen.where((s) => s.startsWith('POST /uploads')).length, 1);
    expect(fake.received.toBytes(), other.readAsBytesSync());
  });

  test('gives up after maxRetries; rejections are not retried', () async {
    final zip = makeZip();
    fake.dropOnPut = 1;
    final c = ScannerClient(cfg());
    await expectLater(
      c.uploadResumable(zip, maxRetries: 0, retryDelay: Duration.zero),
      throwsA(isA<CloudException>().having((e) => e.retryable, 'retryable', true)),
    );
    final bad = ScannerClient(cfg(token: 'x'));
    await expectLater(
      bad.uploadResumable(zip, retryDelay: Duration.zero),
      throwsA(isA<CloudException>().having((e) => e.message, 'message', contains('401'))),
    );
    expect(fake.seen.where((s) => s.endsWith('Bearer x')).length, 1); // one attempt, no retries
  });

  test('list and delete jobs', () async {
    final c = ScannerClient(cfg());
    final jobs = await c.listJobs();
    expect(jobs.length, 2);
    expect(jobs[0].status, 'done');
    expect(jobs[0].size, 4533844);
    expect(jobs[0].created!.year, 2026);
    expect(jobs[1].label, 'Failed: Something went wrong on the server.');
    expect(JobStatus(id: 'x', status: 'uploading').label, contains('resume'));
    await c.deleteJob('aaaaaaaaaaaaaaaa');
    expect(fake.seen.last, startsWith('DELETE /jobs/aaaaaaaaaaaaaaaa'));
  });

  test('retry requests continue/restart; rejection is readable', () async {
    final c = ScannerClient(cfg());
    await c.retryJob('bbbbbbbbbbbbbbbb');
    expect(fake.seen.last, startsWith('POST /jobs/bbbbbbbbbbbbbbbb/retry '));
    await c.retryJob('bbbbbbbbbbbbbbbb', restart: true);
    expect(fake.seen.last, startsWith('POST /jobs/bbbbbbbbbbbbbbbb/retry?restart=1'));
    await expectLater(
      c.retryJob('cccccccccccccccc'),
      throwsA(isA<CloudException>().having((e) => e.message, 'message', contains('only failed jobs'))),
    );
  });

  test('unreachable server gives a readable error', () async {
    final dead = CloudSettings(url: 'http://127.0.0.1:1', token: 'tok');
    await expectLater(
      ScannerClient(dead).status(jobId),
      throwsA(isA<CloudException>().having((e) => e.message, 'message', contains('Cannot reach'))),
    );
  });

  test('settings and job id persist', () async {
    final f = File('${tmp.path}/settings.json');
    await cfg().save(f);
    expect((await CloudSettings.load(f)).token, 'tok');
    expect((await CloudSettings.load(File('${tmp.path}/missing.json'))).configured, false);

    final s = await CaptureSession.create(tmp);
    s.jobId = 'abc';
    await s.save();
    expect((await CaptureSession.load(s.dir))!.jobId, 'abc');
  });
}
