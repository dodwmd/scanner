import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/cloud/client.dart';
import 'package:scanner_app/cloud/sync.dart';

const jobId = '0123456789abcdef';

/// In-process stand-in for server/server.py that speaks the same sync protocol and can
/// be told to misbehave: cut the connection part-way through a photo, lose the response after the
/// photo was stored, corrupt a photo in transit, forget the job, or refuse because it is building.
class FakeServer {
  late HttpServer http;
  final seen = <String>[];
  Map<String, Map<String, dynamic>> manifest = {};
  final parts = <String, BytesBuilder>{}; // bytes received per file name
  final done = <String>{};
  bool created = false, built = false;
  int puts = 0, manifests = 0, creates = 0;
  int? dropOnPut; // 1-based PUT number to cut off half-way
  bool dropAfterStoring = false; // ...or, store everything and lose the response
  bool corruptNextPut = false;
  bool hangOnPut = false; // read nothing and never answer the next PUT (a socket that is open but dead)
  bool jobGone = false; // the server has forgotten the job
  bool busy = false; // the job is building
  bool buildSaysMissingOnce = false;
  int polls = 0;
  bool hasSmall = false;
  int? statusCode; // make /status fail with this code

  List<String> get missing => [for (final n in manifest.keys.toList()..sort()) if (!done.contains(n)) n];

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

  Map<String, dynamic> plan() => {
    'id': jobId,
    'missing': missing,
    'have': manifest.length - missing.length,
    'total': manifest.length,
    'partial': {
      for (final n in missing)
        if ((parts[n]?.length ?? 0) > 0) n: parts[n]!.length,
    },
    'bytes_missing': [for (final n in missing) manifest[n]!['size'] as int].fold<int>(0, (a, b) => a + b),
  };

  void setManifest(String body) {
    final files = (jsonDecode(body) as Map)['files'] as List;
    final next = {for (final f in files) (f as Map)['name'] as String: Map<String, dynamic>.from(f)};
    for (final n in manifest.keys.toList()) {
      if (!next.containsKey(n) || next[n]!['sha256'] != manifest[n]!['sha256']) {
        done.remove(n);
        parts.remove(n);
      }
    }
    manifest = next;
  }

