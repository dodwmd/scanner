import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scanner_app/onboarding.dart';
import 'package:scanner_app/theme.dart';

void main() {
  test('OnboardingStore remembers the intro was seen', () async {
    final d = await Directory.systemTemp.createTemp('onb');
    addTearDown(() => d.delete(recursive: true));
    final store = OnboardingStore(Directory('${d.path}/nested'));
    expect(await store.seen, isFalse);
    await store.markSeen();
    expect(await store.seen, isTrue);
    expect(await OnboardingStore(Directory('${d.path}/nested')).seen, isTrue);
  });

  Widget host(VoidCallback done, {double scale = 1}) => MaterialApp(
        theme: buildTheme(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale), size: const Size(360, 640)),
          child: OnboardingPage(onDone: done),
        ),
      );

  testWidgets('walks through all pages then calls onDone', (t) async {
    var done = 0;
    await t.pumpWidget(host(() => done++));
    expect(find.text('Turn a room into a 3D model'), findsOneWidget);
    await t.tap(find.text('Next'));
    await t.pumpAndSettle();
    expect(find.text('Let Auto take the photos'), findsOneWidget);
    await t.tap(find.text('Next'));
    await t.pumpAndSettle();
    expect(find.text('Your photos stay yours'), findsOneWidget);
    expect(done, 0);
    await t.tap(find.text('Get started'));
    expect(done, 1);
  });

  testWidgets('Skip calls onDone', (t) async {
    var done = 0;
    await t.pumpWidget(host(() => done++));
    await t.tap(find.text('Skip'));
    expect(done, 1);
  });

  testWidgets('does not overflow at 2x text on a small screen', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(host(() {}, scale: 2));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
