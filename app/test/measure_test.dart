import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scanner_app/viewer/measure.dart';

void main() {
  group('scale', () {
    test('uncalibrated distances are never shown as real lengths', () {
      const s = MeasureScale();
      expect(s.calibrated, isFalse);
      expect(s.meters(2.0), isNull);
      expect(s.format(2.314), '2.31 (not to scale)');
    });

    test('one known length fixes the whole model', () {
      final s = const MeasureScale().calibrate(1.7, 3.4); // model is half size
      expect(s.factor, 2.0);
      expect(s.meters(0.5), 1.0);
      expect(s.format(1.2), '2.40 m');
    });

    test('nonsense calibration is ignored', () {
      const s = MeasureScale(factor: 2);
      expect(s.calibrate(0, 3).factor, 2);
      expect(s.calibrate(3, -1).factor, 2);
      expect(s.calibrate(double.nan, 1).factor, 2);
      expect(s.calibrate(1, double.infinity).factor, 2);
    });

    test('formats metric and imperial', () {
      expect(MeasureScale.formatMetric(0.004), '4 mm');
      expect(MeasureScale.formatMetric(0.05), '5.0 cm');
      expect(MeasureScale.formatMetric(0.48), '48 cm');
      expect(MeasureScale.formatMetric(4.0), '4.00 m');
      expect(MeasureScale.formatImperial(0.05), '2.0 in');
      expect(MeasureScale.formatImperial(2.4384), '8 ft 0 in');
      expect(MeasureScale.formatImperial(2.4383), '8 ft 0 in'); // rounds up to the next foot, not "7 ft 12 in"
      expect(const MeasureScale(factor: 1, units: Units.imperial).format(4.0), '13 ft 1 in');
    });

    test('survives a round trip and a damaged file', () async {
      final dir = await Directory.systemTemp.createTemp('measure');
      addTearDown(() => dir.delete(recursive: true));
      final model = File('${dir.path}/m.glb');
      expect((await MeasureScale.load(model)).calibrated, isFalse);
      await const MeasureScale(factor: 0.25, units: Units.imperial).save(model);
      final back = await MeasureScale.load(model);
      expect(back.factor, 0.25);
      expect(back.units, Units.imperial);
      await File('${model.path}.scale.json').writeAsString('{not json');
      expect((await MeasureScale.load(model)).calibrated, isFalse);
      await File('${model.path}.scale.json').writeAsString('{"factor": -3}');
      expect((await MeasureScale.load(model)).calibrated, isFalse);
    });
  });

  group('parseLength', () {
    test('reads what people type', () {
      expect(parseLength('2.4', Units.metric), closeTo(2.4, 1e-9));
      expect(parseLength('2,4', Units.metric), closeTo(2.4, 1e-9));
      expect(parseLength('240 cm', Units.metric), closeTo(2.4, 1e-9));
      expect(parseLength('2.4m', Units.imperial), closeTo(2.4, 1e-9));
      expect(parseLength('8', Units.imperial), closeTo(2.4384, 1e-9));
      expect(parseLength('8 ft', Units.metric), closeTo(2.4384, 1e-9));
      expect(parseLength('''8'4"''', Units.metric), closeTo(2.5400, 1e-9));
      expect(parseLength('5 ft 3 in', Units.metric), closeTo(1.6002, 1e-9));
      expect(parseLength('30 in', Units.metric), closeTo(0.762, 1e-9));
      expect(parseLength('900 mm', Units.metric), closeTo(0.9, 1e-9));
    });

    test('rejects anything that is not a positive length', () {
      for (final bad in ['', ' ', 'abc', '0', '-2', '2 parsecs', '1.2.3', 'm']) {
        expect(parseLength(bad, Units.metric), isNull, reason: bad);
      }
    });
  });
}
