import 'dart:math' as math;

/// Camera azimuth in degrees clockwise from magnetic north (0..360), computed from
/// accelerometer [a] and magnetometer [m] readings (device frame, as sensors_plus reports:
/// +x right, +y up the screen, +z out of the screen; accelerometer reads +up at rest).
/// The back camera looks along -z, so this is the direction the lens points even when
/// the phone is held upright.
double? cameraHeadingDegrees(List<double> a, List<double> m) {
  final up = _norm(a);
  if (up == null) return null;
  final east = _norm(_cross(m, up)); // m x up points east
  if (east == null) return null;
  final north = _cross(up, east);
  // camera direction d = (0,0,-1) in device coords
  final de = -east[2], dn = -north[2];
  if (de == 0 && dn == 0) return null; // pointing straight up/down: heading undefined
  return (math.atan2(de, dn) * 180 / math.pi + 360) % 360;
}

List<double> _cross(List<double> p, List<double> q) => [
      p[1] * q[2] - p[2] * q[1],
      p[2] * q[0] - p[0] * q[2],
      p[0] * q[1] - p[1] * q[0],
    ];

List<double>? _norm(List<double> v) {
  final l = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  if (l < 1e-6) return null;
  return [v[0] / l, v[1] / l, v[2] / l];
}

/// Which compass sectors have been photographed. Orbit captures want every sector filled.
class HeadingCoverage {
  HeadingCoverage({this.bins = 24}) : _hit = List.filled(bins, 0);
  final int bins;
  final List<int> _hit;

  int binOf(double deg) => (((deg % 360) + 360) % 360 ~/ (360 / bins)).clamp(0, bins - 1);
  void add(double deg) => _hit[binOf(deg)]++;
  int count(int bin) => _hit[bin];
  int get filled => _hit.where((c) => c > 0).length;
  double get fraction => filled / bins;
}
