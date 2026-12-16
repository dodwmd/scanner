import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/cloud/client.dart';
import 'package:scanner_app/notify/watcher.dart';

void main() {
  late Directory tmp;
  late PendingJobs pending;
  late List<CaptureSession> sessions;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('watch');
    pending = PendingJobs(File('${tmp.path}/pending.json'));
    sessions = [
      CaptureSession(dir: Directory('${tmp.path}/a'), name: 'Kitchen', jobId: 'j1'),
      CaptureSession(dir: Directory('${tmp.path}/b'), name: 'Garage', jobId: 'j2'),
    ];
  });
  tearDown(() => tmp.delete(recursive: true));

  JobStatus st(String id, String status) => JobStatus(id: id, status: status);

  test('pending set persists and tolerates a missing or corrupt file', () async {
    expect(await pending.load(), isEmpty);
    await pending.add('j1');
    await pending.add('j1');
    expect(await PendingJobs(pending.file).load(), {'j1'});
    await pending.file.writeAsString('garbage');
    expect(await pending.load(), isEmpty);
  });

  test('reports only jobs that are pending and done, once', () async {
    await pending.add('j1');
    await pending.add('j2');
    Future<JobStatus> status(String id) async => st(id, id == 'j1' ? 'done' : 'running');
    final first = await collectReady(pending: pending, sessions: sessions, status: status);
    expect(first.map((r) => r.scanName), ['Kitchen']);
    expect(await pending.load(), {'j2'}); // j2 still being built
    final again = await collectReady(pending: pending, sessions: sessions, status: status);
    expect(again, isEmpty); // no duplicate notification
  });

  test('a finished job that was never pending (an old scan) is not announced', () async {
    final r = await collectReady(pending: pending, sessions: sessions, status: (id) async => st(id, 'done'));
    expect(r, isEmpty);
  });

  test('failed jobs are dropped silently', () async {
    await pending.add('j1');
    final r = await collectReady(pending: pending, sessions: sessions, status: (id) async => st(id, 'failed'));
    expect(r, isEmpty);
    expect(await pending.load(), isEmpty);
  });

  test('network errors keep the job pending; a deleted job is forgotten', () async {
    await pending.add('j1');
    await pending.add('j2');
    Future<JobStatus> status(String id) async => throw CloudException(
          id == 'j1' ? 'offline' : 'gone',
          retryable: id == 'j1',
        );
    final r = await collectReady(pending: pending, sessions: sessions, status: status);
    expect(r, isEmpty);
    expect(await pending.load(), {'j1'});
  });

  test('a pending job whose scan was deleted from the phone is dropped', () async {
    await pending.add('zzz');
    await collectReady(pending: pending, sessions: sessions, status: (id) async => st(id, 'running'));
    expect(await pending.load(), isEmpty);
  });
}
