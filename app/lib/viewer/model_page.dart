import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:share_plus/share_plus.dart';

/// Orbit/zoom viewer for a reconstructed GLB. Uses model-viewer (bundled JS, served
/// from a local HTTP server inside the app), so it works offline once downloaded.
class ModelPage extends StatelessWidget {
  const ModelPage({super.key, required this.file, required this.title, this.coverage});

  final File file;
  final String title;

  /// Set for a coverage check: {good_pct, weak_pct, gap_pct}. Shows a legend.
  final Map<String, dynamic>? coverage;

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
              autoRotate: false,
              backgroundColor: const Color(0xFF1B1F1E),
              interactionPrompt: InteractionPrompt.none,
            ),
            if (coverage != null)
              Positioned(left: 12, right: 12, bottom: 12, child: _Legend(coverage!)),
          ],
        ),
      );
}

class _Legend extends StatelessWidget {
  const _Legend(this.c);
  final Map<String, dynamic> c;

  @override
  Widget build(BuildContext context) {
    String pct(String k) => '${(c[k] as num?)?.round() ?? '?'}%';
    return Card(
      color: Colors.black87,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          'Good ${pct('good_pct')} · weak ${pct('weak_pct')} · gaps ${pct('gap_pct')}\n'
          'Pink = holes or too few angles. Go there and take more photos '
          'from different spots, then check again.',
          style: const TextStyle(color: Colors.white),
        ),
      ),
    );
  }
}
