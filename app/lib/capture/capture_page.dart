import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../cloud/client.dart';
import '../theme.dart';
import 'auto.dart';
import 'capture_tips.dart';
import 'guidance.dart';
import 'coverage_check.dart';
import 'orientation.dart';
import '../storage.dart';
import 'quality.dart';
import 'session.dart';

/// Live capture: preview, shutter, and guidance (steadiness, blur check, compass coverage).
class CapturePage extends StatefulWidget {
  const CapturePage({super.key, required this.session, this.settings = const CloudSettings()});
  final CaptureSession session;
  final CloudSettings settings; // server for the coverage check

  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  CameraController? _cam;
  String? _error;
  bool _busy = false;
  bool _locked = false; // exposure+focus lock: constant exposure helps SfM matching
  String? _lastMsg;
  bool _lastBad = false;

  final _coverage = HeadingCoverage();
  List<double>? _accel, _mag;
  double? _heading;
  double _gyroMag = 0; // rad/s
  final _subs = <StreamSubscription>[];

  // Auto-capture: a ticker asks the AutoShutter whether to fire.
  final _shutter = AutoShutter();
  Timer? _autoTimer;
  bool get _auto => _autoTimer != null;

  CaptureSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    for (final p in s.photos) {
      if (p.heading != null) _coverage.add(p.heading!);
    }
    _init();
  }

  /// null until we know; then granted / ask (not asked yet or denied) / blocked (denied for good).
  _CamAccess? _access;

  Future<void> _init() async {
    final status = await Permission.camera.status;
    if (!mounted) return;
    if (status.isGranted) return _startCamera();
    // Explain first; the system dialog only appears when the user taps the button.
    setState(() => _access = status.isPermanentlyDenied ? _CamAccess.blocked : _CamAccess.ask);
  }

  Future<void> _allowCamera() async {
    final r = await Permission.camera.request();
    if (!mounted) return;
    if (r.isGranted) {
      setState(() => _access = null);
      return _startCamera();
    }
    setState(() => _access = r.isPermanentlyDenied ? _CamAccess.blocked : _CamAccess.ask);
  }

  Future<void> _startCamera() async {
    final cams = await availableCameras();
    final back = cams.where((c) => c.lensDirection == CameraLensDirection.back);
    if (back.isEmpty) {
      setState(() => _error = 'No back camera found.');
      return;
    }
    final c = CameraController(back.first, ResolutionPreset.max, enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
    try {
      await c.initialize();
      await c.setFlashMode(FlashMode.off);
    } on CameraException catch (e) {
      setState(() => _error = 'Camera error: ${e.description ?? e.code}');
      return;
    }
    if (!mounted) return c.dispose();
    setState(() => _cam = c);
    _maybeShowTips();

    _subs.add(accelerometerEventStream(samplingPeriod: SensorInterval.uiInterval).listen((e) {
      _accel = [e.x, e.y, e.z];
      _shutter.addAccel(e.x, e.y, e.z);
      _updateHeading();
    }));
    _subs.add(magnetometerEventStream(samplingPeriod: SensorInterval.uiInterval).listen((e) {
      _mag = [e.x, e.y, e.z];
      _updateHeading();
    }));
    _subs.add(gyroscopeEventStream(samplingPeriod: SensorInterval.uiInterval).listen((e) {
      final m = math.sqrt(e.x * e.x + e.y * e.y + e.z * e.z);
      _gyroMag = _gyroMag * 0.7 + m * 0.3; // smooth
      if (mounted) setState(() {});
    }));
  }

  /// The first time the camera opens on this phone, show how to get a good scan.
  Future<void> _maybeShowTips() async {
    final store = CaptureTipsStore(await getApplicationDocumentsDirectory());
    if (await store.seen || !mounted) return;
    await store.markSeen();
    if (mounted) await showCaptureTips(context);
  }

  void _updateHeading() {
    if (_accel != null && _mag != null) _heading = cameraHeadingDegrees(_accel!, _mag!);
  }

  Future<void> _toggleLock() async {
    final c = _cam;
    if (c == null) return;
    try {
      await c.setExposureMode(_locked ? ExposureMode.auto : ExposureMode.locked);
      await c.setFocusMode(_locked ? FocusMode.auto : FocusMode.locked);
      setState(() => _locked = !_locked);
    } on CameraException catch (e) {
      _toast('Lock not supported on this camera (${e.code})');
    }
  }

  Future<void> _checkCoverage() async {
    if (_auto) await _toggleAuto(); // photos shouldn't change under the upload
    if (!mounted) return;
    await runCoverageCheck(context, s, widget.settings, heading: _coverage);
    if (mounted) setState(() {});
  }

  Future<void> _toggleAuto() async {
    if (_auto) {
      _autoTimer?.cancel();
      _autoTimer = null;
      await WakelockPlus.disable();
      await _unlockOrientation();
    } else {
      _shutter.reset();
      await _lockOrientation();
      await WakelockPlus.enable(); // a sleeping screen would stop the capture
      _autoTimer = Timer.periodic(const Duration(milliseconds: 150), (_) => _autoTick());
    }
    if (mounted) setState(() {});
  }

  /// Auto mode keeps whatever way up the phone is held when it starts. Turning the phone
  /// mid-scan would otherwise flip the screen and save sideways photos mixed in with upright ones.
  Future<void> _lockOrientation() async {
    final cam = _cam;
    if (cam == null) return;
    final o = cam.value.deviceOrientation;
    try {
      await cam.lockCaptureOrientation(o);
      await SystemChrome.setPreferredOrientations([o]);
    } catch (_) {
      // Not fatal: the scan still works, it just follows the phone.
    }
  }

  Future<void> _unlockOrientation() async {
    try {
      await _cam?.unlockCaptureOrientation();
    } catch (_) {}
    await SystemChrome.setPreferredOrientations(const []);
  }

  void _autoTick() {
    if (_busy || _cam == null) return;
    final now = DateTime.now();
    if (_shutter.shouldShoot(now: now, gyroMag: _gyroMag, heading: _heading)) {
      _shutter.shot(now, _heading);
      _shoot().then((_) => HapticFeedback.selectionClick());
    }
  }

  DateTime _spaceChecked = DateTime.fromMillisecondsSinceEpoch(0);
  bool _warnedLow = false;

  /// False when storage is too full to save another photo safely. Measured at most every 10 s.
  Future<bool> _spaceOk({bool force = false}) async {
    final now = DateTime.now();
    if (!force && now.difference(_spaceChecked).inSeconds < 10) return true;
    _spaceChecked = now;
    final free = await freeBytes(s.dir.path);
    switch (spaceLevel(free)) {
      case SpaceLevel.critical:
        if (_auto) await _toggleAuto();
        _lastBad = true;
        _lastMsg = 'Phone storage is almost full (${formatBytes(free!)} left). Free some space to keep scanning.';
        if (mounted) setState(() {});
        return false;
      case SpaceLevel.low:
        if (!_warnedLow) {
          _warnedLow = true;
          _toast('Storage is getting low (${formatBytes(free!)} left). Free some space soon.');
        }
        return true;
      case SpaceLevel.ok:
        return true;
    }
  }

  Future<void> _shoot() async {
    final c = _cam;
    if (c == null || _busy || !c.value.isInitialized) return;
    if (!await _spaceOk()) return;
    setState(() => _busy = true);
    try {
      final heading = _heading; // sample at the moment of capture
      final shot = await c.takePicture();
      final bytes = await shot.readAsBytes();
      final name = s.nextFileName();
      await File(shot.path).copy('${s.imagesDir.path}/$name');
      try {
        await File(shot.path).delete(); // camera plugin leaves a temp copy
      } catch (_) {}
      final q = await scoreJpeg(bytes);
      s.photos.add(PhotoMeta(
        file: 'images/$name',
        time: DateTime.now(),
        heading: heading,
        blurScore: q.score,
        width: q.width,
        height: q.height,
      ));
      if (heading != null) _coverage.add(heading);
      await s.save();
      _lastBad = q.isBlurry;
      _lastMsg = q.isBlurry ? 'Possibly blurry (${q.score.toStringAsFixed(0)}) – retake if you can' : null;
    } on CameraException catch (e) {
      _toast('Capture failed: ${e.description ?? e.code}');
    } on FileSystemException {
      // Out of space or storage trouble: earlier photos are already saved, so say so and stop.
      if (_auto) await _toggleAuto();
      _toast('Could not save the photo. Storage may be full. Your earlier photos are safe.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _coachLine() =>
      captureCoach(photos: s.photos.length, heading: _coverage, checked: s.lastCheck != null);

  /// One line about the last coverage check, e.g. "Last check: 8% gaps, 5 photos since".
  String? _checkLine() {
    final c = s.lastCheck;
    if (c == null || c.gapPct == null) return null;
    final since = s.photos.length - c.photos;
    return 'Last check: ${c.gapPct!.round()}% gaps'
        '${since > 0 ? ', $since new photo${since == 1 ? '' : 's'} since' : ''}';
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  void dispose() {
    _autoTimer?.cancel();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(const []);
    for (final sub in _subs) {
      sub.cancel();
    }
    _cam?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cam = _cam;
    final moving = _gyroMag > 0.6;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Palette.bg,
        title: const Text('Capture'),
        actions: [
          IconButton(
            tooltip: 'Tips for a good scan',
            icon: const Icon(Icons.help_outline),
            onPressed: () => showCaptureTips(context),
          ),
          IconButton(
            tooltip: 'Check coverage (pink = gaps)',
            icon: const Icon(Icons.grid_on),
            onPressed: cam == null ? null : _checkCoverage,
          ),
          IconButton(
            tooltip: _locked ? 'Unlock exposure & focus' : 'Lock exposure & focus',
            icon: Icon(_locked ? Icons.lock : Icons.lock_open),
            onPressed: cam == null ? null : _toggleLock,
          ),
        ],
      ),
      body: _access != null
          ? _CameraAccessPrompt(blocked: _access == _CamAccess.blocked, onAllow: _allowCamera)
          : _error != null
          ? _CameraProblem(message: _error!, onRetry: () {
              setState(() => _error = null);
              _init();
            })
          : cam == null
              ? const Center(child: CircularProgressIndicator())
              : Column(children: [
                  Expanded(
                    child: Stack(alignment: Alignment.center, children: [
                      Center(child: CameraPreview(cam)),
                      Positioned(top: 12, left: 16, right: 16, child: Center(child: _Hud(moving: moving, msg: _lastMsg, bad: _lastBad, heading: _heading, auto: _auto, check: _checkLine()))),
                      if (_coachLine() case final line?)
                        Positioned(left: 12, right: 108, bottom: 12, child: _Coach(line)),
                      Positioned(right: 12, bottom: 12, child: _CoverageRing(coverage: _coverage, heading: _heading, gaps: s.lastCheck?.gapBearings ?? const [])),
                    ]),
                  ),
                  Container(
                    decoration: const BoxDecoration(
                      color: Palette.bg,
                      border: Border(top: BorderSide(color: Palette.hairline)),
                    ),
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                    child: Row(children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            onPressed: _toggleAuto,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _auto ? const Color(0xFF04201A) : Palette.accent,
                              backgroundColor: _auto ? Palette.accent : Colors.transparent,
                              side: const BorderSide(color: Palette.accent),
                              shape: const StadiumBorder(),
                            ),
                            icon: Icon(_auto ? Icons.stop_rounded : Icons.auto_mode, size: 20),
                            label: Text(_auto ? 'Stop' : 'Auto'),
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        enabled: !_auto && !_busy,
                        label: _auto ? 'Take photo, unavailable while Auto is running' : 'Take photo',
                        onTap: _auto ? null : _shoot,
                        excludeSemantics: true,
                        child: GestureDetector(
                        onTap: _auto ? null : _shoot,
                        child: Container(
                          width: 76,
                          height: 76,
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: _auto ? Palette.muted : Colors.white, width: 3),
                          ),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _auto
                                  ? Palette.raised
                                  : (_busy ? Palette.muted : (moving ? Palette.warn : Colors.white)),
                            ),
                          ),
                        ),
                      )),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Semantics(
                            label: s.photos.length == 1 ? '1 photo taken' : '${s.photos.length} photos taken',
                            excludeSemantics: true,
                            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
                            Text('${s.photos.length}',
                                style: const TextStyle(
                                  fontSize: 26,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                )),
                            Text('photos', style: Theme.of(context).textTheme.labelSmall),
                          ])),
                        ),
                      ),
                    ]),
                  ),
                ]),
    );
  }
}

