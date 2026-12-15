import 'dart:math' as math;

/// Smallest angle between two compass headings, 0..180.
double headingDelta(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

/// Decides when auto-capture should fire. Pure logic (no camera/sensor access) so it
/// can be tested; the capture page feeds it sensor readings and calls [shot].
///
/// Fires when the phone is steady and either
///  * the camera has turned [turnDegrees] since the last shot (spinning on the spot), or
///  * [walkInterval] has passed and the accelerometer says you are walking
///    (so standing still never produces a pile of duplicate photos).
/// Never fires faster than [minInterval], and never while rotating faster than [maxGyro]
/// (rad/s), which is where motion blur comes from.
class AutoShutter {
  AutoShutter({
    this.minInterval = const Duration(milliseconds: 800),
    this.walkInterval = const Duration(milliseconds: 1800),
    this.turnDegrees = 12,
    this.maxGyro = 0.5,
    this.walkStd = 0.4,
  });

  final Duration minInterval, walkInterval;
  final double turnDegrees, maxGyro;

  /// Std-dev of accelerometer magnitude (m/s²) above which we call it walking.
  /// Not calibrated on real phones yet.
  final double walkStd;

  DateTime? _last;
  double? _lastHeading;
  double _mean = 0, _var = 0;
  bool _seeded = false;

  /// Feed raw accelerometer readings (gravity included).
  void addAccel(double x, double y, double z) {
    final m = math.sqrt(x * x + y * y + z * z);
    if (!_seeded) {
      _mean = m;
      _seeded = true;
      return;
    }
    const a = 0.1; // exponentially weighted: roughly the last second at UI sensor rates
    final d = m - _mean;
    _mean += a * d;
    _var = (1 - a) * (_var + a * d * d);
  }

  bool get walking => math.sqrt(_var) >= walkStd;

  bool shouldShoot({required DateTime now, required double gyroMag, double? heading}) {
    if (gyroMag > maxGyro) return false;
    final last = _last;
    if (last == null) return true;
    final since = now.difference(last);
    if (since < minInterval) return false;
    final h = _lastHeading;
    if (heading != null && h != null && headingDelta(heading, h) >= turnDegrees) return true;
    return walking && since >= walkInterval;
  }

  void shot(DateTime now, double? heading) {
    _last = now;
    _lastHeading = heading;
  }

  void reset() {
    _last = null;
    _lastHeading = null;
  }
}
