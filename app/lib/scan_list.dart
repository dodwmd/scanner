import 'capture/session.dart';
import 'storage.dart';

enum ScanSort {
  newest('Newest first'),
  oldest('Oldest first'),
  name('Name'),
  largest('Largest first');

  const ScanSort(this.label);
  final String label;
}

/// A sorted copy; [sizes] maps scan directory path to bytes on disk.
List<CaptureSession> sortScans(List<CaptureSession> scans, ScanSort sort, Map<String, int> sizes) {
  final out = [...scans];
  int bytes(CaptureSession s) => sizes[s.dir.path] ?? 0;
  switch (sort) {
    case ScanSort.newest:
      out.sort((a, b) => b.created.compareTo(a.created));
    case ScanSort.oldest:
      out.sort((a, b) => a.created.compareTo(b.created));
    case ScanSort.name:
      out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    case ScanSort.largest:
      out.sort((a, b) => bytes(b).compareTo(bytes(a)));
  }
  return out;
}

/// "3 scans, 187 MB on this phone".
String storageSummary(List<CaptureSession> scans, Map<String, int> sizes) {
  final total = scans.fold<int>(0, (n, s) => n + (sizes[s.dir.path] ?? 0));
  final photos = scans.fold<int>(0, (n, s) => n + s.photos.length);
  return '${scans.length} ${scans.length == 1 ? 'scan' : 'scans'}, $photos photos'
      '${total > 0 ? ', ${formatBytes(total)}' : ''} on this phone';
}

/// A name that is safe to save: trimmed, not empty, at most 60 characters. Null if unusable.
String? cleanScanName(String raw) {
  final t = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return null;
  return t.length > 60 ? t.substring(0, 60).trimRight() : t;
}
