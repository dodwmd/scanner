import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scanner_app/capture/capture_tips.dart';
import 'package:scanner_app/theme.dart';

void main() {
  test('tips are remembered once shown', () async {
    final d = Directory.systemTemp.createTempSync('tips');
    addTearDown(() => d.deleteSync(recursive: true));
    final store = CaptureTipsStore(d);
    expect(await store.seen, isFalse);
    await store.markSeen();
    expect(await CaptureTipsStore(d).seen, isTrue);
  });

  testWidgets('tips sheet lists every tip and closes with Got it', (t) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 2.5;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Builder(
        builder: (c) => TextButton(onPressed: () => showCaptureTips(c), child: const Text('open')),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('Getting a good scan'), findsOneWidget);
    for (final tip in captureTips) {
      expect(find.text(tip.$2), findsOneWidget);
    }
    await t.tap(find.text('Got it'));
    await t.pumpAndSettle();
    expect(find.text('Getting a good scan'), findsNothing);
  });
}
