import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'capture/capture_page.dart';
import 'capture/export.dart';
import 'capture/session.dart';

void main() => runApp(const ScannerApp());

class ScannerApp extends StatelessWidget {
  const ScannerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Scanner',
        theme: ThemeData(colorSchemeSeed: const Color(0xFF2E6B5E), useMaterial3: true),
        home: const ScansPage(),
      );
}

Future<Directory> sessionsRoot() async {
  final base = await getApplicationDocumentsDirectory();
  return Directory('${base.path}/sessions');
}

class ScansPage extends StatefulWidget {
  const ScansPage({super.key});

  @override
  State<ScansPage> createState() => _ScansPageState();
}

class _ScansPageState extends State<ScansPage> {
  List<CaptureSession>? _sessions;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final s = await CaptureSession.listAll(await sessionsRoot());
    if (mounted) setState(() => _sessions = s);
  }

  Future<void> _newScan() async {
    final s = await CaptureSession.create(await sessionsRoot());
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CapturePage(session: s)));
    _reload();
  }

  Future<void> _export(CaptureSession s) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('Preparing zip…')));
    try {
      final f = await exportSessionZip(s);
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: s.name));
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
        content: Text('${s.photos.length} photos will be removed from this phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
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
      appBar: AppBar(title: const Text('Scans')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newScan,
        icon: const Icon(Icons.photo_camera),
        label: const Text('New scan'),
      ),
      body: sessions == null
          ? const Center(child: CircularProgressIndicator())
          : sessions.isEmpty
              ? const Center(child: Text('No scans yet.\nTap "New scan" and walk around the space.', textAlign: TextAlign.center))
              : ListView.separated(
                  itemCount: sessions.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final s = sessions[i];
                    final blurry = s.photos.where((p) => (p.blurScore ?? 999) < 60).length;
                    return ListTile(
                      title: Text(s.name),
                      subtitle: Text('${s.photos.length} photos${blurry > 0 ? ' · $blurry possibly blurry' : ''}'),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(tooltip: 'Export zip', icon: const Icon(Icons.ios_share), onPressed: s.photos.isEmpty ? null : () => _export(s)),
                        IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(s)),
                      ]),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CapturePage(session: s)));
                        _reload();
                      },
                    );
                  },
                ),
    );
  }
}
