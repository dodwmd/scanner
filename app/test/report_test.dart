import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/cloud/report.dart';

ScanReport r(Map<String, int> m) => ScanReport.fromJson({
      'photos': 90, 'blurry': 0, 'used': 90, 'unmatched': 0, 'stray': 0, 'models': 1, ...m,
    })!;

void main() {
  test('all photos used: good, nothing to say', () {
    final x = r({});
    expect(x.isGood, isTrue);
    expect(x.advice, isEmpty);
  });

  test('the real two-model case: 3-photo fragment is explained', () {
    final x = r({'photos': 90, 'blurry': 1, 'used': 86, 'stray': 3, 'models': 2});
    expect(x.isGood, isFalse);
    expect(x.isPoor, isFalse);
    expect(x.advice, contains('3 photos formed a separate piece'));
    expect(x.advice, contains('1 photo was too blurry'));
  });

  test('few photos placed is poor, with matching advice', () {
    final x = r({'photos': 46, 'used': 15, 'unmatched': 16, 'stray': 14, 'models': 3});
    expect(x.isPoor, isTrue);
    expect(x.advice, contains('16 photos could not be matched'));
  });

  test('missing or empty report is ignored', () {
    expect(ScanReport.fromJson(null), isNull);
    expect(ScanReport.fromJson({'photos': 0}), isNull);
  });
}
