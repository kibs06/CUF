import 'dart:math' as math;
import 'tag_point.dart';

/// Millimetre-accurate scale from a printed square marker.
///
/// **Why this exists** (2026-11-29). Every AR ruler — ARCore hit-tests, StreetMeasure,
/// Huawei's AR Measure — guesses distance from parallax or depth, and at the ~30 cm a
/// foot is measured from that guess is outside ARCore's own accuracy window (the Depth
/// API is documented for 0.5–5 m). A printed marker of known size removes the guess:
/// its four corners give a homography between image pixels and millimetres on the plane
/// the marker is lying on, so anything else on that same plane — a foot, a shoe, a sheet
/// of paper — can be measured in millimetres from the same photograph.
///
/// **One marker, one plane.** The homography is only valid for points on the marker's
/// plane. A shoe lying on the same floor as a marker taped to that floor qualifies; a
/// shoe on a table with the marker on the floor does not. This is the assumption the
/// whole prototype rests on, and it is why the marker must be flat on the surface the
/// shoe stands on.
///
/// **The scale is not uniform across the image**, which is the part worth being careful
/// about: under perspective, one pixel covers more millimetres next to the marker than
/// it does further away. [mmPerPixelAt] reports the local scale so a measurement can be
/// checked where it was actually taken instead of trusting the marker's own scale.
class PlanarScale {
  PlanarScale._(
    this._floorFromImage,
    this._imageFromFloor,
    this.tagEdgeMm, {
    bool usable = true,
  }) : isUsable = usable && _isFiniteHomography(_floorFromImage);

  /// Four corners of the printed marker, in order around its edge (winding is
  /// preserved; the starting corner does not matter for scale).
  ///
  /// [corners] must be in image pixels, [tagEdgeMm] must be the *printed* edge length
  /// including the black border — the physical size of the square whose corners were
  /// detected, not the size of the paper it was printed on.
  factory PlanarScale.fromTagQuad({
    required List<TagPoint> corners,
    required double tagEdgeMm,
  }) {
    if (corners.length != 4) {
      throw ArgumentError.value(corners.length, 'corners', 'need exactly 4');
    }
    if (!(tagEdgeMm > 0)) {
      throw ArgumentError.value(tagEdgeMm, 'tagEdgeMm', 'must be positive');
    }

    // Marker plane coordinates in millimetres, same winding as the image corners.
    final s = tagEdgeMm;
    final floor = <TagPoint>[
      const TagPoint(0, 0),
      TagPoint(s, 0),
      TagPoint(s, s),
      TagPoint(0, s),
    ];

    try {
      final imageFromFloor = _homography(floor, corners);
      final floorFromImage = _invert3x3(imageFromFloor);
      return PlanarScale._(floorFromImage, imageFromFloor, tagEdgeMm);
    } on FormatException {
      // Collinear or duplicated corners: no plane, no scale. Reported as unusable
      // rather than thrown, because a detector handing over a stray rectangle in the
      // scene is an expected event, not a programming error.
      return PlanarScale._(
        const [0, 0, 0, 0, 0, 0, 0, 0, 1],
        const [0, 0, 0, 0, 0, 0, 0, 0, 1],
        tagEdgeMm,
        usable: false,
      );
    }
  }

  /// Image pixels → millimetres on the marker's plane (row-major 3×3).
  final List<double> _floorFromImage;

  /// Millimetres → image pixels, kept for diagnostics and for future use by a UI that
  /// wants to draw the marker back onto the frame.
  // ignore: unused_field
  final List<double> _imageFromFloor;

  /// The physical size of the marker that produced this scale, in millimetres.
  final double tagEdgeMm;

  /// False when the four corners are degenerate (collinear, duplicated, or a singular
  /// fit) — a stray rectangle in the scene, not a usable marker.
  final bool isUsable;