enum _CamAccess { ask, blocked }

/// Shown instead of the preview until the camera is allowed. Says why, and what to do next.
class _CameraAccessPrompt extends StatelessWidget {
  const _CameraAccessPrompt({required this.blocked, required this.onAllow});
  final bool blocked;
  final VoidCallback onAllow;

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.photo_camera_outlined, size: 56, color: Palette.accent),
            const SizedBox(height: 20),
            Semantics(
              header: true,
              child: Text(
                blocked ? 'Camera access is turned off' : 'Meshwalk needs your camera',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              blocked
                  ? 'Turn the camera on for Meshwalk in your phone settings, then come back. Nothing else is needed.'
                  : 'It takes the photos your 3D model is built from. Photos stay on this phone until you upload them.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Palette.muted, height: 1.45, fontSize: 16),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: blocked ? openAppSettings : onAllow,
              style: FilledButton.styleFrom(minimumSize: const Size(200, 52)),
              child: Text(blocked ? 'Open settings' : 'Allow camera'),
            ),
            if (blocked)
              TextButton(onPressed: onAllow, child: const Text('I turned it on, try again')),
          ]),
        ),
      );
}

/// The camera exists but could not start (in use by another app, hardware error, no back camera).
class _CameraProblem extends StatelessWidget {
  const _CameraProblem({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.videocam_off_outlined, size: 56, color: Palette.warn),
            const SizedBox(height: 20),
            const Text('The camera did not start',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(
              '$message\nClose other apps that use the camera and try again. Your photos so far are safe.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Palette.muted, height: 1.45, fontSize: 16),
            ),
            const SizedBox(height: 24),
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ]),
        ),
      );
}

