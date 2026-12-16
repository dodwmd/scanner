import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../capture/guidance.dart';
import '../cloud/report.dart';
import '../theme.dart';

/// Orbit/zoom viewer for a reconstructed GLB. Uses model-viewer (bundled JS, served
/// from a local HTTP server inside the app), so it works offline once downloaded.
class ModelPage extends StatelessWidget {
  const ModelPage({
    super.key,
    required this.file,
    required this.title,
    this.coverage,
    this.advice,
    this.note,
    this.report,
    this.loadFull,
    this.loadObj,
  });

  /// Fetches the OBJ + textures zip (for Blender, MeshLab and similar), when the server has one.
  final Future<File> Function()? loadObj;

  /// Which photos made it into the model (shown when something is worth knowing).
  final ScanReport? report;

  /// Fetches the full-quality model for sharing, when [file] is the lighter viewing copy.
  final Future<File> Function()? loadFull;

  final File file;
  final String title;

  /// Set for a coverage check: {good_pct, weak_pct, gap_pct}. Shows a legend.
  final Map<String, dynamic>? coverage;

  /// What to do next, shown under the numbers of a coverage check.
  final CoverageAdvice? advice;

  /// Optional line shown over the model (used to say the sample is not a real scan).
  final String? note;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            if (report != null)
              IconButton(
                tooltip: 'Scan report',
                icon: const Icon(Icons.fact_check_outlined),
                onPressed: () => _showReport(context, report!),
              ),
            if (loadObj == null)
              IconButton(
                tooltip: 'Share model',
                icon: const Icon(Icons.ios_share),
                onPressed: () => _share(context),
              )
            else
              PopupMenuButton<bool>(
                tooltip: 'Share model',
                icon: const Icon(Icons.ios_share),
                onSelected: (obj) => obj ? _shareObj(context) : _share(context),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: false, child: Text('Share 3D model (GLB)')),
                  PopupMenuItem(value: true, child: Text('Share for desktop apps (OBJ zip)')),
                ],
              ),
          ],
        ),
        body: Stack(
          children: [
            ModelViewer(
              src: Uri.file(file.path).toString(),
              alt: title,
              cameraControls: true,
              cameraOrbit: '-30deg 68deg 85%',
              autoRotate: false,
              backgroundColor: Palette.bg,
              interactionPrompt: InteractionPrompt.none,
            ),
            if (coverage != null)
              Positioned(left: 12, right: 12, bottom: 12, child: _Legend(coverage!, advice)),
            if (report != null && !report!.isGood && coverage == null && note == null)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: _ReportBanner(report!, onTap: () => _showReport(context, report!)),
              ),
            if (note != null)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xE6101316),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Palette.hairline),
                  ),
                  child: Text(note!, style: const TextStyle(color: Palette.muted, fontSize: 13.5, height: 1.4)),
                ),
              ),
          ],
        ),
      );

  Future<void> _share(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    var f = file;
    if (loadFull != null) {
      messenger.showSnackBar(const SnackBar(content: Text('Preparing the full-quality model…')));
      try {
        f = await loadFull!();
      } catch (_) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(const SnackBar(content: Text('Could not get the full model. Check your connection.')));
        return;
      }
      messenger.hideCurrentSnackBar();
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'model/gltf-binary')], text: title));
  }

  Future<void> _shareObj(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('Preparing the OBJ package…')));
    try {
      final f = await loadObj!();
      messenger.hideCurrentSnackBar();
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/zip')], text: title));
    } catch (_) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(const SnackBar(content: Text('Could not get the OBJ package. Check your connection.')));
    }
  }

  static void _showReport(BuildContext context, ScanReport r) => showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(r.headline),
          content: Text(r.advice.isEmpty ? 'Every photo went into the model.' : r.advice),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
}

class _ReportBanner extends StatelessWidget {
  const _ReportBanner(this.r, {required this.onTap});
  final ScanReport r;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '${r.headline}. Tap for details.',
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xE6101316),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Palette.hairline),
            ),
            child: Row(children: [
              Icon(Icons.info_outline, color: r.isPoor ? Palette.gap : Palette.warn),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(r.headline, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(
                    r.advice,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35),
                  ),
                ]),
              ),
            ]),
          ),
        ),
      );
}

class _Legend extends StatelessWidget {
  const _Legend(this.c, this.advice);
  final Map<String, dynamic> c;
  final CoverageAdvice? advice;

  @override
  Widget build(BuildContext context) {
    String pct(String k) => '${(c[k] as num?)?.round() ?? '?'}%';
    Widget stat(Color color, String label, String v) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(color: Palette.muted, fontSize: 12)),
            ]),
            const SizedBox(height: 2),
            Text(v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()])),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xE6101316),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Palette.hairline),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          stat(Palette.accent, 'Covered', pct('good_pct')),
          stat(Palette.warn, 'Weak', pct('weak_pct')),
          stat(Palette.gap, 'Gaps', pct('gap_pct')),
        ]),
        const SizedBox(height: 10),
        if (advice != null) ...[
          Text(advice!.headline,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: advice!.done ? Palette.accent : Palette.text,
              )),
          const SizedBox(height: 2),
        ],
        Text(
          advice?.detail ??
              'Pink marks holes and surfaces with too few angles. Take photos of them from different spots, then check again.',
          style: const TextStyle(color: Palette.muted, fontSize: 12.5, height: 1.35),
        ),
      ]),
    );
  }
}
