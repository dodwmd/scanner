import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:share_plus/share_plus.dart';

import '../capture/guidance.dart';
import '../theme.dart';

/// Orbit/zoom viewer for a reconstructed GLB. Uses model-viewer (bundled JS, served
/// from a local HTTP server inside the app), so it works offline once downloaded.
class ModelPage extends StatelessWidget {
  const ModelPage({super.key, required this.file, required this.title, this.coverage, this.advice, this.note});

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
            IconButton(
              tooltip: 'Share model',
              icon: const Icon(Icons.ios_share),
              onPressed: () => SharePlus.instance.share(
                ShareParams(files: [XFile(file.path, mimeType: 'model/gltf-binary')], text: title),
              ),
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
