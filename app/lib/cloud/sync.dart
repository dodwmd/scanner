import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../capture/session.dart';

/// One file the server should hold for a scan: its name inside the scan, size, hash and a way to
/// read its bytes from any offset (so an interrupted upload continues where it stopped).
class SyncFile {
  SyncFile({required this.name, required this.size, required this.sha256, required this.open});

  /// "images/IMG_0001.jpg" or "session.json".
  final String name;
  final int size;
  final String sha256;
  final Stream<List<int>> Function(int offset) open;

  bool get isPhoto => name.startsWith('images/');

  Map<String, dynamic> toJson() => {'name': name, 'size': size, 'sha256': sha256};

  /// The photos and session.json of a scan on the phone; [bytes] are held in memory (the session note).
  factory SyncFile.bytes(String name, List<int> bytes) => SyncFile(
    name: name,
    size: bytes.length,
    sha256: sha256Of(bytes),
    open: (offset) => Stream.value(offset == 0 ? bytes : bytes.sublist(offset)),
  );
}

String sha256Of(List<int> bytes) => sha256.convert(bytes).toString();

/// The body of the manifest request: every file the server should end up with.
String manifestJson(List<SyncFile> files) => jsonEncode({'files': [for (final f in files) f.toJson()]});

/// The server's answer to a manifest: what it still lacks.
class SyncPlan {
  const SyncPlan({
    required this.id,
    required this.missing,
    required this.total,
    required this.bytesMissing,
    this.partial = const {},
  });

  final String id;
  final List<String> missing;
  final int total, bytesMissing;

  /// Bytes of a half-received file the server already holds: sending continues from there.
  final Map<String, int> partial;

  factory SyncPlan.fromJson(Map<String, dynamic> j) => SyncPlan(
    id: j['id'] as String,
    missing: [for (final n in (j['missing'] as List)) n as String],
    total: (j['total'] as num).toInt(),
    bytesMissing: (j['bytes_missing'] as num).toInt(),
    partial: {
      for (final e in ((j['partial'] as Map?) ?? const {}).entries) e.key as String: (e.value as num).toInt(),
    },
  );

  /// Files to send, in a stable order: the small session note first, then photos in capture order.
  List<SyncFile> toSend(List<SyncFile> all) {
    final want = missing.toSet();
    return [
      for (final f in all)
        if (want.contains(f.name)) f,
    ]..sort((a, b) => a.isPhoto == b.isPhoto ? a.name.compareTo(b.name) : (a.isPhoto ? 1 : -1));
  }
}

/// Progress of a sync as the app shows it: photos and bytes on the server out of the whole scan.
class SyncProgress {
  const SyncProgress({this.photosDone = 0, this.photosTotal = 0, this.bytesDone = 0, this.bytesTotal = 0, this.checking = false});

  /// Hashing photos before anything is sent.
  final bool checking;
  final int photosDone, photosTotal, bytesDone, bytesTotal;

  double get fraction => bytesTotal == 0 ? 0 : (bytesDone / bytesTotal).clamp(0.0, 1.0);
}

/// Photos and bytes already on the server (everything not in [missing]) plus what has been sent since.
SyncProgress progressFor(List<SyncFile> all, Set<String> missing, {int sentPhotos = 0, int sentBytes = 0}) {
  var photos = 0, havePhotos = 0, haveBytes = 0, total = 0;
  for (final f in all) {
    total += f.size;
    final have = !missing.contains(f.name);
    if (have) haveBytes += f.size;
    if (f.isPhoto) {
      photos++;
      if (have) havePhotos++;
    }
  }
  return SyncProgress(
    photosDone: (havePhotos + sentPhotos).clamp(0, photos),
    photosTotal: photos,
    bytesDone: (haveBytes + sentBytes).clamp(0, total),
    bytesTotal: total,
  );
}

/// Remembers file hashes so a scan is hashed once: a photo never changes after it is taken, and the
/// cache is keyed by size and modified time anyway, so an edited file is hashed again.
class HashCache {
  HashCache(this.file, [Map<String, dynamic>? entries]) : _entries = entries ?? {};

  final File file;
  final Map<String, dynamic> _entries;
  bool _dirty = false;

  static Future<HashCache> load(File f) async {
    try {
      return HashCache(f, Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
    } catch (_) {
      return HashCache(f);
    }
  }

  String? lookup(String name, int size, int mtimeMs) {
    final e = _entries[name];
    if (e is Map && e['size'] == size && e['mtime'] == mtimeMs && e['sha'] is String) return e['sha'] as String;
    return null;
  }

  void store(String name, int size, int mtimeMs, String sha) {
    _entries[name] = {'size': size, 'mtime': mtimeMs, 'sha': sha};
    _dirty = true;
  }

  Future<void> save() async {
    if (!_dirty) return;
    try {
      await file.writeAsString(jsonEncode(_entries), flush: true);
      _dirty = false;
    } catch (_) {
      // a cache that cannot be written only costs time next time
    }
  }
}

/// SHA-256 of a file, computed off the UI thread.
Future<String> sha256OfFile(String path) => Isolate.run(() async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
});

/// Every file of a scan folder as sync entries: the photos in `images/` (hashes cached in
/// [cache]) plus [sessionJson] as session.json. [onHashed] reports (done, total) while hashing.
Future<List<SyncFile>> scanFiles(
  Directory scanDir,
  String sessionJson, {
  HashCache? cache,
  void Function(int done, int total)? onHashed,
}) async {
  final imgs = Directory('${scanDir.path}/images');
  final photos = imgs.existsSync()
      ? (imgs.listSync().whereType<File>().where((f) => RegExp(r'\.jpe?g$', caseSensitive: false).hasMatch(f.path)).toList()
        ..sort((a, b) => a.path.compareTo(b.path)))
      : <File>[];
  final out = <SyncFile>[SyncFile.bytes('session.json', utf8.encode(sessionJson))];
  var done = 0;
  for (final f in photos) {
    final base = f.uri.pathSegments.last;
    final name = 'images/$base';
    final stat = await f.stat();
    final mtime = stat.modified.millisecondsSinceEpoch;
    var sha = cache?.lookup(name, stat.size, mtime);
    if (sha == null) {
      sha = await sha256OfFile(f.path);
      cache?.store(name, stat.size, mtime, sha);
    }
    out.add(SyncFile(name: name, size: stat.size, sha256: sha, open: (offset) => f.openRead(offset)));
    onHashed?.call(++done, photos.length);
  }
  await cache?.save();
  return out;
}

/// What the app syncs for a scan: its photos plus the upload copy of session.json.
Future<List<SyncFile>> sessionFiles(CaptureSession s, {void Function(int, int)? onHashed}) async =>
    scanFiles(s.dir, s.uploadJson(), cache: await HashCache.load(File('${s.dir.path}/hashes.json')), onHashed: onHashed);