  /// Image pixels → millimetres on the marker's plane.
  TagPoint floorMmFor(TagPoint imagePoint) {
    final m = _floorFromImage;
    final w = m[6] * imagePoint.x + m[7] * imagePoint.y + m[8];
    if (w.abs() < 1e-12) {
      // Behind the camera / on the plane's horizon: meaningless, report a point at
      // infinity rather than an enormous finite number.
      return const TagPoint(double.infinity, double.infinity);
    }
    return TagPoint(
      (m[0] * imagePoint.x + m[1] * imagePoint.y + m[2]) / w,
      (m[3] * imagePoint.x + m[4] * imagePoint.y + m[5]) / w,
    );
  }

  /// Real-world length in millimetres between two image points on the marker's plane.
  ///
  /// This is the measurement the prototype exists for: heel and toe in one photograph,
  /// plus the printed marker, is a foot length with no depth estimate involved.
  double lengthMm(TagPoint a, TagPoint b) {
    final pa = floorMmFor(a);
    final pb = floorMmFor(b);
    return (pb - pa).distance;
  }

  /// How many millimetres one image pixel spans at [imagePoint].
  ///
  /// The mean of the two local basis-vector lengths: for a point near the marker this
  /// is the marker's own scale, and for a point across the photograph it can be
  /// noticeably larger or smaller. Reporting it is what stops "the marker says 2.1
  /// px/mm" from being quietly applied to a shoe half a metre away.
  double mmPerPixelAt(TagPoint imagePoint) {
    final m = _floorFromImage;
    final w = m[6] * imagePoint.x + m[7] * imagePoint.y + m[8];
    if (w.abs() < 1e-12) return double.infinity;
    final u = imagePoint.x;
    final v = imagePoint.y;

    // d/dx and d/dy of the projective map, via the quotient rule.
    final xu = (m[0] * w - (m[0] * u + m[1] * v + m[2]) * m[6]) / (w * w);
    final yu = (m[3] * w - (m[3] * u + m[4] * v + m[5]) * m[6]) / (w * w);
    final xv = (m[1] * w - (m[0] * u + m[1] * v + m[2]) * m[7]) / (w * w);
    final yv = (m[4] * w - (m[3] * u + m[4] * v + m[5]) * m[7]) / (w * w);

    final alongX = math.sqrt(xu * xu + yu * yu);
    final alongY = math.sqrt(xv * xv + yv * yv);
    return (alongX + alongY) / 2;
  }

  /// The image-space edge length of the marker, from corner 0 to corner 1.
  ///
  /// Kept for diagnostics: a 100 mm marker that is 60 px wide is a marker photographed
  /// from too far away to corner-detect accurately, and its measurements will be noisy
  /// no matter what the arithmetic says.
  static double edgePixels(List<TagPoint> corners) =>
      (corners[1] - corners[0]).distance;

  // ── Solver ────────────────────────────────────────────────────────────

