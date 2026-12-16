import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/guidance.dart';
import 'package:scanner_app/capture/orientation.dart';

HeadingCoverage covering(Iterable<double> degs) {
  final c = HeadingCoverage();
  for (final d in degs) {
    c.add(d);
  }
  return c;
}

void main() {
  group('emptyDirections', () {
    test('nothing photographed: all eight', () => expect(emptyDirections(HeadingCoverage()).length, 8));
    test('full circle: none', () {
      expect(emptyDirections(covering([for (var d = 0.0; d < 360; d += 15) d])), isEmpty);
    });
    test('missing the southern half', () {
      final c = covering([for (var d = 0.0; d < 360; d += 15) if (d < 100 || d > 260) d]);
      expect(emptyDirections(c), ['south-east', 'south', 'south-west']);
    });
    test('one photo in a sector is enough to keep it off the list', () {
      final c = covering([for (var d = 0.0; d < 360; d += 15) if (d < 150 || d > 210) d, 182]);
      expect(emptyDirections(c), isNot(contains('south')));
    });
    test('north wraps around 0/360', () {
      final c = covering([for (var d = 30.0; d < 330; d += 15) d]);
      expect(emptyDirections(c), ['north']);
    });
  });

  group('adviceFor', () {
    final full = covering([for (var d = 0.0; d < 360; d += 15) d]);
    test('tiny gaps: done', () {
      final a = adviceFor({'good_pct': 90, 'weak_pct': 6, 'gap_pct': 3}, full);
      expect(a.done, isTrue);
    });
    test('some gaps: guidance and directions', () {
      final c = covering([for (var d = 0.0; d < 360; d += 15) if (d < 100 || d > 260) d]);
      final a = adviceFor({'weak_pct': 12, 'gap_pct': 8}, c);
      expect(a.done, isFalse);
      expect(a.headline, 'A few gaps');
      expect(a.detail, contains('no photos facing south-east, south and south-west'));
    });
    test('large gaps', () {
      expect(adviceFor({'weak_pct': 20, 'gap_pct': 30}, full).headline, 'Big gaps');
    });
    test('missing numbers still produce usable advice', () {
      expect(adviceFor(null, full).detail, contains('pink'));
    });
  });

  group('located gaps', () {
    final full = covering([for (var d = 0.0; d < 360; d += 15) d]);
    final cov = {
      'weak_pct': 12,
      'gap_pct': 9,
      'gaps': [
        {'bearing': 74, 'direction': 'east', 'height': 'low', 'surface': 'floor', 'share': 6.0},
        {'bearing': 337, 'direction': 'north-west', 'height': 'high', 'surface': 'wall', 'share': 2.0},
        {'bearing': 200, 'direction': 'south', 'height': 'middle', 'surface': 'wall', 'share': 1.0},
      ],
    };
    test('advice names where to point the camera', () {
      final a = adviceFor(cov, full);
      expect(a.detail, contains('the floor to the east'));
      expect(a.detail, contains('the north-west side, high up'));
      expect(a.detail, contains('the south side, at mid height'));
      expect(a.detail, contains('Pink dots'));
    });
    test('spots parse; junk and missing lists are ignored', () {
      expect(gapSpots(cov).map((g) => g.bearing), [74, 337, 200]);
      expect(gapSpots({'gaps': [1, 'x', {'bearing': 'n'}]}), isEmpty);
      expect(gapSpots(null), isEmpty);
      expect(gapSpots({'gaps': null}), isEmpty);
    });
    test('without located gaps the generic advice remains', () {
      expect(adviceFor({'weak_pct': 12, 'gap_pct': 9}, full).detail, contains('Walk to the pink areas'));
    });
  });

  group('captureCoach', () {
    final full = covering([for (var d = 0.0; d < 360; d += 15) d]);
    final half = covering([for (var d = 0.0; d < 180; d += 15) d]);
    test('first shot: where to stand', () {
      expect(captureCoach(photos: 0, heading: HeadingCoverage()), contains('corner'));
    });
    test('quiet while the first photos happen', () {
      expect(captureCoach(photos: 5, heading: half), isNull);
    });
    test('half a circle: turn toward the empty part', () {
      expect(captureCoach(photos: 14, heading: half), contains('12 directions'));
    });
    test('full circle but few photos: move and go again', () {
      expect(captureCoach(photos: 24, heading: full), contains('steps sideways'));
    });
    test('plenty of photos: suggest the check, once', () {
      expect(captureCoach(photos: 45, heading: full), contains('grid button'));
      expect(captureCoach(photos: 45, heading: full, checked: true), isNull);
    });
  });
}
