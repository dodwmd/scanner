import 'dart:convert';
import 'dart:io';

/// Metadata stored for every captured photo. The reconstruction pipeline can use
/// GPS/heading as weak priors; blurScore lets the server (or user) drop bad frames.
class PhotoMeta {
  PhotoMeta({
    required this.file,
    required this.time,
    this.lat,
    this.lon,
    this.alt,
    this.gpsAccuracy,
    this.heading,
    this.blurScore,
    this.width,
    this.height,
  });

  final String file; // relative to session dir, e.g. images/IMG_0001.jpg
  final DateTime time;
  final double? lat, lon, alt, gpsAccuracy;
  final double? heading; // camera azimuth, degrees clockwise from magnetic north
  final double? blurScore; // Laplacian variance at ~512px; higher = sharper
  final int? width, height;

  Map<String, dynamic> toJson() => {
        'file': file,
        'time': time.toUtc().toIso8601String(),
        'lat': lat,
        'lon': lon,
        'alt': alt,
        'gps_accuracy': gpsAccuracy,
        'heading': heading,
        'blur_score': blurScore,
        'width': width,
        'height': height,
      };

  factory PhotoMeta.fromJson(Map<String, dynamic> j) => PhotoMeta(
        file: j['file'] as String,
        time: DateTime.parse(j['time'] as String),
        lat: (j['lat'] as num?)?.toDouble(),
        lon: (j['lon'] as num?)?.toDouble(),
        alt: (j['alt'] as num?)?.toDouble(),
        gpsAccuracy: (j['gps_accuracy'] as num?)?.toDouble(),
        heading: (j['heading'] as num?)?.toDouble(),
        blurScore: (j['blur_score'] as num?)?.toDouble(),
        width: j['width'] as int?,
        height: j['height'] as int?,
      );
}

/// Result of the last coverage check, so the capture screen can say how far along the scan is.
class CoverageCheck {
  CoverageCheck({required this.time, required this.photos, this.gapPct, this.weakPct, this.gapBearings = const []});
  final DateTime time;
  final int photos; // how many photos the scan had when it was checked
  final double? gapPct, weakPct;

  /// Compass bearings (degrees) of the biggest gap patches, when the server could place them.
  final List<int> gapBearings;

  Map<String, dynamic> toJson() => {
        'time': time.toUtc().toIso8601String(),
        'photos': photos,
        'gap_pct': gapPct,
        'weak_pct': weakPct,
        if (gapBearings.isNotEmpty) 'gap_bearings': gapBearings,
      };

  factory CoverageCheck.fromJson(Map<String, dynamic> j) => CoverageCheck(
        time: DateTime.parse(j['time'] as String),
        photos: j['photos'] as int,
        gapPct: (j['gap_pct'] as num?)?.toDouble(),
        weakPct: (j['weak_pct'] as num?)?.toDouble(),
        gapBearings: [for (final b in (j['gap_bearings'] as List?) ?? const []) (b as num).round()],
      );
}

/// One scan = one directory: images/ plus session.json.
class CaptureSession {
  CaptureSession({required this.dir, required this.name, DateTime? created, List<PhotoMeta>? photos, this.jobId, this.lastCheck, this.uploadedPhotos})
      : created = created ?? DateTime.now(),
        photos = photos ?? [];

  final Directory dir;
  String name;
  final DateTime created;
  final List<PhotoMeta> photos;
  String? jobId; // reconstruction job on the server, once uploaded
  CoverageCheck? lastCheck;

  /// How many photos the last upload contained (null for scans uploaded by older versions).
  int? uploadedPhotos;

  /// Photos taken since the last upload, i.e. what a rebuild would add.
  int get newSinceUpload => uploadedPhotos == null ? 0 : (photos.length - uploadedPhotos!).clamp(0, 1 << 30);

  Directory get imagesDir => Directory('${dir.path}/images');
  File get _jsonFile => File('${dir.path}/session.json');

  static Future<CaptureSession> create(Directory root, {String? name}) async {
    final now = DateTime.now();
    final id = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final s = CaptureSession(dir: Directory('${root.path}/$id'), name: name ?? 'Scan $id', created: now);
    await s.imagesDir.create(recursive: true);
    await s.save();
    return s;
  }

  /// Next sequential filename, e.g. IMG_0007.jpg (sorted order == capture order,
  /// which the pipeline's sequential matcher relies on).
  String nextFileName() => 'IMG_${(photos.length + 1).toString().padLeft(4, '0')}.jpg';

  /// Written to a temp file and renamed, so a crash or a full disk mid-write
  /// can never leave a half-written session.json that hides the photos.
  /// The session.json the server gets: what reconstruction reads (photos, headings, sharpness) and
  /// nothing about the phone-side bookkeeping, so it only changes when the photos do.
  String uploadJson() => const JsonEncoder.withIndent(' ').convert({
        'version': 1,
        'name': name,
        'created': created.toUtc().toIso8601String(),
        'photos': photos.map((p) => p.toJson()).toList(),
      });

  Future<void> save() async {
    final tmp = File('${_jsonFile.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent(' ').convert({
        'version': 1,
        'name': name,
        'created': created.toUtc().toIso8601String(),
        if (jobId != null) 'job_id': jobId,
        if (uploadedPhotos != null) 'uploaded_photos': uploadedPhotos,
        if (lastCheck != null) 'coverage_check': lastCheck!.toJson(),
        'photos': photos.map((p) => p.toJson()).toList(),
      }),
      flush: true,
    );
    await tmp.rename(_jsonFile.path);
  }

  /// Loads a scan. If session.json is missing or unreadable but the photos are
  /// still there, rebuilds the scan from the image files (the per-photo notes
  /// such as compass heading are lost, the photos are not).
  static Future<CaptureSession?> load(Directory dir) async {
    final f = File('${dir.path}/session.json');
    try {
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        return CaptureSession(
          dir: dir,
          name: j['name'] as String,
          created: DateTime.parse(j['created'] as String),
          jobId: j['job_id'] as String?,
          uploadedPhotos: (j['uploaded_photos'] as num?)?.toInt(),
          lastCheck: j['coverage_check'] == null
              ? null
              : CoverageCheck.fromJson(j['coverage_check'] as Map<String, dynamic>),
          photos: (j['photos'] as List).map((e) => PhotoMeta.fromJson(e as Map<String, dynamic>)).toList(),
        );
      }
    } on Object {
      // fall through to recovery
    }
    return _recover(dir);
  }

  static Future<CaptureSession?> _recover(Directory dir) async {
    final images = Directory('${dir.path}/images');
    if (!await images.exists()) return null;
    final files = [
      await for (final e in images.list())
        if (e is File && RegExp(r'\.jpe?g$', caseSensitive: false).hasMatch(e.path)) e,
    ]..sort((a, b) => a.path.compareTo(b.path));
    if (files.isEmpty) return null;
    final s = CaptureSession(
      dir: dir,
      name: 'Recovered scan',
      created: (await files.first.stat()).modified,
      photos: [
        for (final f in files)
          PhotoMeta(file: 'images/${f.uri.pathSegments.last}', time: (await f.stat()).modified),
      ],
    );
    await s.save(); // so the next launch finds a good file
    return s;
  }

  static Future<List<CaptureSession>> listAll(Directory root) async {
    if (!await root.exists()) return [];
    final out = <CaptureSession>[];
    await for (final e in root.list()) {
      if (e is Directory) {
        final s = await load(e);
        if (s != null) out.add(s);
      }
    }
    out.sort((a, b) => b.created.compareTo(a.created));
    return out;
  }
}
