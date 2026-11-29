import 'dart:math' as math;

/// A point in a two-dimensional space, in whatever unit the caller is working in.
///
/// Deliberately not `dart:ui`'s `Offset`: the marker maths and detector are used by the
/// Flutter app **and** by `tool/tag_measure.dart`, which runs under plain `dart run`
/// where `dart:ui` does not exist. Keeping the module Flutter-free is what lets a photo
/// pulled off the phone be measured on a laptop without starting the app.
class TagPoint {
  const TagPoint(this.x, this.y);

  final double x;
  final double y;

  TagPoint operator -(TagPoint other) => TagPoint(x - other.x, y - other.y);
  TagPoint operator +(TagPoint other) => TagPoint(x + other.x, y + other.y);
  TagPoint operator *(double factor) => TagPoint(x * factor, y * factor);

  double get distanceSquared {
    return x * x + y * y;
  }

  double get distance => math.sqrt(distanceSquared);

  bool get isFinite => x.isFinite && y.isFinite;

  @override
  String toString() =>
      'TagPoint(${x.toStringAsFixed(2)}, ${y.toStringAsFixed(2)})';

  @override
  bool operator ==(Object other) =>
      other is TagPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}
