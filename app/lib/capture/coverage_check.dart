import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../cloud/client.dart';
import '../cloud/sync.dart';
import '../viewer/model_page.dart';
import 'guidance.dart';
import 'orientation.dart';
import 'session.dart';
import 'shrink.dart';

/// Uploads the photos so far for a fast, coarse reconstruction in which areas the
/// photos don't cover well are pink, then shows it in the 3D viewer.
Future<void> runCoverageCheck(
  BuildContext context,
  CaptureSession s,
  CloudSettings settings, {
  HeadingCoverage? heading,
}) async {
  if (!settings.configured) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Set the server on the scan list first.')),
    );
    return;
  }
  if (s.photos.length < 10) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Take at least 10 photos first.')),
    );
    return;
  }
  final progress = ValueNotifier<String>('Preparing photos…');
  var cancelled = false;
  final nav = Navigator.of(context);
  // ignore: unawaited_futures
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: const Text('Checking coverage'),
      content: ValueListenableBuilder<String>(
        valueListenable: progress,
        builder: (_, v, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [const LinearProgressIndicator(), const SizedBox(height: 16), Text(v)],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            cancelled = true;
            Navigator.pop(c);
          },
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  final client = ScannerClient(settings);
  String? jobId;
  String? error;
  JobStatus? done;
  Directory? tmpDir;
  await WakelockPlus.enable();
  try {
    // Small copies of the photos go to a throwaway job; the originals are never touched.
    final base = await getTemporaryDirectory();
    tmpDir = await Directory('${base.path}/check_${DateTime.now().microsecondsSinceEpoch}').create(recursive: true);
    await shrinkSessionTo(
      s.dir.path,
      tmpDir.path,
      maxEdge: checkPhotoEdge,
      onProgress: (d, t) => progress.value = 'Preparing photos $d of $t…',
    );
    // session.json for the server is the clean upload copy, not the phone's bookkeeping file.
    final files = await scanFiles(tmpDir, s.uploadJson());
    jobId = await client.syncScan(
      files,
      quality: 'check',
      onProgress: (p) => progress.value = 'Sending ${p.photosDone} of ${p.photosTotal} photos',
    );
    await client.build(jobId, quality: 'check', files: files);
    progress.value = 'Building a rough model…';
    var lost = 0;
    while (!cancelled) {
      await Future<void>.delayed(const Duration(seconds: 3));
      try {
        final st = await client.status(jobId);
        lost = 0;
        if (st.status == 'done') {
          done = st;
          break;
        }
        if (st.status == 'failed') {
          error = st.error ?? 'failed';
          break;
        }
        progress.value = st.label;
      } on CloudException catch (e) {
        if (!e.retryable || ++lost > 20) rethrow; // ~1 min of no connection
        progress.value = 'Can\'t reach the server; retrying…';
      }
    }
    if (done != null && !cancelled) {
      final file = File('${s.dir.path}/coverage.glb');
      await client.downloadModel(jobId, file);
      if (nav.mounted) nav.pop(); // the progress dialog
      cancelled = true; // already closed
      s.lastCheck = CoverageCheck(
        time: DateTime.now(),
        photos: s.photos.length,
        gapPct: (done.coverage?['gap_pct'] as num?)?.toDouble(),
        weakPct: (done.coverage?['weak_pct'] as num?)?.toDouble(),
        gapBearings: [for (final g in gapSpots(done.coverage)) g.bearing],
      );
      await s.save();
      if (!context.mounted) return;
      await nav.push(
        MaterialPageRoute(
          builder: (_) => ModelPage(
            file: file,
            title: 'Coverage check',
            coverage: done!.coverage,
            advice: adviceFor(done.coverage, heading ?? HeadingCoverage()),
          ),
        ),
      );
    }
  } on CloudException catch (e) {
    error = e.message;
  } catch (e) {
    error = '$e';
  } finally {
    await WakelockPlus.disable();
    try {
      await tmpDir?.delete(recursive: true); // the shrunk copies are throwaway
    } catch (_) {}
    // The coarse model is throwaway: don't leave it on the server.
    if (jobId != null) {
      try {
        await client.deleteJob(jobId);
      } on Object {
        // best effort
      }
    }
  }
  if (!cancelled && nav.mounted) nav.pop();
  if (error != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Coverage check failed: $error')),
    );
  }
}
