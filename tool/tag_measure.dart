// Measures shoe/foot length from a photo that contains the printed calibration marker,
// and puts that number beside the ARCore depth result for the same shoe.
//
//   # one shoe, points given directly
//   dart run tool/tag_measure.dart --image photo.jpg --tag-mm 99.2 \
//     --heel 412,910 --toe 409,1320 --depth-mm 258 --label "Shoe A"
//
//   # several shoes in one run
//   dart run tool/tag_measure.dart --image photo.jpg --tag-mm 99.2 --cases shoes.json
//
// cases.json:
//   [{"label":"Shoe A","heel":[412,910],"toe":[409,1320],"depthMm":258},
//    {"label":"Shoe B","heel":[120,940],"toe":[118,1330]}]
//
// Coordinates are **image pixels**, origin top-left, as printed by any image viewer.
// `depthMm` is optional: leave it out and the row simply reports the marker result.
//
// The marker must lie on the same flat surface as the shoe (see `PlanarScale`), and
// `--tag-mm` must be the *measured* size of the printed square, not the nominal size.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'package:app/utils/tag_detector.dart';
import 'package:app/utils/tag_point.dart';
import 'package:app/utils/tag_scale.dart';

void main(List<String> args) {
  final imagePath = _stringArg(args, '--image');
  final tagMm = _doubleArg(args, '--tag-mm');

  if (imagePath == null || tagMm == null) {
    stderr.writeln(
      'Usage: dart run tool/tag_measure.dart --image <photo> --tag-mm <mm> '
      '(--cases <json> | --heel x,y --toe x,y [--depth-mm n] [--label name])',
    );
    exit(64);
  }

  final file = File(imagePath);
  if (!file.existsSync()) {
    stderr.writeln('✖ No such image: $imagePath');
    exit(66);
  }

  final decoded = img.decodeImage(file.readAsBytesSync());
  if (decoded == null) {
    stderr.writeln('✖ Could not decode $imagePath');
    exit(65);
  }
  final photo = img.bakeOrientation(decoded);

  final frame = _toGray(photo);
  final quad = const TagDetector().detectBest(frame);
  if (quad == null) {
    stderr
      ..writeln(
        '✖ No calibration marker found in ${photo.width}×${photo.height}.',
      )
      ..writeln(
        '  The marker must be fully in frame, on the same surface as the shoe,',
      )
      ..writeln('  and darker than the surface around it.');
    exit(1);
  }

  final scale = PlanarScale.fromTagQuad(
    corners: quad.corners,
    tagEdgeMm: tagMm,
  );
  if (!scale.isUsable) {
    stderr.writeln('✖ Marker found but its corners do not define a plane.');
    exit(1);
  }

  final rows = _cases(args, scale);
  if (rows.isEmpty) {
    stderr.writeln('✖ Nothing to measure: pass --cases or --heel/--toe.');
    exit(64);
  }

  stdout
    ..writeln('Image   $imagePath  (${photo.width}×${photo.height})')
    ..writeln(
      'Marker  ${tagMm.toStringAsFixed(1)} mm, '
      '${_quadEdgePx(quad).toStringAsFixed(1)} px across, '
      '${(tagMm / _quadEdgePx(quad)).toStringAsFixed(3)} mm/px at the marker',
    )
    ..writeln();

  for (final row in rows) {
    final local = scale.mmPerPixelAt(row.heel);
    stdout.writeln(
      '${row.label.padRight(10)} tag ${row.tagMm.toStringAsFixed(1)} mm '
      '(${local.toStringAsFixed(3)} mm/px at the heel)'
      '${row.depthMm == null ? '' : ' · ${row.comparison}'}',
    );
  }

  final compared = rows.where((r) => r.depthMm != null).toList();
  if (compared.isNotEmpty) {
    final deltas = compared
        .map((r) => r.comparison.deltaPercent!.abs())
        .toList();
    final mean = deltas.reduce((a, b) => a + b) / deltas.length;
    final agree = compared.where((r) => r.comparison.agrees()).length;
    stdout
      ..writeln()
      ..writeln(
        'Summary ${compared.length} shoe(s): mean |Δ| ${mean.toStringAsFixed(1)}%, '
        'worst ${deltas.reduce((a, b) => a > b ? a : b).toStringAsFixed(1)}%, '
        '$agree/${compared.length} within 3%',
      );
  }
}

/// The marker's printed edge length in pixels, for the header line.
double _quadEdgePx(TagQuad quad) => quad.edgePx;

class _Row {
  _Row({
    required this.label,
    required this.heel,
    required this.toe,
    required this.tagMm,
    required this.depthMm,
  });

  final String label;
  final TagPoint heel;
  final TagPoint toe;
  final double tagMm;
  final double? depthMm;

  LengthComparison get comparison =>
      LengthComparison(label: label, tagMm: tagMm, depthMm: depthMm);
}

List<_Row> _cases(List<String> args, PlanarScale scale) {
  final casesPath = _stringArg(args, '--cases');
  final rows = <_Row>[];

  if (casesPath != null) {
    final parsed = jsonDecode(File(casesPath).readAsStringSync());
    for (final entry in (parsed as List)) {
      final map = entry as Map<String, dynamic>;
      final heel = _point(map['heel']);
      final toe = _point(map['toe']);
      if (heel == null || toe == null) {
        stderr.writeln('✖ A case is missing heel/toe: $entry');
        continue;
      }
      rows.add(
        _Row(
          label: (map['label'] as String?) ?? 'shoe',
          heel: heel,
          toe: toe,
          tagMm: scale.lengthMm(heel, toe),
          depthMm: (map['depthMm'] as num?)?.toDouble(),
        ),
      );
    }
    return rows;
  }

  final heel = _pointArg(args, '--heel');
  final toe = _pointArg(args, '--toe');
  if (heel == null || toe == null) return rows;

  rows.add(
    _Row(
      label: _stringArg(args, '--label') ?? 'shoe',
      heel: heel,
      toe: toe,
      tagMm: scale.lengthMm(heel, toe),
      depthMm: _doubleArg(args, '--depth-mm'),
    ),
  );
  return rows;
}

TagPoint? _point(Object? value) {
  if (value is! List || value.length != 2) return null;
  final x = (value[0] as num).toDouble();
  final y = (value[1] as num).toDouble();
  return TagPoint(x, y);
}

TagPoint? _pointArg(List<String> args, String name) {
  final raw = _stringArg(args, name);
  if (raw == null) return null;
  final parts = raw.split(',');
  if (parts.length != 2) return null;
  final x = double.tryParse(parts[0].trim());
  final y = double.tryParse(parts[1].trim());
  if (x == null || y == null) return null;
  return TagPoint(x, y);
}

GrayFrame _toGray(img.Image photo) {
  final pixels = Uint8List(photo.width * photo.height);
  var i = 0;
  for (var y = 0; y < photo.height; y++) {
    for (var x = 0; x < photo.width; x++) {
      final p = photo.getPixel(x, y);
      // Rec. 601 luma, rounded — the detector only needs relative brightness.
      pixels[i++] = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(
        0,
        255,
      );
    }
  }
  return GrayFrame(photo.width, photo.height, pixels);
}

String? _stringArg(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i < 0 || i + 1 >= args.length) return null;
  return args[i + 1];
}

double? _doubleArg(List<String> args, String name) =>
    double.tryParse(_stringArg(args, name) ?? '');
