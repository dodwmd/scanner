import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../viewer/model_page.dart';
import 'client.dart';
import 'retry.dart';

/// Every job on the reconstruction server: open finished models (downloaded to the
/// phone and cached for offline viewing), or delete jobs you no longer need.
class ServerPage extends StatefulWidget {
  const ServerPage({super.key, required this.settings});

  final CloudSettings settings;

  @override
  State<ServerPage> createState() => _ServerPageState();
}

class _ServerPageState extends State<ServerPage> {
  late final ScannerClient _client = ScannerClient(widget.settings);
  List<JobStatus>? _jobs;
  String? _error;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final jobs = await _client.listJobs();
      if (mounted) {
        setState(() {
          _jobs = jobs;
          _error = null;
        });
      }
    } on CloudException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _snack(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  static String label(JobStatus j) {
    final d = j.created?.toLocal();
    if (d == null) return j.id.substring(0, 8);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<File> _cacheFile(String id) async {
    final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/models');
    await dir.create(recursive: true);
    return File('${dir.path}/$id.glb');
  }

  Future<void> _open(JobStatus j) async {
    setState(() => _busy.add(j.id));
    try {
      final f = await _cacheFile(j.id);
      try {
        await _client.downloadViewModel(j.id, f);
      } on CloudException catch (e) {
        if (!await f.exists()) {
          _snack('Download failed: ${e.message}');
          return;
        }
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ModelPage(
            file: f,
            title: label(j),
            report: j.report,
            loadObj: j.objSize == null ? null : () => _client.downloadObj(j.id, File('${f.path}.obj.zip')),
            loadFull: () => _client.downloadModel(j.id, File('${f.path}.full.glb')),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(j.id));
    }
  }

  Future<void> _delete(JobStatus j) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${label(j)} from the server?'),
        content: const Text('The photos and model on the server are removed. Copies on this phone stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _client.deleteJob(j.id);
      final f = await _cacheFile(j.id);
      if (await f.exists()) await f.delete();
      await _load();
    } on CloudException catch (e) {
      _snack('Delete failed: ${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final jobs = _jobs;
    return Scaffold(
      appBar: AppBar(title: const Text('Server models'), actions: [
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
      ]),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : jobs == null
              ? const Center(child: CircularProgressIndicator())
              : jobs.isEmpty
                  ? const Center(child: Text('No jobs on the server yet.'))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        itemCount: jobs.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final j = jobs[i];
                          final mb = j.size == null ? '' : ' · ${(j.size! / 1e6).toStringAsFixed(1)} MB';
                          return ListTile(
                            title: Text(label(j)),
                            subtitle: Text('${j.label}${j.quality == null ? '' : ' · ${j.quality}'}$mb'),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              if (_busy.contains(j.id))
                                const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                              else if (j.status == 'done')
                                IconButton(tooltip: 'Download & view', icon: const Icon(Icons.view_in_ar), onPressed: () => _open(j)),
                              if (j.status == 'failed' && !_busy.contains(j.id))
                                IconButton(
                                  tooltip: 'Retry',
                                  icon: const Icon(Icons.replay),
                                  onPressed: () async {
                                    if (await retryFailedJob(context, _client, j.id, j.error)) _load();
                                  },
                                ),
                              IconButton(
                                tooltip: 'Delete from server',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: j.isProcessing ? null : () => _delete(j),
                              ),
                            ]),
                            onTap: j.status == 'done' && !_busy.contains(j.id) ? () => _open(j) : null,
                          );
                        },
                      ),
                    ),
    );
  }
}
