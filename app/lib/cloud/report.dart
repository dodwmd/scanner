/// What happened to the user's photos during reconstruction, in plain words.
class ScanReport {
  const ScanReport({
    required this.photos,
    required this.blurry,
    required this.used,
    required this.unmatched,
    required this.stray,
    required this.models,
  });

  /// Photos sent / dropped as blurry / placed in the model / left out because they
  /// did not overlap enough / left out because they formed a separate piece.
  final int photos, blurry, used, unmatched, stray, models;

  static ScanReport? fromJson(Object? j) {
    if (j is! Map) return null;
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    final photos = n('photos');
    if (photos <= 0) return null;
    return ScanReport(
      photos: photos,
      blurry: n('blurry'),
      used: n('used'),
      unmatched: n('unmatched'),
      stray: n('stray'),
      models: n('models'),
    );
  }

  double get usedFraction => photos == 0 ? 0 : used / photos;

  /// Everything went in (or nearly): nothing worth interrupting the user for.
  bool get isGood => usedFraction >= 0.9 && stray < 3;

  bool get isPoor => usedFraction < 0.6;

  String get headline => 'Used $used of $photos photos';

  /// Plain-language explanation and what to do next time. Empty when all is well.
  String get advice {
    final parts = <String>[];
    if (stray > 0 && models > 1) {
      parts.add(
        '${_photos(stray)} formed a separate piece that could not be joined to the rest, so '
        '${stray == 1 ? 'it was' : 'they were'} left out. '
        'Keep each photo overlapping the last one, and walk a continuous loop.',
      );
    }
    if (unmatched > 0) {
      parts.add(
        '${_photos(unmatched)} could not be matched to the others. '
        'Plain walls, windows and mirrors are hard; include furniture or edges in each shot.',
      );
    }
    if (blurry > 0) {
      parts.add('${_photos(blurry)} ${blurry == 1 ? 'was' : 'were'} too blurry. Hold still for each photo.');
    }
    return parts.join(' ');
  }

  static String _photos(int n) => n == 1 ? '1 photo' : '$n photos';
}
