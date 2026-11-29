import 'dart:math' as math;
import 'tag_point.dart';
import 'dart:typed_data';

/// A single-channel image, the only thing the marker detector needs.
///
/// Deliberately not the `image` package's type: the detector is pure Dart over bytes
/// so it can run in a unit test on a synthetic frame, in the app on a camera frame, and
/// in the command-line comparison tool on a photo pulled off the phone — all through
/// the same code path.
class GrayFrame {
  GrayFrame(this.width, this.height, this.pixels)
    : assert(pixels.length == width * height, 'pixels must be w*h');

  final int width;
  final int height;
  final Uint8List pixels;

  int at(int x, int y) => pixels[y * width + x];
}

/// A square found in the frame: its four corners in order around the edge.
class TagQuad {
  const TagQuad({
    required this.corners,
    required this.areaPx,
    required this.fillRatio,
  });

  /// Ordered corners (consistent winding), sub-pixel where the edge fit succeeded.
  final List<TagPoint> corners;

  /// Area of the quad in pixels, used both for ranking and for "is it big enough".
  final double areaPx;

  /// How much of the quad the dark pixels fill. A printed marker is a black border
  /// around a white interior, so this lands near 0.2–0.5; a solid dark rectangle
  /// (a shadow, a door frame, a phone lying on the floor) fills almost all of it and
  /// is rejected, which is the detector's main defence against measuring the wrong thing.
  final double fillRatio;

  double get edgePx => (corners[1] - corners[0]).distance;
}

/// Finds a printed square marker in a greyscale frame, **without decoding its id**.
///
/// That is a deliberate scope decision for the prototype: a homography from a square of
/// known physical size needs only the four corners, and their order around the edge. It
/// does not need to know *which* ArUco or AprilTag id it is, because the marker here is
/// a ruler, not an identifier — one marker, printed once, measured once with calipers.
///
/// What it therefore does **not** protect against: another dark square of a different
/// size lying on the same surface. [TagQuad.fillRatio] plus the size the caller expects
/// ([minAreaFraction], and the mm-per-pixel sanity in `PlanarScale`) cover the common
/// cases; a scene with two similar markers needs id decoding, which is the next step if
/// this prototype graduates.
class TagDetector {
  const TagDetector({
    this.minAreaFraction = 0.002,
    this.maxAreaFraction = 0.6,
    this.windowDivisor = 16,
    this.darkBias = 8,
  });

  /// Anything smaller than this fraction of the frame is below the size where corner
  /// detection is trustworthy, and is ignored.
  final double minAreaFraction;

  /// Anything that fills more than this much of the frame is almost certainly not a
  /// printed marker lying on the floor.
  final double maxAreaFraction;

  /// Adaptive-threshold window, as a fraction of the shorter side.
  final int windowDivisor;

  /// How much darker than the local mean a pixel must be to count as ink.
  final int darkBias;

  /// The largest plausible marker, or null when the frame has none.
  TagQuad? detectBest(GrayFrame frame) {
    final quads = detect(frame);
    return quads.isEmpty ? null : quads.first;
  }

  /// All plausible markers, largest first.
  List<TagQuad> detect(GrayFrame frame) {
    final dark = _binarize(frame);
    final found = <TagQuad>[];
    final minArea = frame.width * frame.height * minAreaFraction;
    final maxArea = frame.width * frame.height * maxAreaFraction;

    final labels = Int32List(frame.width * frame.height)
      ..fillRange(0, frame.width * frame.height, 0);
    var nextLabel = 0;

    for (var y = 0; y < frame.height; y++) {
      for (var x = 0; x < frame.width; x++) {
        final idx = y * frame.width + x;
        if (dark[idx] == 0 || labels[idx] != 0) continue;

        nextLabel++;
        final component = _floodFill(frame, dark, labels, x, y, nextLabel);
        if (component.area < minArea || component.area > maxArea) continue;
        if (component.touchesBorder) continue;

        final quad = _quadFor(frame, labels, component, nextLabel);
        if (quad != null) found.add(quad);
      }
    }

    found.sort((a, b) => b.areaPx.compareTo(a.areaPx));
    return found;
  }

  // ── Threshold ─────────────────────────────────────────────────────────

