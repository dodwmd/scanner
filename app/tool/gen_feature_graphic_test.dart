// Regenerates the Play feature graphic (1024x500, JPEG, no alpha):
//   cd app && ROBOTO_DIR=/path/to/flutter/bin/cache/artifacts/material_fonts flutter test tool/gen_feature_graphic_test.dart
// Writes ../docs/product/store/feature_graphic.jpg.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:scanner_app/theme.dart';

void main() {
  testWidgets('feature graphic', (t) async {
    final dir = Platform.environment['ROBOTO_DIR'];
    if (dir == null) fail('set ROBOTO_DIR to flutter/bin/cache/artifacts/material_fonts');
    final loader = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(File('$dir/Roboto-Bold.ttf').readAsBytesSync())))
      ..addFont(Future.value(ByteData.sublistView(File('$dir/Roboto-Regular.ttf').readAsBytesSync())));
    await loader.load();

    final key = GlobalKey();
    t.view.physicalSize = const Size(1024, 500);
    t.view.devicePixelRatio = 1;
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(
        key: key,
        child: Container(
          width: 1024,
          height: 500,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Palette.bg, Color(0xFF12201D)],
            ),
          ),
          child: Stack(children: [
            Positioned(
              right: -70,
              top: 30,
              child: Transform.scale(scale: 3.4, child: const MeshMark(size: 120)),
            ),
            Positioned(
              left: 64,
              top: 0,
              bottom: 0,
              width: 520,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Meshwalk',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 84,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -2,
                      color: Palette.text,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Walk around a room.\nGet a 3D model.',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 36,
                      height: 1.25,
                      color: Palette.accent,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Guided capture, gap check, cloud reconstruction',
                    style: TextStyle(
                      fontFamily: 'Roboto',
                      fontSize: 22,
                      color: Palette.muted.withValues(alpha: 1),
                      decoration: TextDecoration.none,
                    ),
                  ),
                ],
              ),
            ),
          ]),
        ),
      ),
    ));
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await b.toImage();
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      final rgb = img.decodePng(png)!.convert(numChannels: 3);
      final out = File('../docs/product/store/feature_graphic.jpg')..parent.createSync(recursive: true);
      out.writeAsBytesSync(img.encodeJpg(rgb, quality: 95));
    });
  });
}
