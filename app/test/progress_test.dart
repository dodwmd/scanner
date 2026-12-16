import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/cloud/client.dart';
import 'package:scanner_app/cloud/progress.dart';

void main() {
  test('raw tool names become plain steps, in order', () {
    final raws = [
      'colmap feature_extractor',
      'colmap exhaustive_matcher',
      'colmap sequential_matcher',
      'colmap mapper',
      'colmap image_undistorter',
      'InterfaceCOLMAP',
      'DensifyPointCloud',
      'ReconstructMesh',
      'python3 clean_mesh.py',
      'TextureMesh',
    ];
    final infos = [for (final r in raws) stageInfo(r)!];
    expect(infos.first.label, 'Step 1 of 9: Finding details in your photos');
    expect(infos[1].step, infos[2].step);
    for (var i = 1; i < infos.length; i++) {
      expect(infos[i].fraction, greaterThanOrEqualTo(infos[i - 1].fraction));
    }
    expect(infos.last.step, 9);
    expect(stageInfo('python3 slim_glb.py')!.step, 9); // finishing helpers fold into the last step
    expect(stageInfo('something new'), isNull);
    expect(stageInfo(null), isNull);
  });

  test('a running job exposes progress; others do not', () {
    expect(JobStatus.fromJson({'id': 'a', 'status': 'running', 'stage': 'DensifyPointCloud'}).progress, 0.6);
    expect(JobStatus.fromJson({'id': 'a', 'status': 'running', 'stage': 'weird'}).progress, isNull);
    expect(JobStatus.fromJson({'id': 'a', 'status': 'done', 'stage': 'done'}).progress, isNull);
  });

  group('friendlyError', () {
    test('known failures say what to do', () {
      expect(friendlyError('exit 1: SfM failed: no model produced.').message, contains('lined up'));
      expect(friendlyError('exit 137').fix, contains('lower quality'));
      expect(friendlyError('exit 1: OSError: No space left on device').message, contains('disk'));
      expect(friendlyError("'colmap' not found and docker unavailable").fix, contains('setup'));
      expect(friendlyError('exit 1: ReconstructMesh exited with code 1').fix, contains('Retry'));
    });
    test('unknown and missing errors still give advice, never the raw text', () {
      expect(friendlyError('exit 9: xyzzy').message, isNot(contains('xyzzy')));
      expect(friendlyError(null).fix, isNotEmpty);
    });
  });

  test('time left is rounded and honest', () {
    expect(formatEta(10), 'less than a minute left');
    expect(formatEta(60), 'about 1 min left');
    expect(formatEta(250), 'about 4 min left');
    expect(formatEta(3600), 'about 1 h left');
    expect(formatEta(4800), 'about 1 h 20 min left');
    expect(JobStatus.fromJson({'id': 'a', 'status': 'running', 'eta': 300}).eta, 300);
    expect(JobStatus.fromJson({'id': 'a', 'status': 'running'}).eta, isNull);
  });
}
