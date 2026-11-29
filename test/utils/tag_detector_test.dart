import 'dart:math' as math;

import 'package:app/utils/tag_point.dart';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:app/utils/tag_detector.dart';
import 'package:app/utils/tag_scale.dart';

/// The detector is tested on a **synthetic frame rendered through a known projection**,
/// not on a photo. A photo would tell us it works once; this tells us *how far off* it
/// is, and it keeps working when the phone is not plugged in.
///
/// What this does not prove: real-camera behaviour (lens distortion, glare, blur, a
/// marker that is not perfectly flat). Those need the device and a printed marker — the
/// part of the prototype that cannot be done from here.
void main() {
  const tagMm = 100.0;
  const borderMm = 12.0;

  // Floor millimetres → image pixels: a plausible hand-held view, tag rotated slightly
  // and tilted so the perspective term is real (g, h ≠ 0).
  const h = [
    [1.9, 0.08, 120.0],
    [0.05, 1.8, 260.0],
    [0.00025, 0.00018, 1.0],
  ];

  TagPoint project(double xMm, double yMm) {
    final w = h[2][0] * xMm + h[2][1] * yMm + h[2][2];
    return TagPoint(
      (h[0][0] * xMm + h[0][1] * yMm + h[0][2]) / w,
      (h[1][0] * xMm + h[1][1] * yMm + h[1][2]) / w,
    );
  }

  // Independent inverse, so the renderer does not lean on the class under test.
  List<double> invert3(List<List<double>> m) {
    final a = m[0][0], b = m[0][1], c = m[0][2];
    final d = m[1][0], e = m[1][1], f = m[1][2];
    final g = m[2][0], p = m[2][1], i = m[2][2];
    final det = a * (e * i - f * p) - b * (d * i - f * g) + c * (d * p - e * g);
    return [
      (e * i - f * p) / det,
      (c * p - b * i) / det,
      (b * f - c * e) / det,
      (f * g - d * i) / det,
      (a * i - c * g) / det,
      (c * d - a * f) / det,
      (d * p - e * g) / det,
      (b * g - a * p) / det,
      (a * e - b * d) / det,
    ];
  }

  final inv = invert3(h);
  TagPoint unproject(double px, double py) {
    final w = inv[6] * px + inv[7] * py + inv[8];
    return TagPoint(
      (inv[0] * px + inv[1] * py + inv[2]) / w,
      (inv[3] * px + inv[4] * py + inv[5]) / w,
    );
  }

  /// A printed marker: black border ring around a white interior with an asymmetric
  /// bit pattern, which is what a real ArUco/AprilTag looks like to this detector.
  const bits = <int>[
    1, 0, 0, 1, //
    0, 1, 0, 0, //
    1, 1, 0, 0, //
    0, 0, 1, 1, //
  ];

  bool isInk(double x, double y) {
    if (x < 0 || y < 0 || x > tagMm || y > tagMm) return false;
    if (x <= borderMm ||
        y <= borderMm ||
        x >= tagMm - borderMm ||
        y >= tagMm - borderMm) {
      return true;
    }
    final cell = (tagMm - 2 * borderMm) / 4;
    final cx = ((x - borderMm) / cell).floor().clamp(0, 3);
    final cy = ((y - borderMm) / cell).floor().clamp(0, 3);
    return bits[cy * 4 + cx] == 1;
  }

  GrayFrame render({
    int width = 1000,
    int height = 800,
    bool filledSquare = false,
    int noise = 0,
  }) {
    final pixels = Uint8List(width * height);
    var seed = 12345;

    for (var py = 0; py < height; py++) {
      for (var px = 0; px < width; px++) {
        // 2×2 supersampling: real camera pixels are never crisply black or white.
        var inkHits = 0;
        for (final sub in const [0.25, 0.75]) {
          for (final subY in const [0.25, 0.75]) {
            final floor = unproject(px + sub, py + subY);
            final ink = filledSquare
                ? (floor.x >= 0 &&
                      floor.y >= 0 &&
                      floor.x <= tagMm &&
                      floor.y <= tagMm)
                : isInk(floor.x, floor.y);
            if (ink) inkHits++;
          }
        }
        var value = (255 * (4 - inkHits) / 4).round();
        if (noise > 0) {
          seed = (seed * 1103515245 + 12345) & 0x7fffffff;
          value += (seed % (2 * noise + 1)) - noise;
        }
        pixels[py * width + px] = value.clamp(0, 255);
      }
    }
    return GrayFrame(width, height, pixels);
  }

  test('finds a projected marker and measures a shoe on its plane to 2%', () {
    final frame = render(noise: 3);
    final detector = const TagDetector();
    final quad = detector.detectBest(frame);

    expect(quad, isNotNull, reason: 'the marker ring should be found');

    // Corners within a couple of pixels of where the projection actually put them.
    final expected = [
      project(0, 0),
      project(tagMm, 0),
      project(tagMm, tagMm),
      project(0, tagMm),
    ];
    for (final e in expected) {
      final nearest = quad!.corners
          .map((c) => (c - e).distance)
          .reduce((a, b) => math.min(a, b));
      expect(
        nearest,
        lessThan(2.5),
        reason: 'corner near $e is $nearest px off',
      );
    }

    final scale = PlanarScale.fromTagQuad(
      corners: quad!.corners,
      tagEdgeMm: tagMm,
    );
    expect(scale.isUsable, isTrue);

    // A 260 mm heel-to-toe span whose endpoints both sit outside the marker.
    final heel = project(40, -30);
    final toe = project(40, 230);
    final measured = scale.lengthMm(heel, toe);

    expect(measured, closeTo(260, 260 * 0.02));
  });

  test(
    'rejects a solid dark square — the marker is a ring, not a rectangle',
    () {
      final frame = render(filledSquare: true);
      expect(const TagDetector().detectBest(frame), isNull);
    },
  );

  test('a blank frame produces nothing rather than a guess', () {
    final frame = GrayFrame(
      320,
      240,
      Uint8List(320 * 240)..fillRange(0, 320 * 240, 240),
    );
    expect(const TagDetector().detectBest(frame), isNull);
  });
}
