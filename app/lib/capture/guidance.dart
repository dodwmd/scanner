import 'orientation.dart';

/// What to tell the user after a coverage check: how bad, and where to go next.
class CoverageAdvice {
  const CoverageAdvice(this.headline, this.detail, {this.done = false});
  final String headline;
  final String detail;

  /// True when the model looks complete enough to build.
  final bool done;
}

const _winds = [
  'north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west',
];

/// The compass directions in which no photo at all has been taken, e.g.
/// ['south', 'south-west']. A direction counts only when its whole 45 degree
/// sector is empty, so a single photo near the edge does not hide a real hole.
List<String> emptyDirections(HeadingCoverage c) {
  final per = c.bins / 8; // bins per compass point
  final out = <String>[];
  for (var w = 0; w < 8; w++) {
    final centre = w * per;
    var empty = true;
    for (var k = 0; k < per.round(); k++) {
      final bin = ((centre - per / 2 + 0.5 + k).floor() % c.bins + c.bins) % c.bins;
      if (c.count(bin) > 0) empty = false;
    }
    if (empty) out.add(_winds[w]);
  }
  return out;
}

String _list(List<String> xs) =>
    xs.length <= 1 ? xs.join() : '${xs.sublist(0, xs.length - 1).join(', ')} and ${xs.last}';

/// A patch of missing coverage located by the server: compass bearing from the middle of the
/// walk, how high it is, and what kind of surface it is.
class GapSpot {
  const GapSpot({required this.bearing, required this.direction, required this.height, required this.surface});
  final int bearing;
  final String direction, height, surface;

  /// "the floor to the east", "the north-west side, high up".
  String get phrase => switch (surface) {
        'floor' => 'the floor to the $direction',
        'ceiling' => 'the ceiling to the $direction',
        _ => 'the $direction side, ${switch (height) { 'high' => 'high up', 'low' => 'low down', _ => 'at mid height' }}',
      };

  static GapSpot? fromJson(Object? j) {
    if (j is! Map || j['bearing'] is! num) return null;
    return GapSpot(
      bearing: (j['bearing'] as num).round() % 360,
      direction: j['direction'] as String? ?? '',
      height: j['height'] as String? ?? 'middle',
      surface: j['surface'] as String? ?? 'wall',
    );
  }
}

/// The server's located gap patches (biggest first), empty when it could not place them.
List<GapSpot> gapSpots(Map<String, dynamic>? coverage) {
  final raw = coverage?['gaps'];
  if (raw is! List) return const [];
  return [for (final g in raw) ?GapSpot.fromJson(g)];
}

/// [coverage] is the server's {good_pct, weak_pct, gap_pct}; [heading] the capture's compass coverage.
CoverageAdvice adviceFor(Map<String, dynamic>? coverage, HeadingCoverage heading) {
  final gap = (coverage?['gap_pct'] as num?)?.toDouble();
  final weak = (coverage?['weak_pct'] as num?)?.toDouble() ?? 0;
  final missing = emptyDirections(heading);
  final where = missing.isEmpty ? '' : ' You have no photos facing ${_list(missing)}.';
  final spots = gapSpots(coverage);
  final target = spots.isEmpty
      ? null
      : 'Biggest gaps: ${_list([for (final g in spots.take(3)) g.phrase])}. Stand in the middle, point the camera '
          'there and take 3 to 5 photos from different spots. Pink dots on the capture ring show the directions.';
  if (gap == null) {
    return CoverageAdvice(
      'Coverage check done',
      'Look for pink areas. Take photos of them from two or three different spots, then check again.$where',
    );
  }
  if (gap < 5 && weak < 15) {
    return const CoverageAdvice(
      'Looks complete',
      'Very few gaps. Go ahead and upload for the full-quality model.',
      done: true,
    );
  }
  if (gap < 15) {
    return CoverageAdvice(
      'A few gaps',
      target ??
          'Walk to the pink areas and take 3 to 5 photos of each from different spots, '
              'moving sideways between shots.$where',
    );
  }
  return CoverageAdvice(
    'Big gaps',
    target ??
        'Large parts are not covered. Walk a slower, wider loop so every surface is seen from at least two '
            'places, then check again.$where',
  );
}

/// One short instruction for what to do next while shooting, from how many photos there are
/// and how much of the compass ring is filled. Null when there is nothing useful to add.
/// Turning on the spot gives no depth, so after a full circle the advice is to move and go again.
String? captureCoach({required int photos, required HeadingCoverage heading, bool checked = false}) {
  final filled = heading.filled, bins = heading.bins;
  if (photos == 0) return 'Stand in a corner facing the far wall. Tap Auto and turn slowly.';
  if (photos < 8) return null; // let the first shots happen
  final nearlyFull = filled >= bins * 5 ~/ 6;
  if (nearlyFull && photos < 30) {
    return 'Full circle. Take a few steps sideways and turn again from the new spot.';
  }
  if (!nearlyFull && filled >= bins ~/ 3) {
    final left = bins - filled;
    return 'Turn toward the empty part of the ring: $left directions to go.';
  }
  if (nearlyFull && !checked) return 'Good start. Tap the grid button to check for gaps before you leave.';
  return null;
}
