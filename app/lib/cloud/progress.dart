/// Plain-language progress and failure text for server jobs. The server reports the raw tool it is
/// running (e.g. "colmap mapper"); users should never have to read that.
class StageInfo {
  const StageInfo(this.step, this.of, this.text, this.fraction);

  /// 1-based step, how many steps a build has, what is happening, rough share of the work done (0..1).
  final int step, of;
  final String text;
  final double fraction;

  String get label => 'Step $step of $of: $text';
}

const _stages = <(String, String, double)>[
  ('feature_extractor', 'Finding details in your photos', 0.05),
  ('matcher', 'Working out which photos overlap', 0.12),
  ('mapper', 'Working out where each photo was taken', 0.25),
  ('image_undistorter', 'Straightening the photos', 0.30),
  ('InterfaceCOLMAP', 'Preparing the 3D scene', 0.33),
  ('DensifyPointCloud', 'Building a dense 3D point cloud', 0.60),
  ('ReconstructMesh', 'Building the 3D surface', 0.75),
  ('clean_mesh', 'Tidying the surface', 0.80),
  ('TextureMesh', 'Painting the surface with your photos', 0.92),
  ('coverage', 'Marking areas the photos miss', 0.92),
  ('slim_glb', 'Making a phone-sized copy', 0.96),
  ('export_obj', 'Preparing the desktop export', 0.98),
  ('render_preview', 'Finishing up', 0.99),
];

/// The server's raw stage ("colmap mapper") as a friendly step, or null when unknown.
StageInfo? stageInfo(String? stage) {
  if (stage == null) return null;
  for (var i = 0; i < _stages.length; i++) {
    if (stage.contains(_stages[i].$1)) {
      // Matching variants (exhaustive/sequential) are one step; later helpers fold into "finishing".
      final step = i.clamp(0, 8) + 1;
      return StageInfo(step, 9, _stages[i].$2, _stages[i].$3);
    }
  }
  return null;
}

/// What went wrong and what to try, from the server's raw error line.
class FriendlyError {
  const FriendlyError(this.message, this.fix);
  final String message, fix;
  @override
  String toString() => '$message $fix';
}

FriendlyError friendlyError(String? raw) {
  final e = (raw ?? '').toLowerCase();
  bool has(String s) => e.contains(s);
  if (has('no model produced') || has('sfm failed')) {
    return const FriendlyError(
      'The photos could not be lined up into one scene.',
      'Retake with more overlap (each photo sharing most of its view with the last), steady light, '
          'and furniture or edges in view rather than blank walls.',
    );
  }
  if (has('no images') || has('contains no images')) {
    return const FriendlyError('The server received no usable photos.', 'Upload the scan again.');
  }
  if (has('exit 137') || has('killed') || has('memory') || has('bad_alloc')) {
    return const FriendlyError(
      'The server ran out of memory.',
      'Try a lower quality setting or a scan with fewer photos.',
    );
  }
  if (has('no space left')) {
    return const FriendlyError('The server is out of disk space.', 'Free space on the server, then retry.');
  }
  if (has('docker') || has('podman') || has('not found')) {
    return const FriendlyError(
      'The server is missing a reconstruction tool.',
      'This is a server setup problem. Check the server log; retrying will not help.',
    );
  }
  if (has('reconstructmesh') || has('densify') || has('texturemesh')) {
    return const FriendlyError(
      'The 3D surface step failed.',
      'Retry once (Continue keeps finished steps). If it fails again, retake with more overlap.',
    );
  }
  return const FriendlyError('Something went wrong on the server.', 'Try again. If it keeps failing, check the server log.');
}

/// "about 4 min left". Rounded on purpose: this is an estimate from earlier builds, not a promise.
String formatEta(int seconds) {
  if (seconds < 45) return 'less than a minute left';
  if (seconds < 90) return 'about 1 min left';
  final min = (seconds / 60).round();
  if (min < 60) return 'about $min min left';
  final h = min ~/ 60, m = min % 60;
  return m < 5 ? 'about $h h left' : 'about $h h ${(m / 5).round() * 5 % 60} min left';
}
