import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// One dark "studio" look for the whole app: near-black panels, hairline borders,
/// a single mint accent. Pink is reserved for mesh gaps (see the coverage check).
class Palette {
  static const bg = Color(0xFF0E1012);
  static const panel = Color(0xFF16191C);
  static const raised = Color(0xFF1E2226);
  static const hairline = Color(0xFF2A3036);
  static const text = Color(0xFFE8ECEF);
  static const muted = Color(0xFF8B949C);
  static const accent = Color(0xFF35E0B8);
  static const warn = Color(0xFFFFB020);
  static const bad = Color(0xFFFF6464);
  static const gap = Color(0xFFFF1493);
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Palette.accent,
    brightness: Brightness.dark,
  ).copyWith(
    surface: Palette.bg,
    onSurface: Palette.text,
    primary: Palette.accent,
    onPrimary: const Color(0xFF04201A),
    secondary: Palette.accent,
    error: Palette.bad,
    outline: Palette.hairline,
    surfaceContainerHighest: Palette.raised,
  );
  const mono = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Palette.bg,
    canvasColor: Palette.panel,
    dividerColor: Palette.hairline,
    textTheme: Typography.whiteMountainView.apply(
      bodyColor: Palette.text,
      displayColor: Palette.text,
    ).copyWith(
      labelSmall: mono.copyWith(color: Palette.muted, fontSize: 12),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Palette.bg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        color: Palette.text,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: Palette.text),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: Palette.accent,
      foregroundColor: const Color(0xFF04201A),
      elevation: 0,
      extendedTextStyle: const TextStyle(fontWeight: FontWeight.w700),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Palette.accent,
        foregroundColor: const Color(0xFF04201A),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Palette.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Palette.hairline),
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: Palette.raised,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
        borderSide: BorderSide(color: Palette.hairline),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Palette.raised,
      contentTextStyle: const TextStyle(color: Palette.text),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Palette.hairline),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Palette.accent,
      linearTrackColor: Palette.raised,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Palette.raised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Palette.hairline),
      ),
    ),
  );
}

/// Small rounded status pill with a coloured dot.
class StatusChip extends StatelessWidget {
  const StatusChip(this.label, this.color, {super.key, this.busy = false});
  final String label;
  final Color color;
  final bool busy;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          busy
              ? SizedBox(
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(strokeWidth: 1.6, color: color),
                )
              : Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 2, // large text: wrap rather than cut the state off
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ]),
      );
}

/// A low-poly wireframe globe: the app's mark, also used on the empty screen.
class MeshMark extends StatelessWidget {
  const MeshMark({super.key, this.size = 120, this.color = Palette.accent});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: size, height: size, child: CustomPaint(painter: _MeshPainter(color)));
}

class _MeshPainter extends CustomPainter {
  _MeshPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 2;
    final small = size.width < 48;
    final rings = small ? 3 : 5, segs = small ? 6 : 10;
    const tilt = 0.5; // radians, looking slightly from above
    Offset pt(int ring, int seg) {
      final lat = -math.pi / 2 + math.pi * ring / rings;
      final lon = 2 * math.pi * seg / segs + (ring.isOdd ? math.pi / segs : 0);
      final x = math.cos(lat) * math.sin(lon);
      final y = math.sin(lat);
      final z = math.cos(lat) * math.cos(lon);
      return c + Offset(x, y * math.cos(tilt) - z * math.sin(tilt)) * r;
    }

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = small ? 1.4 : 1.2
      ..strokeJoin = StrokeJoin.round
      ..color = color.withValues(alpha: 0.55);
    final fill = Paint()..color = color.withValues(alpha: 0.07);
    for (var i = 0; i < rings; i++) {
      for (var s = 0; s < segs; s++) {
        final a = pt(i, s), b = pt(i, s + 1), d = pt(i + 1, s), e = pt(i + 1, s + 1);
        final up = i.isEven;
        final tri = up ? [a, b, d] : [a, d, e];
        final tri2 = up ? [b, e, d] : [a, b, e];
        for (final t in [tri, tri2]) {
          final p = Path()..moveTo(t[0].dx, t[0].dy)..lineTo(t[1].dx, t[1].dy)..lineTo(t[2].dx, t[2].dy)..close();
          if ((s + i) % 3 == 0) canvas.drawPath(p, fill);
          canvas.drawPath(p, line);
        }
      }
    }
    final dot = Paint()..color = color;
    for (var i = 1; i < rings; i++) {
      for (var s = 0; s < segs; s += small ? 2 : 3) {
        canvas.drawCircle(pt(i, s), small ? 1.4 : 1.8, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_MeshPainter o) => o.color != color;
}
