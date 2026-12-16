import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'capture/session.dart';

const _mb = 1024 * 1024;

/// Free space left on the phone, from the "Available" column of `df -k` (null if it cannot be read).
int? parseDfFreeBytes(String output) {
  final lines = output.trim().split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (lines.length < 2) return null;
  // The data line can wrap after a long device name; take all fields after the header.
  final f = lines.skip(1).join(' ').trim().split(RegExp(r'\s+'));
  if (f.length < 4) return null;
  final kb = int.tryParse(f[3]);
  return kb == null ? null : kb * 1024;
}

Future<int?> freeBytes(String path) async {
  try {
    final r = await Process.run('df', ['-k', path]);
    return r.exitCode == 0 ? parseDfFreeBytes(r.stdout as String) : null;
  } catch (_) {
    return null; // never block the user because we could not measure
  }
}

enum SpaceLevel { ok, low, critical }

/// critical: stop taking photos (a photo is 3 to 8 MB and a failed write must never lose earlier ones).
SpaceLevel spaceLevel(int? free) {
  if (free == null) return SpaceLevel.ok;
  if (free < 150 * _mb) return SpaceLevel.critical;
  if (free < 500 * _mb) return SpaceLevel.low;
  return SpaceLevel.ok;
}

/// Room needed to build the upload zip next to the photos (stored, not compressed) plus slack.
int exportNeedBytes(int photoBytes) => (photoBytes * 1.05).ceil() + 30 * _mb;

String formatBytes(int b) {
  if (b >= 1024 * _mb) return '${(b / (1024 * _mb)).toStringAsFixed(1)} GB';
  if (b >= _mb) return '${(b / _mb).round()} MB';
  return '${(b / 1024).round()} KB';
}

Future<int> sessionBytes(CaptureSession s) async {
  var total = 0;
  final dir = s.imagesDir;
  if (!await dir.exists()) return 0;
  await for (final e in dir.list()) {
    if (e is File) total += await e.length();
  }
  return total;
}

/// Export zips are throwaway copies of the photos; remove them so they do not double the disk use.
Future<void> purgeExports() async {
  try {
    final base = await getExternalStorageDirectory() ?? await getTemporaryDirectory();
    final dir = Directory('${base.path}/exports');
    if (!await dir.exists()) return;
    await for (final e in dir.list()) {
      if (e is File && e.path.endsWith('.zip')) await e.delete();
    }
  } catch (_) {}
}
