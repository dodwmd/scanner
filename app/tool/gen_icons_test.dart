// Regenerates the launcher icons from the in-app MeshMark:
//   cd app && flutter test tool/gen_icons_test.dart
// Writes PNGs under android/app/src/main/res and assets/store/icon_512.png.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scanner_app/theme.dart';

Future<void> render(
  WidgetTester t,
  String path,
  int px, {
  required double globe, // globe diameter as a fraction of the canvas
  Color? bg,
  double radius = 0, // corner radius as a fraction of the canvas
  Color mark = Palette.accent,
}) async {
  final key = GlobalKey();
  t.view.physicalSize = Size(px.toDouble(), px.toDouble());
  t.view.devicePixelRatio = 1;
  await t.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: RepaintBoundary(
      key: key,
      child: Container(
        width: px.toDouble(),
        height: px.toDouble(),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(px * radius)),
        child: Center(
          child: Transform.scale(
            scale: px * globe / 120,
            child: MeshMark(size: 120, color: mark),
          ),
        ),
      ),
    ),
  ));
  await t.runAsync(() async {
    final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await b.toImage();
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    final f = File(path)..parent.createSync(recursive: true);
    f.writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  const res = 'android/app/src/main/res';
  const dens = {'mdpi': 1.0, 'hdpi': 1.5, 'xhdpi': 2.0, 'xxhdpi': 3.0, 'xxxhdpi': 4.0};
  testWidgets('icons', (t) async {
    for (final e in dens.entries) {
      // Legacy launcher icon (API < 26): 48 dp rounded square.
      await render(t, '$res/mipmap-${e.key}/ic_launcher.png', (48 * e.value).round(),
          globe: 0.74, bg: Palette.bg, radius: 0.22);
      // Adaptive layers: 108 dp canvas, only the centre 66 dp is guaranteed visible.
      final a = (108 * e.value).round();
      await render(t, '$res/drawable-${e.key}/ic_launcher_foreground.png', a, globe: 0.56);
      await render(t, '$res/drawable-${e.key}/ic_launcher_monochrome.png', a,
          globe: 0.56, mark: Colors.white);
    }
    await render(t, 'assets/store/icon_512.png', 512, globe: 0.74, bg: Palette.bg);
  });
}
