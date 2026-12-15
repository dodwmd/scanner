import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:share_plus/share_plus.dart';

/// Orbit/zoom viewer for a reconstructed GLB. Uses model-viewer (bundled JS, served
/// from a local HTTP server inside the app), so it works offline once downloaded.
class ModelPage extends StatelessWidget {
  const ModelPage({super.key, required this.file, required this.title});

  final File file;
  final String title;

  /// COLMAP/OpenMVS output is y-down; roll 180° about X so the scene stands upright.
  static const orientation = '180deg 0deg 0deg';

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
        body: ModelViewer(
          src: Uri.file(file.path).toString(),
          alt: title,
          orientation: orientation,
          cameraControls: true,
          autoRotate: false,
          backgroundColor: const Color(0xFF1B1F1E),
          interactionPrompt: InteractionPrompt.none,
        ),
      );
}
