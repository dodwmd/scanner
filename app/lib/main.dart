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
import 'cloud/progress.dart';
import 'cloud/report.dart';
import 'cloud/retry.dart';
import 'cloud/server_page.dart';
import 'cloud/sync.dart';
import 'about_page.dart';
import 'notify/notifier.dart';
import 'notify/watcher.dart';
import 'onboarding.dart';
import 'scan_list.dart';
import 'storage.dart';
import 'theme.dart';
import 'viewer/model_page.dart';
import 'viewer/sample.dart';

void main() => runApp(const ScannerApp());

class ScannerApp extends StatelessWidget {
  const ScannerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Meshwalk',
    theme: buildTheme(),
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
  final Map<String, SyncProgress> _uploading = {}; // by session dir
  final Map<String, int> _sizes = {}; // photo bytes by session dir
  final Set<String> _unreachable = {}; // job ids whose last poll hit a network error
  Timer? _poll;
  ScanSort _sort = ScanSort.newest;
  bool _tokenRejected = false; // the last poll got a 401

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    purgeExports(); // old export zips are copies of the photos; do not keep them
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
    await _maybeOnboard();
  }

  /// First launch: show the intro once. Reopened from About.
  Future<void> _maybeOnboard() async {
    final store = OnboardingStore(await getApplicationDocumentsDirectory());
    if (await store.seen || !mounted) return;
    await _showOnboarding(store);
  }

  Future<void> _showOnboarding(OnboardingStore store) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (c) => OnboardingPage(onDone: () => Navigator.of(c).pop()),
      ),
    );
    await store.markSeen();
  }

  Future<void> _reload() async {
    final s = await CaptureSession.listAll(await sessionsRoot());
    for (final x in s) {
      _sizes[x.dir.path] = await sessionBytes(x);
    }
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
          if (st.status == 'done' || st.status == 'failed') {
            final pend = await pendingJobs();
            if ((await pend.load()).contains(id)) {
              await pend.remove(id);
              if (st.status == 'done' &&
                  WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
                await showModelReady(ReadyModel(s.name, id));
              }
            }
          } else if (st.isActive) {
            await (await pendingJobs()).add(id);
          }
          if (mounted) {
            setState(() {
              _tokenRejected = false;
              _unreachable.remove(id);
              _jobs[id] = st;
            });
          }
        } on CloudException catch (e) {
          if (!mounted) continue;
          switch (classifyPollError(e)) {
            case PollIssue.offline:
              // Network trouble (power save, Wi-Fi roaming): keep what we knew
              // and try again on the next poll.
              setState(() => _unreachable.add(id));
            case PollIssue.tokenRejected:
              // Not the scan's fault: leave its state alone and tell the user how to fix it.
              setState(() {
                _unreachable.remove(id);
                _tokenRejected = true;
              });
            case PollIssue.goneFromServer:
              setState(() {
                _unreachable.remove(id);
                _jobs[id] = JobStatus(id: id, status: 'gone');
              });
            case PollIssue.other:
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
    ServerCheck? check;
    var checking = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setD) => AlertDialog(
          title: const Text('3D model server'),
          content: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Your photos are turned into a 3D model on a server. Enter the address and access token you were given.',
                style: TextStyle(color: Palette.muted, height: 1.4),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                onChanged: (_) => setD(() {}),
                decoration: InputDecoration(
                  labelText: 'Server address',
                  hintText: 'https://scan.example.com',
                  helperMaxLines: 4,
                  helperText: url.text.trim().toLowerCase().startsWith('http://')
                      ? 'Not encrypted: photos and token travel in the clear. Use https:// if you can.'
                      : null,
                ),
              ),
              const SizedBox(height: 12),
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
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: checking || url.text.trim().isEmpty
                      ? null
                      : () async {
                          setD(() {
                            checking = true;
                            check = null;
                          });
                          final r = await ScannerClient(
                            CloudSettings(url: url.text.trim(), token: token.text.trim()),
                          ).check();
                          setD(() {
                            checking = false;
                            check = r;
                          });
                        },
                  icon: checking
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_tethering),
                  label: const Text('Test connection'),
                ),
              ),
              if (check != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      check!.message,
                      style: TextStyle(color: check!.ok ? Palette.accent : Palette.warn, height: 1.35),
                    ),
                  ),
                ),
            ],
          )),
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
    setState(() {
      _settings = next;
      _tokenRejected = false;
    });
    _refreshJobs();
  }

  /// Remember that the user is waiting for this job and, with their OK, tell them when it is done.
  Future<void> _watchForReady(String jobId) async {
    await (await pendingJobs()).add(jobId);
    try {
      // Ask once, in plain words, before Android's own dialog.
      final asked = File('${(await getApplicationDocumentsDirectory()).path}/notify_asked');
      if (!await asked.exists()) {
        if (!mounted) return;
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Tell you when it is ready?'),
            content: const Text(
              'Building the model takes a few minutes. Meshwalk can show a notification when it is done, '
              'even if the app is closed.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
              TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Notify me')),
            ],
          ),
        );
        await asked.writeAsString('1');
        if (yes != true) return;
      }
      if (await requestNotificationPermission()) await watchInBackground();
    } catch (_) {
      // notifications are a nicety; never fail the upload because of them
    }
  }

  Future<void> _openAbout() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AboutPage(
          onShowIntro: () async {
            final store = OnboardingStore(await getApplicationDocumentsDirectory());
            if (mounted) await _showOnboarding(store);
          },
        ),
      ),
    );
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

  /// Exporting a zip makes a temporary copy of the photos; say so up front if there is no room for it.
  Future<bool> _enoughSpaceToExport(CaptureSession s) async {
    final free = await freeBytes(s.dir.path);
    if (free == null) return true;
    final need = exportNeedBytes(await sessionBytes(s));
    if (free >= need) return true;
    _snack('Not enough free space to prepare the zip: it needs about ${formatBytes(need)} and '
        '${formatBytes(free)} is free. Delete something and try again. Your photos are safe.');
    return false;
  }

  Future<void> _upload(CaptureSession s) async {
    if (!_settings.configured) {
      await _editSettings();
      if (!_settings.configured) return;
    }
    final key = s.dir.path;
    setState(() => _uploading[key] = const SyncProgress(checking: true));
    // A sleeping screen drops the connection mid-upload.
    await WakelockPlus.enable();
    try {
      final client = ScannerClient(_settings);
      final files = await sessionFiles(
        s,
        onHashed: (d, t) {
          if (mounted) setState(() => _uploading[key] = SyncProgress(checking: true, photosDone: d, photosTotal: t));
        },
      );
      // Only what the server lacks is sent. The same job is reused (an interrupted upload, or more
      // photos for a scan that was already built); a new one is made if it is gone.
      final id = await client.syncScan(
        files,
        resumeId: s.jobId,
        onCreated: (id) async {
          s.jobId = id; // remembered at once so a crash/restart can resume
          await s.save();
        },
        onProgress: (p) {
          if (mounted) setState(() => _uploading[key] = p);
        },
      );
      await client.build(id, quality: _settings.quality, files: files);
      s.uploadedPhotos = s.photos.length;
      await s.save();
      _snack('Uploaded. The server is processing it.');
      await _watchForReady(id);
      await _reload();
    } on CloudException catch (e) {
      _snack('Upload interrupted: ${e.message.replaceAll(RegExp(r'\.$'), '')}. Tap upload to resume.');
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
    // The viewing copy is small enough for a phone; the full model is fetched only to share.
    final view = File('${s.dir.path}/model_view.glb');
    final full = File('${s.dir.path}/model.glb');
    final client = ScannerClient(_settings);
    _snack('Downloading model…');
    ScanReport? report;
    var hasObj = false;
    var haveView = await view.exists();
    try {
      try {
        final st = await client.status(s.jobId!);
        report = st.report;
        hasObj = st.objSize != null;
      } on CloudException {
        // the report is a nicety
      }
      await client.downloadViewModel(s.jobId!, view);
      haveView = true;
    } on CloudException catch (e) {
      if (!haveView && !await full.exists()) {
        _snack('Download failed: ${e.message}');
        return;
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final shown = haveView ? view : full;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ModelPage(
          file: shown,
          title: s.name,
          report: report,
          loadObj: hasObj ? () => client.downloadObj(s.jobId!, File('${s.dir.path}/model_obj.zip')) : null,
          loadFull: () async {
            try {
              return await client.downloadModel(s.jobId!, full);
            } on CloudException {
              if (await full.exists()) return full; // offline: share the copy we have
              rethrow;
            }
          },
        ),
      ),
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
    if (!await _enoughSpaceToExport(s)) return;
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

  Future<void> _rename(CaptureSession s) async {
    final ctrl = TextEditingController(text: s.name);
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Rename scan'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    final clean = name == null ? null : cleanScanName(name);
    if (clean == null || clean == s.name) return;
    s.name = clean;
    await s.save();
    _reload();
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

  /// Colour + short text for the scan's server state.
  (String, Color, bool) _state(CaptureSession s, JobStatus? job, SyncProgress? up) {
    if (up != null) {
      return (
        up.checking
            ? 'Checking photos'
            : 'Sending ${up.photosDone} of ${up.photosTotal} photos',
        Palette.accent,
        true,
      );
    }
    final id = s.jobId;
    if (id != null && _unreachable.contains(id)) {
      return ('Server unreachable, retrying', Palette.warn, true);
    }
    if (job == null) {
      return id == null ? ('On this phone', Palette.muted, false) : ('Uploaded', Palette.muted, false);
    }
    return switch (job.status) {
      'done' => (s.newSinceUpload > 0 ? 'Model ready · ${s.newSinceUpload} new photos' : 'Model ready', Palette.accent, false),
      'failed' => ('Failed', Palette.bad, false),
      'uploading' => (
        job.photosTotal == null ? 'Upload paused' : 'Upload paused · ${job.photosHave} of ${job.photosTotal} photos',
        Palette.warn,
        false,
      ),
      'gone' => ('Not on the server any more', Palette.warn, false),
      'queued' => ('Queued', Palette.warn, true),
      _ => (stageInfo(job.stage) == null ? 'Processing' : 'Building · step ${stageInfo(job.stage)!.step} of ${stageInfo(job.stage)!.of}', Palette.accent, true),
    };
  }

  Widget _card(CaptureSession s) {
    final job = s.jobId == null ? null : _jobs[s.jobId];
    final up = _uploading[s.dir.path];
    final blurry = s.photos.where((p) => (p.blurScore ?? 999) < 60).length;
    final (label, color, busy) = _state(s, job, up);
    final thumb = s.photos.isEmpty ? null : File('${s.dir.path}/${s.photos.last.file}');
    final ready = job?.status == 'done';
    return Container(
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Palette.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => CapturePage(session: s, settings: _settings)),
          );
          _reload();
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 84,
                height: 84,
                child: thumb != null && thumb.existsSync()
                    ? Image.file(thumb, fit: BoxFit.cover, cacheWidth: 240, errorBuilder: (_, _, _) => const _NoThumb())
                    : const _NoThumb(),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: -0.2)),
                const SizedBox(height: 4),
                Text(
                  '${s.photos.length} photos${(_sizes[s.dir.path] ?? 0) > 0 ? '  ·  ${formatBytes(_sizes[s.dir.path]!)}' : ''}${blurry > 0 ? '  ·  $blurry soft' : ''}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                const SizedBox(height: 8),
                StatusChip(label, color, busy: busy),
                if (job?.progress != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    label: 'About ${(job!.progress! * 100).round()} percent done. ${stageInfo(job.stage)?.label ?? ''}',
                    excludeSemantics: true,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(value: job.progress, minHeight: 4),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    [stageInfo(job.stage)?.text ?? '', if (job.eta != null) formatEta(job.eta!)].where((t) => t.isNotEmpty).join(' · '),
                    style: Theme.of(context).textTheme.labelSmall),
                ],
                if (job?.status == 'failed') ...[
                  const SizedBox(height: 6),
                  Text(friendlyError(job!.error).fix,
                      style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35)),
                ],
                if (up != null) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(value: up.checking ? null : up.fraction, minHeight: 4),
                  ),
                  if (!up.checking && up.bytesTotal > 0) ...[
                    const SizedBox(height: 4),
                    Text('${formatBytes(up.bytesDone)} of ${formatBytes(up.bytesTotal)}',
                        style: Theme.of(context).textTheme.labelSmall),
                  ],
                ],
              ]),
            ),
            Column(mainAxisSize: MainAxisSize.min, children: [
              if (ready)
                IconButton.filled(
                  tooltip: 'View 3D model',
                  style: IconButton.styleFrom(backgroundColor: Palette.accent, foregroundColor: const Color(0xFF04201A)),
                  icon: const Icon(Icons.view_in_ar),
                  onPressed: () => _openModel(s),
                )
              else
                IconButton.filledTonal(
                  tooltip: job?.status == 'uploading'
                      ? 'Resume upload'
                      : s.jobId == null
                          ? 'Upload for reconstruction'
                          : 'Upload again',
                  icon: const Icon(Icons.cloud_upload_outlined),
                  onPressed: s.photos.isEmpty || up != null || (job?.isProcessing ?? false) ? null : () => _upload(s),
                ),
              PopupMenuButton<String>(
                tooltip: 'More',
                icon: const Icon(Icons.more_horiz, color: Palette.muted),
                onSelected: (v) async {
                  switch (v) {
                    case 'retry':
                      final id = s.jobId!;
                      if (await retryFailedJob(context, ScannerClient(_settings), id, job?.error)) {
                        setState(() => _jobs.remove(id));
                        _refreshJobs();
                      }
                    case 'rename':
                      _rename(s);
                    case 'add':
                      await Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => CapturePage(session: s, settings: _settings)),
                      );
                      _reload();
                    case 'rebuild':
                      _upload(s);
                    case 'export':
                      _export(s);
                    case 'delete':
                      _delete(s);
                  }
                },
                itemBuilder: (_) => [
                  if (job?.status == 'failed')
                    const PopupMenuItem(value: 'retry', child: Text('Retry on server')),
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  const PopupMenuItem(value: 'add', child: Text('Add photos')),
                  if (job?.status == 'done' && s.photos.isNotEmpty)
                    PopupMenuItem(
                      value: 'rebuild',
                      child: Text(s.newSinceUpload > 0 ? 'Rebuild with ${s.newSinceUpload} new photos' : 'Rebuild the model'),
                    ),
                  if (s.photos.isNotEmpty) const PopupMenuItem(value: 'export', child: Text('Export zip')),
                  const PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: const Row(mainAxisSize: MainAxisSize.min, children: [
          MeshMark(size: 28),
          SizedBox(width: 10),
          Text('Meshwalk'),
        ]),
        actions: [
          IconButton(
            tooltip: 'Models on the server',
            icon: const Icon(Icons.cloud_download_outlined),
            onPressed: _openServer,
          ),
          IconButton(
            tooltip: 'Server settings',
            icon: const Icon(Icons.tune),
            onPressed: _editSettings,
          ),
          IconButton(
            tooltip: 'About and privacy',
            icon: const Icon(Icons.info_outline),
            onPressed: _openAbout,
          ),
          const SizedBox(width: 4),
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
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const ExcludeSemantics(child: MeshMark(size: 160)),
                      const SizedBox(height: 24),
                      const Text('Scan a space', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
                      const SizedBox(height: 8),
                      const Text(
                        'Walk around and let Auto take the photos. Check coverage to see the gaps before you build the model.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Palette.muted, height: 1.4),
                      ),
                      const SizedBox(height: 20),
                      OutlinedButton.icon(
                        onPressed: () => openSampleModel(context),
                        icon: const Icon(Icons.view_in_ar),
                        label: const Text('Try a sample model'),
                      ),
                    ]),
                  ),
                )
              : Builder(builder: (context) {
                  final shown = sortScans(sessions, _sort, _sizes);
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                    itemCount: shown.length + 1 + (_tokenRejected ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (_, k) {
                      if (_tokenRejected && k == 0) return _TokenBanner(onFix: _editSettings);
                      final i = _tokenRejected ? k - 1 : k;
                      return i == 0
                        ? Row(children: [
                            Expanded(
                              child: Text(storageSummary(sessions, _sizes), style: Theme.of(context).textTheme.labelSmall),
                            ),
                            PopupMenuButton<ScanSort>(
                              tooltip: 'Sort scans',
                              icon: const Icon(Icons.sort, color: Palette.muted),
                              initialValue: _sort,
                              onSelected: (v) => setState(() => _sort = v),
                              itemBuilder: (_) => [
                                for (final m in ScanSort.values) PopupMenuItem(value: m, child: Text(m.label)),
                              ],
                            ),
                          ])
                        : _card(shown[i - 1]);
                    },
                  );
                }),
    );
  }
}

class _TokenBanner extends StatelessWidget {
  const _TokenBanner({required this.onFix});
  final VoidCallback onFix;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Palette.warn.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Palette.warn.withValues(alpha: 0.4)),
        ),
        child: Row(children: [
          const Icon(Icons.vpn_key_outlined, color: Palette.warn),
          const SizedBox(width: 12),
          const Expanded(
            child: Text('The server rejected your access token, so progress cannot be updated. Your scans are safe.',
                style: TextStyle(height: 1.35)),
          ),
          TextButton(onPressed: onFix, child: const Text('Fix')),
        ]),
      );
}

class _NoThumb extends StatelessWidget {
  const _NoThumb();
  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: Palette.raised,
        child: Center(child: Icon(Icons.image_outlined, color: Palette.muted)),
      );
}
