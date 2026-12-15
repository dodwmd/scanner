import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/capture/auto.dart';

void main() {
  final t0 = DateTime(2026, 1, 1, 12);
  DateTime at(double s) => t0.add(Duration(milliseconds: (s * 1000).round()));

  test('headingDelta wraps around north', () {
    expect(headingDelta(355, 5), 10);
    expect(headingDelta(5, 355), 10);
    expect(headingDelta(90, 270), 180);
    expect(headingDelta(10, 10), 0);
  });

  test('first shot as soon as steady, not while rotating fast', () {
    final a = AutoShutter();
    expect(a.shouldShoot(now: at(0), gyroMag: 1.2, heading: 0), false);
    expect(a.shouldShoot(now: at(0.1), gyroMag: 0.1, heading: 0), true);
  });

  test('spinning: fires every 12 degrees, never faster than minInterval', () {
    final a = AutoShutter();
    a.shot(at(0), 0);
    expect(a.shouldShoot(now: at(0.3), gyroMag: 0.2, heading: 20), false); // turned enough, too soon
    expect(a.shouldShoot(now: at(0.9), gyroMag: 0.2, heading: 8), false); // not turned enough
    expect(a.shouldShoot(now: at(0.9), gyroMag: 0.2, heading: 13), true);
    a.shot(at(0.9), 13);
    expect(a.shouldShoot(now: at(2.0), gyroMag: 0.2, heading: 20), false);
    expect(a.shouldShoot(now: at(2.0), gyroMag: 0.2, heading: 26), true);
  });

  test('turning across north counts the short way', () {
    final a = AutoShutter()..shot(at(0), 350);
    expect(a.shouldShoot(now: at(1), gyroMag: 0.1, heading: 4), true); // 14 degrees
  });

  test('too fast a spin is skipped (would be blurry)', () {
    final a = AutoShutter()..shot(at(0), 0);
    expect(a.shouldShoot(now: at(1), gyroMag: 0.9, heading: 40), false);
  });

  test('standing still never produces duplicates', () {
    final a = AutoShutter()..shot(at(0), 90);
    for (var i = 0; i < 100; i++) {
      a.addAccel(0.02 * (i % 3), 0.01, 9.81 + 0.01 * (i % 2));
    }
    expect(a.walking, false);
    expect(a.shouldShoot(now: at(30), gyroMag: 0.05, heading: 90), false);
  });

  test('walking fires on the walk interval, even without a compass', () {
    final a = AutoShutter()..shot(at(0), null);
    for (var i = 0; i < 100; i++) {
      a.addAccel(0.3, 0.2, 9.81 + (i.isEven ? 1.6 : -1.6)); // step bounce
    }
    expect(a.walking, true);
    expect(a.shouldShoot(now: at(1.0), gyroMag: 0.2, heading: null), false);
    expect(a.shouldShoot(now: at(1.9), gyroMag: 0.2, heading: null), true);
    expect(a.shouldShoot(now: at(1.9), gyroMag: 0.8, heading: null), false); // but not while shaking
  });

  test('reset starts over', () {
    final a = AutoShutter()..shot(at(0), 0);
    a.reset();
    expect(a.shouldShoot(now: at(0.01), gyroMag: 0.1, heading: 0), true);
  });
}
