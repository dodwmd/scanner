import 'package:material_ui/material_ui.dart';

import 'client.dart';
import 'progress.dart';

/// Asks how to retry a failed job and re-queues it. Returns true if a retry was queued.
Future<bool> retryFailedJob(BuildContext context, ScannerClient client, String jobId, String? error) async {
  final messenger = ScaffoldMessenger.of(context);
  final choice = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Retry this scan?'),
      content: Text(
        '${error == null ? '' : '${friendlyError(error)}\n\n'}'
        'Continue keeps the finished steps and resumes where it stopped. '
        'Start over throws away all intermediate results; use it if you suspect they are bad.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(c, 'restart'), child: const Text('Start over')),
        FilledButton(onPressed: () => Navigator.pop(c, 'continue'), child: const Text('Continue')),
      ],
    ),
  );
  if (choice == null) return false;
  try {
    await client.retryJob(jobId, restart: choice == 'restart');
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Queued again on the server.')));
    return true;
  } on CloudException catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Retry failed: ${e.message}')));
    return false;
  }
}
