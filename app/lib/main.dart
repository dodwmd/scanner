import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'capture/capture_page.dart';
import 'capture/export.dart';
import 'capture/session.dart';
import 'cloud/client.dart';
import 'cloud/retry.dart';
import 'cloud/server_page.dart';
import 'viewer/model_page.dart';

void main() => runApp(const ScannerApp());

class ScannerApp extends StatelessWidget {
  const ScannerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Scanner',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xFF2E6B5E),
      useMaterial3: true,
    ),
    home: const ScansPage(),
  );
}

Future<Directory> sessionsRoot() async {
  final base = await getApplicationDocumentsDirectory();
  return Directory('${base.path}/sessions');
}

Future<File> settingsFile() async =>
    File('${(await getApplicationDocumentsDirectory()).path}/settings.json');

class ScansPage extends StatefulWidget {
  const ScansPage({super.key});

  @override
  State<ScansPage> createState() => _ScansPageState();
}

class _ScansPageState extends State<ScansPage> with WidgetsBindingObserver {
  List<CaptureSession>? _sessions;
  CloudSettings _settings = const CloudSettings();
  final Map<String, JobStatus> _jobs = {}; // by job id
  final Map<String, double> _uploading = {}; // by session dir, 0..1
  final Set<String> _unreachable = {}; // job ids whose last poll hit a network error
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _refreshJobs());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from power save or the background: check the server straight away.
    if (state == AppLifecycleState.resumed) _refreshJobs();
  }

  Future<void> _init() async {
    _settings = await CloudSettings.load(await settingsFile());
    await _reload();
  }

  Future<void> _reload() async {
    final s = await CaptureSession.listAll(await sessionsRoot());
    if (mounted) setState(() => _sessions = s);
    _refreshJobs();
  }

  bool _refreshing = false;

  /// Polls the server for every uploaded scan that isn't finished yet.
  Future<void> _refreshJobs() async {
    if (_refreshing || !_settings.configured) return;
    _refreshing = true;
    try {
      final client = ScannerClient(_settings);
      for (final s in _sessions ?? <CaptureSession>[]) {
        final id = s.jobId;
        if (id == null) continue;
        final known = _jobs[id];
        if (known != null && !known.isActive && !_unreachable.contains(id)) {
          continue;
        }
        try {
          final st = await client.status(id);
          if (mounted) {
            setState(() {
              _unreachable.remove(id);
              _jobs[id] = st;
            });
          }
        } on CloudException catch (e) {
          if (!mounted) continue;
          if (e.retryable) {
            // Network trouble (power save, Wi-Fi roaming): keep what we knew
            // and try again on the next poll.
            setState(() => _unreachable.add(id));
          } else {
            setState(() {
              _unreachable.remove(id);
              _jobs[id] = JobStatus(id: id, status: 'failed', error: e.message);
            });
          }
        }
      }
    } finally {
      _refreshing = false;
    }
  }

  void _snack(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _editSettings() async {
    final url = TextEditingController(text: _settings.url);
    final token = TextEditingController(text: _settings.token);
    var quality = _settings.quality;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text('Reconstruction server'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: url,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Server URL',
                  hintText: 'https://scan.example.com',
                ),
              ),
              TextField(
                controller: token,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Access token'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: quality,
                decoration: const InputDecoration(labelText: 'Quality'),
                items: const [
                  DropdownMenuItem(value: 'low', child: Text('Low (fastest)')),
                  DropdownMenuItem(value: 'medium', child: Text('Medium')),
                  DropdownMenuItem(
                    value: 'high',
                    child: Text('High (slowest)'),
                  ),
                ],
                onChanged: (v) => setD(() => quality = v ?? quality),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final next = CloudSettings(
      url: url.text.trim(),
      token: token.text.trim(),
      quality: quality,
    );
    await next.save(await settingsFile());
    setState(() => _settings = next);
    _refreshJobs();
  }

  Future<void> _openServer() async {
    if (!_settings.configured) {
      await _editSettings();
      if (!_settings.configured) return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ServerPage(settings: _settings)),
    );
  }

  Future<void> _upload(CaptureSession s) async {
    if (!_settings.configured) {
      await _editSettings();
      if (!_settings.configured) return;
    }
    final key = s.dir.path;
    setState(() => _uploading[key] = 0);
    // A sleeping screen drops the connection mid-upload.
    await WakelockPlus.enable();
    try {
      final zip = await exportSessionZip(s);
      // If this scan has an unfinished upload on the server, continue it; the
      // client falls back to a fresh upload when that id is gone or finished.
      await ScannerClient(_settings).uploadResumable(
        zip,
        resumeId: s.jobId,
        onCreated: (id) async {
          s.jobId = id; // remembered at once so a crash/restart can resume
          await s.save();
        },
        onProgress: (p) {
          if (mounted) setState(() => _uploading[key] = p);
        },
      );
      _snack('Uploaded. The server is processing it.');
      await _reload();
    } on CloudException catch (e) {
      _snack('Upload interrupted: ${e.message}. Tap upload to resume.');
      await _reload();
    } catch (e) {
      _snack('Upload failed: $e');
    } finally {
      await WakelockPlus.disable();
      if (mounted) setState(() => _uploading.remove(key));
    }
  }

  /// Opens the 3D viewer. Always fetches the current model from the server (an
  /// older cached copy can be stale or broken) and falls back to the cache offline.
  Future<void> _openModel(CaptureSession s) async {
    final cached = File('${s.dir.path}/model.glb');
    _snack('Downloading model…');
    try {
      await ScannerClient(_settings).downloadModel(s.jobId!, cached);
    } on CloudException catch (e) {
      if (!await cached.exists()) {
        _snack('Download failed: ${e.message}');
        return;
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ModelPage(file: cached, title: s.name)),
    );
  }

  Future<void> _newScan() async {
    final s = await CaptureSession.create(await sessionsRoot());
    if (!mounted) return;
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => CapturePage(session: s, settings: _settings)));
    _reload();
  }

  Future<void> _export(CaptureSession s) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('Preparing zip…')));
    try {
      final f = await exportSessionZip(s);
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(
        ShareParams(files: [XFile(f.path)], text: s.name),
      );
    } catch (e) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text('Export failed: $e')));
    }
  }

  Future<void> _delete(CaptureSession s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete "${s.name}"?'),
        content: Text(
          '${s.photos.length} photos will be removed from this phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await s.dir.delete(recursive: true);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scans'),
        actions: [
          IconButton(
            tooltip: 'Models on the server',
            icon: const Icon(Icons.cloud_download_outlined),
            onPressed: _openServer,
          ),
          IconButton(
            tooltip: 'Server settings',
            icon: const Icon(Icons.cloud_outlined),
            onPressed: _editSettings,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newScan,
        icon: const Icon(Icons.photo_camera),
        label: const Text('New scan'),
      ),
      body: sessions == null
          ? const Center(child: CircularProgressIndicator())
          : sessions.isEmpty
          ? const Center(
              child: Text(
                'No scans yet.\nTap "New scan" and walk around the space.',
                textAlign: TextAlign.center,
              ),
            )
          : ListView.separated(
              itemCount: sessions.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final s = sessions[i];
                final blurry = s.photos
                    .where((p) => (p.blurScore ?? 999) < 60)
                    .length;
                final job = s.jobId == null ? null : _jobs[s.jobId];
                final up = _uploading[s.dir.path];
                final photos =
                    '${s.photos.length} photos${blurry > 0 ? ' · $blurry possibly blurry' : ''}';
                return ListTile(
                  title: Text(s.name),
                  subtitle: Text(
                    [
                      photos,
                      if (up != null)
                        'Uploading ${(up * 100).round()}%'
                      else if (s.jobId != null && _unreachable.contains(s.jobId))
                        'Can\'t reach the server; retrying…${job == null ? '' : '\nLast known: ${job.label}'}'
                      else if (job != null)
                        job.label
                      else if (s.jobId != null)
                        'Uploaded',
                    ].join('\n'),
                  ),
                  isThreeLine: up != null || s.jobId != null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (job?.status == 'done')
                        IconButton(
                          tooltip: 'View 3D model',
                          icon: const Icon(Icons.view_in_ar),
                          onPressed: () => _openModel(s),
                        )
                      else
                        IconButton(
                          tooltip: job?.status == 'uploading'
                              ? 'Resume upload'
                              : s.jobId == null
                              ? 'Upload for reconstruction'
                              : 'Upload again',
                          icon: const Icon(Icons.cloud_upload_outlined),
                          onPressed:
                              s.photos.isEmpty ||
                                  up != null ||
                                  (job?.isProcessing ?? false)
                              ? null
                              : () => _upload(s),
                        ),
                      if (job?.status == 'failed')
                        IconButton(
                          tooltip: 'Retry on server',
                          icon: const Icon(Icons.replay),
                          onPressed: () async {
                            final id = s.jobId!;
                            if (await retryFailedJob(context, ScannerClient(_settings), id, job!.error)) {
                              setState(() => _jobs.remove(id)); // forget the old failure; poll shows the new state
                              _refreshJobs();
                            }
                          },
                        ),
                      IconButton(
                        tooltip: 'Export zip',
                        icon: const Icon(Icons.ios_share),
                        onPressed: s.photos.isEmpty ? null : () => _export(s),
                      ),
                      IconButton(
                        tooltip: 'Delete',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete(s),
                      ),
                    ],
                  ),
                  onTap: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => CapturePage(session: s, settings: _settings),
                      ),
                    );
                    _reload();
                  },
                );
              },
            ),
    );
  }
}
