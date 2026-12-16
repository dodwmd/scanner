import 'dart:io';

import 'package:flutter/services.dart';

/// Writes a smaller copy of the JPEG at [src] to [dst]; returns false if it could not.
typedef PhotoShrinker = Future<bool> Function(File src, String dst, int maxEdge);

/// Longest-edge size for the coverage check. The server looks at 640 px features, so 1024 keeps margin.
const checkPhotoEdge = 1024;

const _channel = MethodChannel('app.meshwalk/photo');

/// Decodes at reduced size and re-encodes in Kotlin (see MainActivity), off the UI thread.
Future<bool> nativeShrink(File src, String dst, int maxEdge) async {
  try {
    final ok = await _channel.invokeMethod<bool>('shrink', {'src': src.path, 'dst': dst, 'maxEdge': maxEdge});
    return ok == true && await File(dst).exists() && await File(dst).length() > 0;
  } catch (_) {
    return false;
  }
}

/// Builds a temporary copy of the session (session.json + shrunk images) in [into] and returns
/// the number of photos that could not be shrunk (those are copied unchanged). Never touches the originals.
Future<int> shrinkSessionTo(
  String sessionDir,
  String into, {
  int maxEdge = checkPhotoEdge,
  PhotoShrinker shrink = nativeShrink,
  int parallel = 4,
  void Function(int done, int total)? onProgress,
}) async {
  final out = Directory('$into/images')..createSync(recursive: true);
  final json = File('$sessionDir/session.json');
  if (json.existsSync()) json.copySync('$into/session.json');
  final imgs = Directory('$sessionDir/images');
  final files = imgs.existsSync()
      ? (imgs.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.jpg')).toList()
        ..sort((a, b) => a.path.compareTo(b.path)))
      : <File>[];
  var next = 0, done = 0, fallbacks = 0;
  Future<void> worker() async {
    while (next < files.length) {
      final f = files[next++];
      final dst = '${out.path}/${f.uri.pathSegments.last}';
      if (!await shrink(f, dst, maxEdge)) {
        f.copySync(dst);
        fallbacks++;
      }
      onProgress?.call(++done, files.length);
    }
  }

  await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
  return fallbacks;
}
