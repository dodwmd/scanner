import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'model_page.dart';

const sampleAsset = 'assets/sample/sample_room.glb';

/// Copies the bundled sample out of the asset bundle (the viewer needs a file).
Future<File> sampleModelFile(Directory dir) async {
  final f = File('${dir.path}/sample_room.glb');
  final data = await rootBundle.load(sampleAsset);
  if (!await f.exists() || await f.length() != data.lengthInBytes) {
    await dir.create(recursive: true);
    await f.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
  }
  return f;
}

/// Opens the bundled sample room in the 3D viewer; works offline, needs no server.
Future<void> openSampleModel(BuildContext context) async {
  final dir = Directory('${(await getApplicationSupportDirectory()).path}/sample');
  final f = await sampleModelFile(dir);
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ModelPage(
        file: f,
        title: 'Sample room',
        trueScale: true,
        note: 'A made-up sample, not a real scan. Drag to turn it, pinch to zoom. '
            'Your own scans open in this same viewer once the model is ready.',
      ),
    ),
  );
}
