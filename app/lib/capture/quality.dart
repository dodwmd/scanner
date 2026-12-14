import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Below this Laplacian variance (at ~512px) a frame is flagged as likely blurry.
/// Heuristic, not calibrated: scene texture changes the scale, so treat it as a hint.
const double kBlurWarnThreshold = 60;

/// Variance of the Laplacian of a grayscale, downscaled copy. Higher = sharper.
double laplacianVariance(img.Image src, {int maxSide = 512}) {
  var im = src;
  if (math.max(im.width, im.height) > maxSide) {
    im = im.width >= im.height
        ? img.copyResize(im, width: maxSide, interpolation: img.Interpolation.average)
        : img.copyResize(im, height: maxSide, interpolation: img.Interpolation.average);
  }
  final g = img.grayscale(im);
  final w = g.width, h = g.height;
  if (w < 3 || h < 3) return 0;
  double sum = 0, sumSq = 0;
  var n = 0;
  num px(int x, int y) => g.getPixel(x, y).r;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final l = px(x - 1, y) + px(x + 1, y) + px(x, y - 1) + px(x, y + 1) - 4 * px(x, y);
      sum += l;
      sumSq += l * l;
      n++;
    }
  }
  final mean = sum / n;
  return sumSq / n - mean * mean;
}

/// Decode JPEG bytes and score sharpness. Runs in an isolate (decoding a 12MP JPEG blocks the UI).
Future<BlurResult> scoreJpeg(Uint8List bytes) => compute(_score, bytes);

class BlurResult {
  const BlurResult(this.score, this.width, this.height);
  final double score;
  final int width, height;
  bool get isBlurry => score < kBlurWarnThreshold;
}

BlurResult _score(Uint8List bytes) {
  final im = img.decodeJpg(bytes);
  if (im == null) return const BlurResult(0, 0, 0);
  return BlurResult(laplacianVariance(im), im.width, im.height);
}
