// Prints the calibration marker as an SVG sized in millimetres, so a printer set to
// "100% / actual size" reproduces the physical size the measurement assumes.
//
//   dart run tool/tag_marker.dart --tag-mm 100 --out docs/qa/foot_cal_tag_100mm.svg
//
// ⚠️ Print it, then **measure the printed black square with calipers** and pass that
// number to the measuring tool. Printers routinely scale by 1–2%, and a 2% error in the
// marker is a 2% error in every foot length measured against it.

import 'dart:io';

void main(List<String> args) {
  final tagMm = _doubleArg(args, '--tag-mm') ?? 100.0;
  final out =
      _stringArg(args, '--out') ??
      'docs/qa/foot_cal_tag_${tagMm.round()}mm.svg';

  // Black border thickness: the detector looks for a ring, and a thick border survives
  // motion blur better than a thin one.
  final borderMm = tagMm * 0.12;
  final inner = tagMm - 2 * borderMm;
  final cell = inner / 4;

  // Asymmetric 4×4 pattern, the same one the tests render. It gives the marker a
  // recognisable orientation by eye even though the prototype does not decode it.
  const bits = <int>[
    1, 0, 0, 1, //
    0, 1, 0, 0, //
    1, 1, 0, 0, //
    0, 0, 1, 1, //
  ];

  final svg = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'width="${tagMm}mm" height="${tagMm}mm" '
      'viewBox="0 0 $tagMm $tagMm">',
    )
    // Quiet zone: the white margin a detector needs around the black square.
    ..writeln(
      '  <rect x="0" y="0" width="$tagMm" height="$tagMm" fill="#ffffff"/>',
    )
    ..writeln(
      '  <rect x="0" y="0" width="$tagMm" height="$tagMm" '
      'fill="none" stroke="#000000" stroke-width="$borderMm"/>',
    );

  for (var row = 0; row < 4; row++) {
    for (var col = 0; col < 4; col++) {
      if (bits[row * 4 + col] != 1) continue;
      final x = borderMm + col * cell;
      final y = borderMm + row * cell;
      svg.writeln(
        '  <rect x="${_n(x)}" y="${_n(y)}" width="${_n(cell)}" '
        'height="${_n(cell)}" fill="#000000"/>',
      );
    }
  }

  svg
    ..writeln(
      '  <text x="${_n(tagMm / 2)}" y="${_n(tagMm - borderMm / 3)}" '
      'font-family="sans-serif" font-size="${_n(borderMm * 0.55)}" '
      'text-anchor="middle" fill="#ffffff">${tagMm.round()} mm</text>',
    )
    ..writeln('</svg>');

  final file = File(out);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(svg.toString());

  stdout
    ..writeln('✔ Marker written to $out')
    ..writeln('  Print at 100% (actual size), then measure the black square:')
    ..writeln(
      '    expected ${tagMm.toStringAsFixed(1)} mm across, including the border.',
    )
    ..writeln('  Use the measured value as --tag-mm; do not trust the paper.');
}

String _n(double v) => v.toStringAsFixed(3);

String? _stringArg(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i < 0 || i + 1 >= args.length) return null;
  return args[i + 1];
}

double? _doubleArg(List<String> args, String name) =>
    double.tryParse(_stringArg(args, name) ?? '');
