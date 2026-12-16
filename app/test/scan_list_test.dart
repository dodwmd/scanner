import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/session.dart';
import 'package:scanner_app/scan_list.dart';

CaptureSession scan(String name, int day, {int photos = 0}) => CaptureSession(
      dir: Directory('/x/$name'),
      name: name,
      created: DateTime.utc(2026, 1, day),
      photos: [for (var i = 0; i < photos; i++) PhotoMeta(file: 'images/$i.jpg', time: DateTime.utc(2026))],
    );

void main() {
  final a = scan('kitchen', 1), b = scan('Attic', 3), c = scan('garage', 2);
  final sizes = {'/x/kitchen': 900, '/x/Attic': 100, '/x/garage': 5000};

  test('sorts by date, name (case-insensitive) and size', () {
    List<String> names(ScanSort m) => [for (final s in sortScans([a, b, c], m, sizes)) s.name];
    expect(names(ScanSort.newest), ['Attic', 'garage', 'kitchen']);
    expect(names(ScanSort.oldest), ['kitchen', 'garage', 'Attic']);
    expect(names(ScanSort.name), ['Attic', 'garage', 'kitchen']);
    expect(names(ScanSort.largest), ['garage', 'kitchen', 'Attic']);
  });

  test('sorting does not change the original list', () {
    final list = [a, b, c];
    sortScans(list, ScanSort.name, sizes);
    expect(list.first, a);
  });

  test('storage summary', () {
    expect(storageSummary([scan('a', 1, photos: 3)], {'/x/a': 2048}), '1 scan, 3 photos, 2 KB on this phone');
    expect(storageSummary([a, b], {}), '2 scans, 0 photos on this phone');
  });

  test('names are cleaned and limited', () {
    expect(cleanScanName('  Living   room  '), 'Living room');
    expect(cleanScanName('   '), isNull);
    expect(cleanScanName('x' * 100)!.length, 60);
  });

  test('newSinceUpload counts only photos added after the last upload', () {
    final s = scan('s', 1, photos: 10);
    expect(s.newSinceUpload, 0); // uploaded by an older version: no claim
    s.uploadedPhotos = 6;
    expect(s.newSinceUpload, 4);
    s.uploadedPhotos = 12;
    expect(s.newSinceUpload, 0);
  });
}
