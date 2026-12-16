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
}
