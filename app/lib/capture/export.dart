import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'session.dart';

/// Zip layout (what pipeline/reconstruct.py accepts as input on the command line):
///   session.json
///   images/IMG_0001.jpg ...
/// JPEGs are already compressed, so entries are stored, not deflated (fast, same size).
void zipSessionTo(String sessionDir, String zipPath) {
  final enc = ZipFileEncoder();
  enc.create(zipPath, level: ZipFileEncoder.store);
  try {
    final json = File('$sessionDir/session.json');
    if (json.existsSync()) enc.addFileSync(json, 'session.json', ZipFileEncoder.store);
    final imgs = Directory('$sessionDir/images');
    if (imgs.existsSync()) {
      final files = imgs.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.jpg')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        enc.addFileSync(f, 'images/${f.uri.pathSegments.last}', ZipFileEncoder.store);
      }
    }
  } finally {
    enc.closeSync();
  }
}

/// Builds the zip in the app's external files dir (adb-pullable at
/// `/sdcard/Android/data/<package>/files/exports/`) and returns it for sharing. This is the
/// "Export zip" feature for desktop tools; uploads to the server do not use it.
Future<File> exportSessionZip(CaptureSession s) async {
  final base = await getExternalStorageDirectory() ?? await getTemporaryDirectory();
  final out = Directory('${base.path}/exports');
  await out.create(recursive: true);
  final safe = s.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  final path = '${out.path}/$safe.zip';
  await compute((List<String> a) => zipSessionTo(a[0], a[1]), [s.dir.path, path]);
  return File(path);
}
