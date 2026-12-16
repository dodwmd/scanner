import 'dart:convert';
import 'dart:io';

import '../capture/session.dart';
import '../cloud/client.dart';

/// Jobs the user is waiting for: uploaded while we were watching, not yet reported as finished.
/// Persisted, so a check that runs while the app is closed knows what to look for. Jobs that were
/// already finished before the user started waiting never appear here, so old scans never notify.
class PendingJobs {
  PendingJobs(this.file);
  final File file;

  Future<Set<String>> load() async {
    try {
      return (jsonDecode(await file.readAsString()) as List).cast<String>().toSet();
    } catch (_) {
      return {};
    }
  }

  Future<void> _save(Set<String> ids) => file.writeAsString(jsonEncode(ids.toList()), flush: true);

  Future<void> add(String id) async => _save((await load())..add(id));

  Future<void> remove(String id) async => _save((await load())..remove(id));
}

class ReadyModel {
  const ReadyModel(this.scanName, this.jobId);
  final String scanName;
  final String jobId;
}

/// Asks the server about every pending job. Returns the scans whose model just became ready
/// (and forgets them), and also forgets jobs that failed or no longer exist. Network errors keep
/// the job pending so the next check tries again.
Future<List<ReadyModel>> collectReady({
  required PendingJobs pending,
  required List<CaptureSession> sessions,
  required Future<JobStatus> Function(String id) status,
}) async {
  final ready = <ReadyModel>[];
  for (final id in await pending.load()) {
    final scan = sessions.where((s) => s.jobId == id).firstOrNull;
    try {
      final st = await status(id);
      if (st.status == 'done' && scan != null) {
        ready.add(ReadyModel(scan.name, id));
      }
      if (st.status == 'done' || st.status == 'failed' || scan == null) await pending.remove(id);
    } on CloudException catch (e) {
      if (!e.retryable) await pending.remove(id); // e.g. 404: job deleted
    }
  }
  return ready;
}
