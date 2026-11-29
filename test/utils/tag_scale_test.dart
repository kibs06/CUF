import 'dart:math' as math;

import 'package:app/utils/tag_point.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:app/utils/tag_scale.dart';

/// The marker homography is the whole point of this prototype, so it is tested against
/// projections whose answer is known exactly rather than against a screenshot: if the
/// arithmetic is wrong, no detector improvement can save the measurement.
void main() {
  group('PlanarScale from a marker quad', () {
    test('a fronto-parallel 100 mm marker gives 0.5 mm per pixel', () {
      final scale = PlanarScale.fromTagQuad(
        corners: const [
          TagPoint(100, 100),
          TagPoint(300, 100),
          TagPoint(300, 300),
          TagPoint(100, 300),
        ],
        tagEdgeMm: 100,
      );

      expect(scale.isUsable, isTrue);
      expect(scale.mmPerPixelAt(const TagPoint(200, 200)), closeTo(0.5, 1e-9));
      // 200 px along one edge of a 100 mm marker is 100 mm.
      expect(
        scale.lengthMm(const TagPoint(100, 100), const TagPoint(300, 100)),
        closeTo(100, 1e-6),
      );
      // And the diagonal is the diagonal.
      expect(
        scale.lengthMm(const TagPoint(100, 100), const TagPoint(300, 300)),
        closeTo(100 * math.sqrt2, 1e-6),
      );
    });

    test('a projected marker recovers distances away from the marker', () {
      // An arbitrary projective view of the marker's plane. Values are not from a real
      // camera; they only have to be projective, because the property under test is
      // "a homography fitted to the marker inverts the same projection the points were
      // made with".
      const h = [
        [1.5, 0.3, 40.0],
        [0.1, 1.2, 25.0],
        [0.0015, 0.0008, 1.0],
      ];
      TagPoint project(double xMm, double yMm) {
        final w = h[2][0] * xMm + h[2][1] * yMm + h[2][2];
        return TagPoint(
          (h[0][0] * xMm + h[0][1] * yMm + h[0][2]) / w,
          (h[1][0] * xMm + h[1][1] * yMm + h[1][2]) / w,
        );
      }

      final scale = PlanarScale.fromTagQuad(
        corners: [
          project(0, 0),
          project(100, 0),
          project(100, 100),
          project(0, 100),
        ],
        tagEdgeMm: 100,
      );

      // Heel and toe 260 mm apart on the marker's plane, both well outside the marker.
      final heel = project(40, -50);
      final toe = project(40, 210);

      expect(scale.lengthMm(heel, toe), closeTo(260, 0.05));
    });

    test('the local scale changes across the image, and says so', () {
      final scale = PlanarScale.fromTagQuad(
        corners: const [
          TagPoint(200, 200),
          TagPoint(400, 190),
          TagPoint(410, 390),
          TagPoint(190, 400),
        ],
        tagEdgeMm: 120,
      );

      final near = scale.mmPerPixelAt(const TagPoint(300, 300));
      // Far above the marker in the image, where a foot would be if the phone is tilted.
      final far = scale.mmPerPixelAt(const TagPoint(300, 900));

      expect(near, greaterThan(0));
      expect(
        (near - far).abs(),
        greaterThan(1e-4),
        reason: 'a non-planar cost-free assumption would hide this',
      );
    });

    test('a degenerate quad is reported rather than silently measured', () {
      final scale = PlanarScale.fromTagQuad(
        corners: const [
          TagPoint(10, 10),
          TagPoint(20, 10),
          TagPoint(30, 10),
          TagPoint(40, 10),
        ],
        tagEdgeMm: 100,
      );

      // Collinear corners cannot define a plane; either the fit is flagged unusable or
      // every distance it reports is non-finite. It must not invent a number.
      final length = scale.lengthMm(
        const TagPoint(10, 10),
        const TagPoint(40, 10),
      );
      expect(scale.isUsable && length.isFinite, isFalse);
    });
  });

  group('LengthComparison', () {
    test('agreement is judged in percent, with the size-step reasoning', () {
      const close = LengthComparison(label: 'Shoe A', tagMm: 262, depthMm: 258);
      final far = const LengthComparison(
        label: 'Shoe B',
        tagMm: 262,
        depthMm: 300,
      );

      expect(close.deltaMm, closeTo(-4, 1e-9));
      expect(close.deltaPercent, closeTo(-1.527, 0.01));
      expect(close.agrees(), isTrue);
      expect(far.agrees(), isFalse);
    });

    test('a row with no depth reading is not called an agreement', () {
      const row = LengthComparison(label: 'Shoe C', tagMm: 250, depthMm: null);

      expect(row.deltaMm, isNull);
      expect(row.deltaPercent, isNull);
      expect(row.agrees(), isFalse);
      expect(row.toString(), contains('no depth reading'));
    });
  });
}
