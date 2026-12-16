import 'dart:convert';
import 'dart:io';

/// Length units a person can read a measurement in.
enum Units { metric, imperial }

/// Turns distances in the model's own (arbitrary) units into real lengths.
///
/// Photo reconstruction has no absolute scale: a room can come out 1.7 or 40 "units" wide.
/// One known length ([calibrate]) fixes that for the whole model. Until then [factor] is null
/// and distances are shown as unscaled numbers, never as metres.
class MeasureScale {
  const MeasureScale({this.factor, this.units = Units.metric});

  /// Metres per model unit, or null when the scale has not been set.
  final double? factor;
  final Units units;

  bool get calibrated => factor != null;

  /// The scale after the user says the model distance [raw] is really [meters] long.
  MeasureScale calibrate(double raw, double meters) {
    if (!(raw > 0) || !(meters > 0) || raw.isNaN || meters.isNaN || raw.isInfinite || meters.isInfinite) return this;
    return MeasureScale(factor: meters / raw, units: units);
  }

  MeasureScale withUnits(Units u) => MeasureScale(factor: factor, units: u);
  MeasureScale reset() => MeasureScale(units: units);

  /// Metres for a raw model distance, or null while uncalibrated.
  double? meters(double raw) => factor == null ? null : raw * factor!;

  /// "2.43 m", "48 cm", "8 ft 0 in", or "2.31 (not to scale)" before calibration.
  String format(double raw) {
    final m = meters(raw);
    if (m == null) return '${_sig(raw)} (not to scale)';
    return units == Units.metric ? formatMetric(m) : formatImperial(m);
  }

  static String _sig(double v) => v >= 100 ? v.toStringAsFixed(0) : v >= 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(2);

  static String formatMetric(double m) {
    if (m < 0.01) return '${(m * 1000).round()} mm';
    if (m < 1) return '${(m * 100).toStringAsFixed(m < 0.1 ? 1 : 0)} cm';
    return '${m.toStringAsFixed(2)} m';
  }

  static String formatImperial(double m) {
    final totalIn = m / 0.0254;
    if (totalIn < 12) return '${totalIn.toStringAsFixed(1)} in';
    var ft = totalIn ~/ 12;
    var inch = (totalIn - ft * 12).round();
    if (inch == 12) {
      ft += 1;
      inch = 0;
    }
    return '$ft ft $inch in';
  }

  Map<String, dynamic> toJson() => {'factor': factor, 'units': units.name};

  factory MeasureScale.fromJson(Map<String, dynamic> j) {
    final f = (j['factor'] as num?)?.toDouble();
    return MeasureScale(
      factor: f != null && f > 0 && f.isFinite ? f : null,
      units: j['units'] == 'imperial' ? Units.imperial : Units.metric,
    );
  }

  /// Per-model scale, kept next to the model file. Missing or damaged file means "not set".
  static Future<MeasureScale> load(File model) async {
    try {
      return MeasureScale.fromJson(jsonDecode(await File('${model.path}.scale.json').readAsString()) as Map<String, dynamic>);
    } catch (_) {
      return const MeasureScale();
    }
  }

  Future<void> save(File model) async {
    try {
      await File('${model.path}.scale.json').writeAsString(jsonEncode(toJson()), flush: true);
    } catch (_) {
      // Not being able to remember the scale must never get in the way of measuring.
    }
  }
}

/// Reads a length typed by a person into metres. Accepts 2.4, 2,4, 240 cm, 2.4m, 8 ft, 8'4", 5 ft 3 in.
/// A bare number uses [fallback]. Returns null when it is not a positive length.
double? parseLength(String input, Units fallback) {
  var s = input.trim().toLowerCase().replaceAll(',', '.');
  if (s.isEmpty) return null;
  final feetInches = RegExp(r"""^(\d+(?:\.\d+)?)\s*(?:ft|feet|foot|')\s*(?:(\d+(?:\.\d+)?)\s*(?:in|inch|inches|")?)?$""").firstMatch(s);
  if (feetInches != null) {
    final ft = double.parse(feetInches.group(1)!);
    final inch = double.tryParse(feetInches.group(2) ?? '') ?? 0;
    final m = (ft * 12 + inch) * 0.0254;
    return m > 0 ? m : null;
  }
  final one = RegExp(r"""^(\d+(?:\.\d+)?)\s*(mm|cm|m|meters?|metres?|in|inch|inches|"|ft|feet|foot|')?$""").firstMatch(s);
  if (one == null) return null;
  final v = double.parse(one.group(1)!);
  final factor = switch (one.group(2)) {
    'mm' => 0.001,
    'cm' => 0.01,
    'm' || 'meter' || 'meters' || 'metre' || 'metres' => 1.0,
    'in' || 'inch' || 'inches' || '"' => 0.0254,
    'ft' || 'feet' || 'foot' || "'" => 0.3048,
    _ => fallback == Units.metric ? 1.0 : 0.3048,
  };
  final m = v * factor;
  return m > 0 ? m : null;
}
