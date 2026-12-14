import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/cloud/client.dart';

void main() {
  late HttpServer server;
  late Directory tmp;
  final seen = <String>[];
  var polls = 0;

  setUp(() async {
    HttpOverrides.global = null; // flutter_test blocks real sockets by default
    tmp = await Directory.systemTemp.createTemp('client_test');
    seen.clear();
    polls = 0;
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      final auth = req.headers.value('authorization');
      seen.add('${req.method} ${req.uri} $auth');
      void json(int code, Object o) {
        req.response
          ..statusCode = code
          ..write(jsonEncode(o));
        req.response.close();
      }

      if (auth != 'Bearer tok') return json(401, {'error': 'unauthorized'});
      if (req.method == 'POST') {
        final n = (await req.fold<int>(0, (a, b) => a + b.length));
        return n == 0
            ? json(400, {'error': 'empty'})
            : json(202, {'id': '0123456789abcdef'});
      }
      if (req.uri.path.endsWith('model.glb')) {
        req.response.add(utf8.encode('glTF-bytes'));
        return req.response.close();
      }
      polls++;
      json(200, {
        'id': '0123456789abcdef',
        'status': polls < 2 ? 'running' : 'done',
        'stage': 'colmap mapper',
      });
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  CloudSettings cfg({String token = 'tok'}) => CloudSettings(
    url: 'http://127.0.0.1:${server.port}/',
    token: token,
    quality: 'low',
  );

  test('upload, poll, download', () async {
    final zip = File('${tmp.path}/s.zip')
      ..writeAsBytesSync(List.filled(5000, 7));
    final c = ScannerClient(cfg());
    var last = 0.0;
    final id = await c.upload(zip, onProgress: (p) => last = p);
    expect(id, '0123456789abcdef');
    expect(last, 1.0);
    expect(seen.first, startsWith('POST /jobs?quality=low'));

    final a = await c.status(id);
    expect(a.isActive, true);
    expect(a.label, 'Processing: colmap mapper');
    expect((await c.status(id)).status, 'done');

    final f = await c.downloadModel(id, File('${tmp.path}/m.glb'));
    expect(f.readAsStringSync(), 'glTF-bytes');
    expect(File('${tmp.path}/m.glb.part').existsSync(), false);
  });

  test('bad token and unreachable server give readable errors', () async {
    final zip = File('${tmp.path}/s.zip')..writeAsBytesSync([1, 2, 3]);
    await expectLater(
      ScannerClient(cfg(token: 'x')).upload(zip),
      throwsA(
        isA<CloudException>().having(
          (e) => e.message,
          'message',
          contains('401'),
        ),
      ),
    );
    final dead = CloudSettings(url: 'http://127.0.0.1:1', token: 'tok');
    await expectLater(
      ScannerClient(dead).status('0123456789abcdef'),
      throwsA(
        isA<CloudException>().having(
          (e) => e.message,
          'message',
          contains('Cannot reach'),
        ),
      ),
    );
  });

  test('settings and job id persist', () async {
    final f = File('${tmp.path}/settings.json');
    await cfg().save(f);
    expect((await CloudSettings.load(f)).token, 'tok');
    expect(
      (await CloudSettings.load(File('${tmp.path}/missing.json'))).configured,
      false,
    );

    final s = await CaptureSession.create(tmp);
    s.jobId = 'abc';
    await s.save();
    expect((await CaptureSession.load(s.dir))!.jobId, 'abc');
  });
}