  /// Adaptive threshold against the local mean, so a shadow across half the paper does
  /// not turn the marker into a blob. One integral image makes every window mean O(1).
  Uint8List _binarize(GrayFrame frame) {
    final w = frame.width;
    final h = frame.height;
    final integral = List<int>.filled((w + 1) * (h + 1), 0);

    for (var y = 0; y < h; y++) {
      var rowSum = 0;
      for (var x = 0; x < w; x++) {
        rowSum += frame.at(x, y);
        integral[(y + 1) * (w + 1) + (x + 1)] =
            integral[y * (w + 1) + (x + 1)] + rowSum;
      }
    }

    final radius = math.max(8, math.min(w, h) ~/ windowDivisor);
    final dark = Uint8List(w * h);

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final sum =
            integral[(y1 + 1) * (w + 1) + (x1 + 1)] -
            integral[y0 * (w + 1) + (x1 + 1)] -
            integral[(y1 + 1) * (w + 1) + x0] +
            integral[y0 * (w + 1) + x0];
        final count = (x1 - x0 + 1) * (y1 - y0 + 1);
        final mean = sum / count;
        dark[y * w + x] = frame.at(x, y) < mean - darkBias ? 1 : 0;
      }
    }
    return dark;
  }

  // ── Components ────────────────────────────────────────────────────────

  _Component _floodFill(
    GrayFrame frame,
    Uint8List dark,
    Int32List labels,
    int startX,
    int startY,
    int label,
  ) {
    final w = frame.width;
    final h = frame.height;
    final stack = <int>[startY * w + startX];
    labels[startY * w + startX] = label;

    var area = 0;
    var minX = startX, maxX = startX, minY = startY, maxY = startY;
    var touchesBorder = false;

    while (stack.isNotEmpty) {
      final idx = stack.removeLast();
      final x = idx % w;
      final y = idx ~/ w;
      area++;

      if (x == 0 || y == 0 || x == w - 1 || y == h - 1) touchesBorder = true;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;

      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = x + dx;
          final ny = y + dy;
          if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
          final nIdx = ny * w + nx;
          if (dark[nIdx] == 0 || labels[nIdx] != 0) continue;
          labels[nIdx] = label;
          stack.add(nIdx);
        }
      }
    }

    return _Component(
      area: area,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
      touchesBorder: touchesBorder,
    );
  }

  // ── Contour → quad ────────────────────────────────────────────────────

  TagQuad? _quadFor(
    GrayFrame frame,
    Int32List labels,
    _Component component,
    int label,
  ) {
    final contour = _traceBoundary(frame, labels, component, label);
    if (contour.length < 16) return null;

    final approx = _simplifyClosed(contour);
    if (approx == null) return null;

    final refined = _refitCorners(contour, approx);
    if (refined == null) return null;

    final area = _polygonArea(refined);
    if (area <= 0) return null;

    final quadAreaFraction = area / (frame.width * frame.height);
    if (quadAreaFraction < minAreaFraction ||
        quadAreaFraction > maxAreaFraction) {
      return null;
    }

    final fill = component.area / area;
    if (fill < 0.10 || fill > 0.75) return null;

    if (!_isConvex(refined)) return null;

    final sides = <double>[
      for (var i = 0; i < 4; i++) (refined[(i + 1) % 4] - refined[i]).distance,
    ];
    final shortest = sides.reduce(math.min);
    final longest = sides.reduce(math.max);
    if (shortest < 8 || longest / shortest > 1.8) return null;

    if (!_anglesPlausible(refined)) return null;

    return TagQuad(corners: refined, areaPx: area, fillRatio: fill);
  }

  /// Moore-neighbour boundary trace of one component, starting at its topmost-then-
  /// leftmost pixel. Returns the outer boundary only — for a marker ring that is the
  /// black border's outside edge, which is exactly the square of known size.
  List<TagPoint> _traceBoundary(
    GrayFrame frame,
    Int32List labels,
    _Component component,
    int label,
  ) {
    final w = frame.width;
    final h = frame.height;

    var startX = -1;
    var startY = -1;
    outer:
    for (var y = component.minY; y <= component.maxY; y++) {
      for (var x = component.minX; x <= component.maxX; x++) {
        if (labels[y * w + x] == label) {
          startX = x;
          startY = y;
          break outer;
        }
      }
    }
    if (startX < 0) return const [];

    // Clockwise neighbour order starting from west.
    const dxs = [-1, -1, 0, 1, 1, 1, 0, -1];
    const dys = [0, -1, -1, -1, 0, 1, 1, 1];

    bool inside(int x, int y) =>
        x >= 0 && y >= 0 && x < w && y < h && labels[y * w + x] == label;

    final contour = <TagPoint>[TagPoint(startX.toDouble(), startY.toDouble())];
    var cx = startX;
    var cy = startY;
    var dir = 0; // came from the west
    final maxSteps = 8 * (frame.width + frame.height) * 4;

    for (var step = 0; step < maxSteps; step++) {
      var found = false;
      for (var k = 0; k < 8; k++) {
        final d = (dir + k) % 8;
        final nx = cx + dxs[d];
        final ny = cy + dys[d];
        if (!inside(nx, ny)) continue;
        cx = nx;
        cy = ny;
        // Next scan starts from the pixel we just came from.
        dir = (d + 5) % 8;
        contour.add(TagPoint(cx.toDouble(), cy.toDouble()));
        found = true;
        break;
      }
      if (!found) break;
      if (cx == startX && cy == startY && contour.length > 8) break;
    }
    return contour;
  }

  /// Reduce a closed contour to four vertices, or null if it is not square-ish.
  List<TagPoint>? _simplifyClosed(List<TagPoint> contour) {
    // Split the closed loop at the point farthest from the start.
    var farIdx = 0;
    var farDist = -1.0;
    for (var i = 1; i < contour.length; i++) {
      final d = (contour[i] - contour.first).distanceSquared;
      if (d > farDist) {
        farDist = d;
        farIdx = i;
      }
    }

    final halfA = _douglasPeucker(contour.sublist(0, farIdx + 1), 2.0);
    final halfB = _douglasPeucker([
      ...contour.sublist(farIdx),
      contour.first,
    ], 2.0);

    var vertices = <TagPoint>[...halfA, ...halfB.sublist(1, halfB.length - 1)];

    // Loosen until there are four corners; a hard epsilon either keeps a rounded
    // corner as two points (five or more) or eats the marker (three).
    var epsilon = 3.0;
    while (vertices.length != 4 && epsilon <= 40) {
      final a = _douglasPeucker(contour.sublist(0, farIdx + 1), epsilon);
      final b = _douglasPeucker([
        ...contour.sublist(farIdx),
        contour.first,
      ], epsilon);
      vertices = <TagPoint>[...a, ...b.sublist(1, b.length - 1)];
      epsilon *= 1.35;
    }

    if (vertices.length != 4) return null;
    return vertices;
  }

  /// Refit each edge to the contour points that produced it (total least squares),
  /// then intersect neighbouring edges. The simplified vertices are integer pixels;
  /// the intersections put the corners back between pixels, which is what keeps a
  /// 100 mm marker from being 99 or 101 mm wide.
  List<TagPoint>? _refitCorners(
    List<TagPoint> contour,
    List<TagPoint> vertices,
  ) {
    var current = vertices;

    // Two passes: the first uses the simplified vertices, the second re-assigns points
    // using the refined corners. One pass leaves the lines biased by the corner pixels,
    // which is measurably worse (a projected marker was 6 px short at one corner).
    for (var pass = 0; pass < 2; pass++) {
      final segments = <List<TagPoint>>[[], [], [], []];
      for (final p in contour) {
        var best = 0;
        var bestDist = double.infinity;
        for (var i = 0; i < 4; i++) {
          final d = _distanceToSegment(p, current[i], current[(i + 1) % 4]);
          if (d < bestDist) {
            bestDist = d;
            best = i;
          }
        }

        // Trim both ends of each edge. Pixels within 20% of a corner belong to the
        // corner, not to the line: a marker's corners survive anti-aliasing as rounded
        // blobs, and including them tilts every edge inwards.
        final a = current[best];
        final b = current[(best + 1) % 4];
        final ab = b - a;
        final lengthSq = ab.distanceSquared;
        if (lengthSq == 0) continue;
        final t = ((p - a).x * ab.x + (p - a).y * ab.y) / lengthSq;
        if (t < 0.2 || t > 0.8) continue;
        segments[best].add(p);
      }

      if (segments.any((s) => s.length < 5)) return null;

      final lines = <_Line>[];
      for (final segment in segments) {
        final line = _fitLine(segment);
        if (line == null) return null;
        lines.add(line);
      }

      final corners = <TagPoint>[];
      for (var i = 0; i < 4; i++) {
        final a = lines[(i + 3) % 4];
        final b = lines[i];
        final p = _intersect(a, b);
        if (p == null) return null;
        corners.add(p);
      }
      current = corners;
    }

    return current;
  }

  static double _distanceToSegment(TagPoint p, TagPoint a, TagPoint b) {
    final ab = b - a;
    final lengthSq = ab.distanceSquared;
    if (lengthSq == 0) return (p - a).distance;
    var t = ((p - a).x * ab.x + (p - a).y * ab.y) / lengthSq;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  /// Total least squares line through the points.
  _Line? _fitLine(List<TagPoint> points) {
    var mx = 0.0, my = 0.0;
    for (final p in points) {
      mx += p.x;
      my += p.y;
    }
    mx /= points.length;
    my /= points.length;

    var sxx = 0.0, syy = 0.0, sxy = 0.0;
    for (final p in points) {
      final dx = p.x - mx;
      final dy = p.y - my;
      sxx += dx * dx;
      syy += dy * dy;
      sxy += dx * dy;
    }

    // Principal direction of the point cloud = direction of the line.
    final theta = 0.5 * math.atan2(2 * sxy, sxx - syy);
    final dir = TagPoint(math.cos(theta), math.sin(theta));
    if (!dir.x.isFinite || !dir.y.isFinite) return null;
    return _Line(TagPoint(mx, my), dir);
  }

  static TagPoint? _intersect(_Line a, _Line b) {
    final denom = a.dir.x * b.dir.y - a.dir.y * b.dir.x;
    if (denom.abs() < 1e-6) return null;
    final dx = b.point.x - a.point.x;
    final dy = b.point.y - a.point.y;
    final t = (dx * b.dir.y - dy * b.dir.x) / denom;
    final p = TagPoint(a.point.x + a.dir.x * t, a.point.y + a.dir.y * t);
    if (!p.x.isFinite || !p.y.isFinite) return null;
    return p;
  }

  static List<TagPoint> _douglasPeucker(List<TagPoint> points, double epsilon) {
    if (points.length < 3) return points;

    var maxDist = -1.0;
    var index = 0;
    for (var i = 1; i < points.length - 1; i++) {
      final d = _distanceToSegment(points[i], points.first, points.last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }

    if (maxDist <= epsilon) return [points.first, points.last];

    final left = _douglasPeucker(points.sublist(0, index + 1), epsilon);
    final right = _douglasPeucker(points.sublist(index), epsilon);
    return [...left.sublist(0, left.length - 1), ...right];
  }

  static double _polygonArea(List<TagPoint> pts) {
    var sum = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      sum += a.x * b.y - b.x * a.y;
    }
    return sum.abs() / 2;
  }

  static bool _isConvex(List<TagPoint> pts) {
    var sign = 0;
    for (var i = 0; i < 4; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % 4];
      final c = pts[(i + 2) % 4];
      final cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
      if (cross.abs() < 1e-6) continue;
      final s = cross > 0 ? 1 : -1;
      if (sign == 0) {
        sign = s;
      } else if (s != sign) {
        return false;
      }
    }
    return sign != 0;
  }

  static bool _anglesPlausible(List<TagPoint> pts) {
    for (var i = 0; i < 4; i++) {
      final prev = pts[(i + 3) % 4];
      final cur = pts[i];
      final next = pts[(i + 1) % 4];
      final v1 = prev - cur;
      final v2 = next - cur;
      final denom = v1.distance * v2.distance;
      if (denom == 0) return false;
      final cos = ((v1.x * v2.x + v1.y * v2.y) / denom).clamp(-1.0, 1.0);
      final degrees = math.acos(cos) * 180 / math.pi;
      if (degrees < 60 || degrees > 120) return false;
    }
    return true;
  }
}

class _Component {
  const _Component({
    required this.area,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.touchesBorder,
  });

  final int area;
  final int minX;
  final int minY;
  final int maxX;
  final int maxY;
  final bool touchesBorder;
}

class _Line {
  const _Line(this.point, this.dir);

  final TagPoint point;
  final TagPoint dir;
}