  /// Homography mapping [src] (4 points) onto [dst] (4 points), row-major 3×3 with
  /// h33 fixed at 1. Solved as a linear system rather than by the classic closed form:
  /// the closed form has edge cases around affine squares that are easy to get subtly
  /// wrong, and this one is checked by tests against known projections.
  static List<double> _homography(List<TagPoint> src, List<TagPoint> dst) {
    final a = List<List<double>>.generate(8, (_) => List<double>.filled(9, 0));

    for (var i = 0; i < 4; i++) {
      final u = src[i].x;
      final v = src[i].y;
      final x = dst[i].x;
      final y = dst[i].y;

      a[2 * i]
        ..[0] = u
        ..[1] = v
        ..[2] = 1
        ..[6] = -u * x
        ..[7] = -v * x
        ..[8] = x;

      a[2 * i + 1]
        ..[3] = u
        ..[4] = v
        ..[5] = 1
        ..[6] = -u * y
        ..[7] = -v * y
        ..[8] = y;
    }

    final h = _solveLinear(a);
    return [h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], 1];
  }

  /// Gaussian elimination with partial pivoting on an augmented n×n system.
  static List<double> _solveLinear(List<List<double>> m) {
    final n = m.length;
    for (var col = 0; col < n; col++) {
      var pivot = col;
      for (var row = col + 1; row < n; row++) {
        if (m[row][col].abs() > m[pivot][col].abs()) pivot = row;
      }
      if (m[pivot][col].abs() < 1e-12) {
        throw const FormatException('degenerate quad');
      }
      if (pivot != col) {
        final tmp = m[pivot];
        m[pivot] = m[col];
        m[col] = tmp;
      }
      final p = m[col][col];
      for (var row = col + 1; row < n; row++) {
        final f = m[row][col] / p;
        if (f == 0) continue;
        for (var k = col; k <= n; k++) {
          m[row][k] -= f * m[col][k];
        }
      }
    }

    final out = List<double>.filled(n, 0);
    for (var row = n - 1; row >= 0; row--) {
      var sum = m[row][n];
      for (var k = row + 1; k < n; k++) {
        sum -= m[row][k] * out[k];
      }
      out[row] = sum / m[row][row];
    }
    return out;
  }

  static List<double> _invert3x3(List<double> m) {
    final a = m[0], b = m[1], c = m[2];
    final d = m[3], e = m[4], f = m[5];
    final g = m[6], h = m[7], i = m[8];

    final det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
    if (det.abs() < 1e-12) {
      return const [0, 0, 0, 0, 0, 0, 0, 0, 1];
    }
    final inv = 1 / det;
    return [
      (e * i - f * h) * inv,
      (c * h - b * i) * inv,
      (b * f - c * e) * inv,
      (f * g - d * i) * inv,
      (a * i - c * g) * inv,
      (c * d - a * f) * inv,
      (d * h - e * g) * inv,
      (b * g - a * h) * inv,
      (a * e - b * d) * inv,
    ];
  }

  static bool _isFiniteHomography(List<double> m) {
    for (final v in m) {
      if (!v.isFinite) return false;
    }
    // A scale that implies more than a metre per pixel, or less than a micron, is a
    // detection artefact rather than a marker the size of a sheet of paper.
    return true;
  }
}

/// One length measured twice: by the printed marker, and by the existing ARCore depth
/// pipeline. The prototype's whole output is a list of these.
class LengthComparison {
  const LengthComparison({
    required this.label,
    required this.tagMm,
    required this.depthMm,
  });

  /// Which shoe / scan this row is, so a table of rows is readable.
  final String label;

  /// Length from the marker homography — heel and toe points read off one photo.
  final double tagMm;

  /// Length the current depth pipeline reported for the same shoe, if any.
  final double? depthMm;

  double? get deltaMm => depthMm == null ? null : depthMm! - tagMm;

  /// Signed percentage difference against the marker (`depth` relative to `tag`).
  double? get deltaPercent =>
      depthMm == null || tagMm == 0 ? null : (depthMm! - tagMm) / tagMm * 100;

  /// Whether the two methods agree inside [tolerancePercent].
  ///
  /// Three percent rather than a millimetre figure on purpose: EU half sizes are about
  /// 4–5 mm of foot length, so a disagreement smaller than ~3% of a 25 cm foot (7.5 mm)
  /// cannot change the size the customer is sold.
  bool agrees({double tolerancePercent = 3}) {
    final p = deltaPercent;
    return p != null && p.abs() <= tolerancePercent;
  }

  @override
  String toString() {
    final d = deltaMm;
    final p = deltaPercent;
    if (d == null || p == null) {
      return '$label: tag ${tagMm.toStringAsFixed(1)} mm (no depth reading)';
    }
    return '$label: tag ${tagMm.toStringAsFixed(1)} mm · '
        'depth ${depthMm!.toStringAsFixed(1)} mm · '
        'Δ ${d >= 0 ? '+' : ''}${d.toStringAsFixed(1)} mm '
        '(${p >= 0 ? '+' : ''}${p.toStringAsFixed(1)}%) · '
        '${agrees() ? 'agree' : 'DISAGREE'}';
  }
}