class _Hud extends StatelessWidget {
  const _Hud({required this.moving, required this.msg, required this.bad, required this.heading, required this.auto, this.check});
  final bool moving, bad, auto;
  final String? msg;
  final String? check;
  final double? heading;

  @override
  Widget build(BuildContext context) {
    final lines = <String>[
      if (auto && !moving) 'Auto: turn slowly or walk',
      if (moving) 'Hold steady',
      ?msg,
      if (heading == null) 'No compass yet, coverage ring is off',
      ?check,
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    final hot = bad || moving;
    return Semantics(
      liveRegion: true,
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: hot ? Palette.warn.withValues(alpha: 0.92) : const Color(0xCC0E1012),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: hot ? Palette.warn : Palette.hairline),
      ),
      child: Text(
        lines.join('\n'),
        textAlign: TextAlign.center,
        style: TextStyle(color: hot ? const Color(0xFF1A1200) : Palette.text, fontWeight: FontWeight.w600, fontSize: 13),
      ),
    ));
  }
}

/// What to do next, in a small card over the bottom of the preview.
class _Coach extends StatelessWidget {
  const _Coach(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xCC0E1012),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Palette.hairline),
          ),
          child: Text(text, style: const TextStyle(fontSize: 13, height: 1.35, fontWeight: FontWeight.w600)),
        ),
      );
}

