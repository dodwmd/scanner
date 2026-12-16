import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/theme.dart';
import 'package:scanner_app/viewer/measure.dart';
import 'package:scanner_app/viewer/model_page.dart';

Widget host(Widget child) => MaterialApp(theme: buildTheme(), home: Scaffold(body: child));

void main() {
  group('MeasurePanel', () {
    Future<void> pump(WidgetTester t, {int points = 0, bool missed = false, String? text, bool calibrated = false}) =>
        t.pumpWidget(host(MeasurePanel(
          points: points,
          missed: missed,
          text: text,
          calibrated: calibrated,
          onSetScale: text == null ? null : () {},
          onClear: points == 0 ? null : () {},
        )));

    testWidgets('walks the user through two taps', (t) async {
      await pump(t);
      expect(find.text('Tap the first point on the model.'), findsOneWidget);
      await pump(t, points: 1);
      expect(find.text('Tap the second point.'), findsOneWidget);
      await pump(t, missed: true);
      expect(find.textContaining('did not land'), findsOneWidget);
    });

    testWidgets('says a result is not to scale until the scale is set', (t) async {
      await pump(t, points: 2, text: '2.31 (not to scale)');
      expect(find.text('2.31 (not to scale)'), findsOneWidget);
      expect(find.textContaining('no real size yet'), findsOneWidget);
      expect(find.text('Set scale'), findsOneWidget);
      await pump(t, points: 2, text: '2.40 m', calibrated: true);
      expect(find.textContaining('no real size yet'), findsNothing);
      expect(find.text('Change scale'), findsOneWidget);
      expect(find.textContaining('not a survey'), findsOneWidget); // always says it is an estimate
    });
  });

  group('ScaleDialog', () {
    Future<MeasureScale?> run(WidgetTester t, String typed, {MeasureScale scale = const MeasureScale(), double raw = 1.4}) async {
      MeasureScale? result;
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async => result = await showDialog<MeasureScale>(context: c, builder: (_) => ScaleDialog(raw: raw, scale: scale)),
            child: const Text('open'),
          ),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), typed);
      await t.tap(find.widgetWithText(TextButton, 'Set scale'));
      await t.pumpAndSettle();
      return result;
    }

    testWidgets('a typed length becomes the scale', (t) async {
      final s = await run(t, '2.8 m');
      expect(s!.factor, closeTo(2.0, 1e-9)); // 1.4 model units are really 2.8 m
      expect(s.format(1.4), '2.80 m');
    });

    testWidgets('feet and inches are understood', (t) async {
      final s = await run(t, "8' 2\"");
      expect(s!.meters(1.4), closeTo(2.4892, 1e-4));
    });

    testWidgets('rubbish is refused and the dialog stays open', (t) async {
      final s = await run(t, 'about this long');
      expect(s, isNull);
      expect(find.textContaining('Enter a length'), findsOneWidget);
    });

    testWidgets('an existing scale can be reset', (t) async {
      MeasureScale? result;
      await t.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async =>
                result = await showDialog<MeasureScale>(context: c, builder: (_) => const ScaleDialog(raw: 1, scale: MeasureScale(factor: 3))),
            child: const Text('open'),
          ),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Reset'));
      await t.pumpAndSettle();
      expect(result!.calibrated, isFalse);
    });
  });
}