  Future<void> _handle(HttpRequest req) async {
    final auth = req.headers.value('authorization');
    seen.add('${req.method} ${req.uri} $auth');
    if (auth != 'Bearer tok') return json(req, 401, {'error': 'unauthorized'});
    final path = req.uri.path;

    if (req.method == 'POST' && path == '/scans') {
      creates++;
      setManifest(await utf8.decodeStream(req));
      created = true;
      jobGone = false;
      return json(req, 201, plan());
    }
    if (req.method == 'POST' && path == '/scans/$jobId/manifest') {
      manifests++;
      final body = await utf8.decodeStream(req);
      if (jobGone || !created) return json(req, 404, {'error': 'no such job'});
      if (busy) return json(req, 409, {'error': 'job is running'});
      setManifest(body);
      return json(req, 200, plan());
    }
    if (req.method == 'GET' && path == '/scans/$jobId/files') {
      final n = req.uri.queryParameters['name']!;
      final size = manifest[n]?['size'] as int?;
      if (size == null) return json(req, 404, {'error': 'no such file'});
      return json(req, 200, {'offset': done.contains(n) ? size : (parts[n]?.length ?? 0), 'size': size});
    }
    if (req.method == 'PUT' && path == '/scans/$jobId/files') {
      puts++;
      if (hangOnPut) {
        hangOnPut = false;
        return; // keep the connection open, say nothing
      }
      final n = req.uri.queryParameters['name']!;
      final start = int.parse(req.headers.value('upload-offset')!);
      final have = parts[n]?.length ?? 0;
      if (start != have) return json(req, 409, {'error': 'offset mismatch', 'offset': have});
      final cut = puts == dropOnPut;
      final b = parts.putIfAbsent(n, BytesBuilder.new);
      var body = (await req.fold<BytesBuilder>(BytesBuilder(), (x, d) => x..add(d))).takeBytes();
      if (cut && !dropAfterStoring) {
        b.add(body.sublist(0, body.length ~/ 2));
        (await req.response.detachSocket()).destroy();
        return;
      }
      if (corruptNextPut) {
        corruptNextPut = false;
        body = Uint8List.fromList(body)..[0] ^= 0xff;
      }
      b.add(body);
      final size = manifest[n]!['size'] as int;
      var complete = false;
      if (b.length == size) {
        if (sha256Of(b.toBytes()) != manifest[n]!['sha256']) {
          parts.remove(n);
          return json(req, 422, {'error': 'checksum mismatch', 'offset': 0});
        }
        done.add(n);
        complete = true;
      }
      if (cut) {
        (await req.response.detachSocket()).destroy();
        return;
      }
      return json(req, 200, {'offset': b.length, 'complete': complete});
    }
    if (req.method == 'POST' && path == '/scans/$jobId/build') {
      if (buildSaysMissingOnce) {
        buildSaysMissingOnce = false;
        final lost = missing.isEmpty ? manifest.keys.first : missing.first;
        done.remove(lost);
        parts.remove(lost);
        return json(req, 409, {'error': 'x file(s) have not arrived yet', 'missing': missing});
      }
      if (missing.isNotEmpty) return json(req, 409, {'error': 'files missing', 'missing': missing});
      built = true;
      return json(req, 202, {'id': jobId});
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
          ? json(req, 200, {'api': 3, 'queued': 1, 'running': 1, 'jobs': 4, 'free_bytes': 3 << 30})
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
      if (jobGone || !created) return json(req, 404, {'error': 'no such job'});
      polls++;
      final status = !built ? 'uploading' : (polls < 3 ? 'running' : 'done');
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

  /// A scan folder with [n] photos of [bytes] each (different content per photo), as sync entries.
  Future<List<SyncFile>> makeScan({int n = 3, int bytes = 300000, int tag = 0, String session = '{}'}) async {
    final dir = Directory('${tmp.path}/scan')..createSync(recursive: true);
    final imgs = Directory('${dir.path}/images')..createSync(recursive: true);
    for (var i = 0; i < n; i++) {
      File('${imgs.path}/IMG_${(i + 1).toString().padLeft(4, '0')}.jpg')
          .writeAsBytesSync(List.generate(bytes, (k) => (k * 31 + i * 7 + tag) % 251));
    }
    return scanFiles(dir, session);
  }

  Uint8List bytesOf(String name) => fake.parts[name]!.toBytes();

  test('sync only what is missing, build, poll, download', () async {
    final files = await makeScan();
    final c = ScannerClient(cfg());
    SyncProgress? last;
    final seenProgress = <SyncProgress>[];
    String? created;
    final id = await c.syncScan(
      files,
      onCreated: (i) async => created = i,
      onProgress: (p) {
        last = p;
        seenProgress.add(p);
      },
    );
    expect(id, jobId);
    expect(created, jobId);
    expect(fake.seen.first, startsWith('POST /scans?quality=low'));
    expect(fake.puts, 4); // session.json + 3 photos
    expect(fake.done, {for (final f in files) f.name});
    for (final f in files.where((f) => f.isPhoto)) {
      expect(sha256Of(bytesOf(f.name)), f.sha256);
    }
    expect((last!.photosDone, last!.photosTotal), (3, 3));
    expect(last!.bytesDone, last!.bytesTotal);
    // progress never goes backwards
    for (var i = 1; i < seenProgress.length; i++) {
      expect(seenProgress[i].bytesDone, greaterThanOrEqualTo(seenProgress[i - 1].bytesDone));
    }
    await c.build(id, quality: 'low');
    expect(fake.built, isTrue);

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
      expect(old.ok, isFalse);
      expect(old.message, contains('too old'));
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
      expect(describeStatus({'api': 3, 'running': 0, 'queued': 0}).message, contains('idle'));
      expect(describeStatus({'api': 2}).ok, isFalse);
      expect(describeStatus({'api': 2}).message, contains('too old'));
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
    await c.syncScan(await makeScan(n: 1), quality: 'check');
    expect(fake.seen.first, startsWith('POST /scans?quality=check'));
    final st = JobStatus.fromJson({
      'id': jobId,
      'status': 'done',
      'coverage': {'good_pct': 80.0, 'weak_pct': 12.0, 'gap_pct': 8.0},
    });
    expect(st.coverage!['gap_pct'], 8.0);
    expect(JobStatus.fromJson({'id': jobId, 'status': 'done'}).coverage, isNull);
  });

  test('connection cut half-way through a photo: continues from the bytes the server kept', () async {
    final files = await makeScan(n: 2);
    fake.dropOnPut = 2; // session.json is PUT 1; the first photo is cut in half
    await ScannerClient(cfg()).syncScan(files, retryDelay: Duration.zero);
    expect(fake.done, {for (final f in files) f.name});
    for (final f in files.where((f) => f.isPhoto)) {
      expect(sha256Of(bytesOf(f.name)), f.sha256);
    }
    expect(fake.puts, 4); // session + 2 photos + 1 continuation
    // the continuation asked where to resume instead of starting the photo over
    expect(fake.seen.where((s) => s.startsWith('GET /scans/$jobId/files')).length, 1);
  });

  test('response lost after the photo was stored: not sent twice', () async {
    final files = await makeScan(n: 2);
    fake.dropOnPut = 2;
    fake.dropAfterStoring = true;
    await ScannerClient(cfg()).syncScan(files, retryDelay: Duration.zero);
    expect(fake.done.length, 3);
    expect(fake.puts, 3); // the server's state showed the photo had landed
  });

  test('a photo damaged in transit is refused by the server and sent again whole', () async {
    final files = await makeScan(n: 1);
    fake.corruptNextPut = false;
    // session.json goes first; corrupt the photo (second PUT) by arming the flag after the first request
    final c = ScannerClient(cfg());
    var armed = false;
    await c.syncScan(files, retryDelay: Duration.zero, onProgress: (p) {
      if (!armed && p.bytesDone > 0) {
        armed = true;
        fake.corruptNextPut = true;
      }
    });
    expect(fake.done, {for (final f in files) f.name});
    expect(fake.puts, 3); // session, damaged photo, photo again
    expect(sha256Of(bytesOf('images/IMG_0001.jpg')), files.last.sha256);
  });

  test('a half-sent photo continues from the offset in the server answer, without a refused attempt', () async {
    final files = await makeScan(n: 1);
    final photo = files.last;
    final prefix = await photo.open(0).expand((x) => x).take(100000).toList();
    fake
      ..created = true
      ..manifest = {for (final f in files) f.name: f.toJson()};
    fake.parts[photo.name] = BytesBuilder()..add(prefix);
    fake.done.add('session.json');
    fake.parts['session.json'] = BytesBuilder()..add(await files.first.open(0).expand((x) => x).toList());
    await ScannerClient(cfg()).syncScan(files, resumeId: jobId);
    expect(fake.puts, 1); // no 409 round trip
    expect(sha256Of(bytesOf(photo.name)), photo.sha256);
  });

  test('a connection that goes silent is given up on and the photo continues from the server offset', () async {
    final old = ScannerClient.stallTimeout;
    ScannerClient.stallTimeout = const Duration(milliseconds: 400);
    addTearDown(() => ScannerClient.stallTimeout = old);
    final files = await makeScan(n: 1);
    fake.hangOnPut = false;
    final c = ScannerClient(cfg());
    var armed = false;
    await c.syncScan(files, retryDelay: Duration.zero, onProgress: (p) {
      if (!armed && p.bytesDone > 0) {
        armed = true; // the note is across; the photo's PUT will hang
        fake.hangOnPut = true;
      }
    });
    expect(fake.done, {for (final f in files) f.name});
    expect(fake.puts, 3);
  });

  test('resuming into the same job sends only what the server still lacks', () async {
    final files = await makeScan(n: 4);
    // An earlier attempt got the note and two photos across, then the app died.
    fake
      ..created = true
      ..manifest = {for (final f in files) f.name: f.toJson()};
    for (final f in files.take(4)) {  // the note and three of the four photos
      fake.parts[f.name] = BytesBuilder()..add(await f.open(0).expand((x) => x).toList());
      fake.done.add(f.name);
    }
    final id = await ScannerClient(cfg()).syncScan(files, resumeId: jobId);
    expect(id, jobId);
    expect(fake.creates, 0);
    expect(fake.manifests, 1);
    expect(fake.puts, 1); // only the last photo
    expect(fake.done.length, 5);
  });

  test('adding photos sends only the new ones (and a changed session note)', () async {
    final c = ScannerClient(cfg());
    final v1 = await makeScan(n: 3, session: '{"photos": 3}');
    await c.syncScan(v1);
    await c.build(jobId);
    fake.puts = 0;
    fake.built = false;
    fake.seen.clear();
    File('${tmp.path}/scan/images/IMG_0004.jpg').writeAsBytesSync(List.generate(300000, (k) => (k * 13) % 251));
    final v2 = await scanFiles(Directory('${tmp.path}/scan'), '{"photos": 4}');
    final sent = <String>[];
    await c.syncScan(v2, resumeId: jobId);
    sent.addAll(fake.seen.where((s) => s.startsWith('PUT')));
    expect(fake.puts, 2); // the new photo and the new session.json, nothing else
    expect(sent.any((s) => s.contains('IMG_0004')), isTrue);
    expect(sent.any((s) => s.contains('IMG_0001')), isFalse);
    expect(fake.done.length, 5);
  });

  test('photos removed on the phone are dropped from the wanted set', () async {
    final c = ScannerClient(cfg());
    await c.syncScan(await makeScan(n: 3));
    File('${tmp.path}/scan/images/IMG_0002.jpg').deleteSync();
    final v2 = await scanFiles(Directory('${tmp.path}/scan'), '{}');
    fake.puts = 0;
    await c.syncScan(v2, resumeId: jobId);
    expect(fake.puts, 0);
    expect(fake.manifest.keys, isNot(contains('images/IMG_0002.jpg')));
    expect(fake.done, isNot(contains('images/IMG_0002.jpg')));
  });

  test('a job the server has forgotten is started again from scratch', () async {
    final files = await makeScan(n: 1);
    fake.created = true;
    fake.jobGone = true;
    String? created;
    await ScannerClient(cfg()).syncScan(files, resumeId: jobId, onCreated: (id) async => created = id);
    expect(created, jobId);
    expect(fake.creates, 1);
    expect(fake.done.length, 2);
  });

  test('a scan that is building refuses new photos with a clear, non-retryable error', () async {
    fake
      ..created = true
      ..busy = true;
    await expectLater(
      ScannerClient(cfg()).syncScan(await makeScan(n: 1), resumeId: jobId, retryDelay: Duration.zero),
      throwsA(isA<CloudException>().having((e) => e.retryable, 'retryable', false).having((e) => e.message, 'm', contains('409'))),
    );
    expect(fake.puts, 0);
  });

  test('build that finds files missing syncs them again and retries once', () async {
    final files = await makeScan(n: 2);
    final c = ScannerClient(cfg());
    await c.syncScan(files);
    fake.buildSaysMissingOnce = true;
    fake.puts = 0;
    await c.build(jobId, files: files);
    expect(fake.built, isTrue);
    expect(fake.puts, 1);
  });

  test('build without the files to resend reports the gap instead of looping', () async {
    final c = ScannerClient(cfg());
    await c.syncScan(await makeScan(n: 1));
    fake.buildSaysMissingOnce = true;
    await expectLater(c.build(jobId), throwsA(isA<CloudException>().having((e) => e.message, 'm', contains('Tap upload again'))));
  });

  test('gives up after maxRetries; rejections are not retried', () async {
    final files = await makeScan(n: 1);
    fake.dropOnPut = 1;
    final c = ScannerClient(cfg());
    await expectLater(
      c.syncScan(files, maxRetries: 0, retryDelay: Duration.zero),
      throwsA(isA<CloudException>().having((e) => e.retryable, 'retryable', true)),
    );
    final bad = ScannerClient(cfg(token: 'x'));
    await expectLater(
      bad.syncScan(files, retryDelay: Duration.zero),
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