/// Ring of compass sectors: filled = photographed, needle = where the camera points now.
class _CoverageRing extends StatelessWidget {
  const _CoverageRing({required this.coverage, required this.heading, this.gaps = const []});
  final HeadingCoverage coverage;
  final double? heading;
  final List<int> gaps;

  @override
  Widget build(BuildContext context) {
    final done = coverage.filled;
    return Semantics(
      label: 'Coverage ring: photos taken in $done of ${coverage.bins} directions'
          '${gaps.isEmpty ? '' : '. ${gaps.length} gap areas marked in pink'}',
      child: SizedBox(
        width: 84,
        height: 84,
        child: CustomPaint(painter: _RingPainter(coverage, heading, gaps)),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.cov, this.heading, this.gaps);
  final HeadingCoverage cov;
  final double? heading;
  final List<int> gaps;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 6;
    canvas.drawCircle(c, r + 6, Paint()..color = const Color(0xCC0E1012));
    canvas.drawCircle(c, r + 6, Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = Palette.hairline);
    final step = 2 * math.pi / cov.bins;
    for (var i = 0; i < cov.bins; i++) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..color = cov.count(i) > 0 ? Palette.accent : const Color(0x33FFFFFF);
      // sector 0 is centred on north (up)
      canvas.drawArc(Rect.fromCircle(center: c, radius: r), -math.pi / 2 + i * step - step / 2 + 0.03, step - 0.06, false, paint);
    }
    for (final b in gaps) {
      // where the last coverage check found missing surface, seen from the middle of the walk
      final a = b * math.pi / 180 - math.pi / 2;
      final p = c + Offset(math.cos(a), math.sin(a)) * r;
      canvas.drawCircle(p, 6.5, Paint()..color = const Color(0xFF0E1012));
      canvas.drawCircle(p, 5, Paint()..color = Palette.gap);
    }
    if (heading != null) {
      final a = heading! * math.pi / 180 - math.pi / 2;
      canvas.drawLine(c, c + Offset(math.cos(a), math.sin(a)) * (r - 8), Paint()..color = Colors.white..strokeWidth = 2.5..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) => true;
}
