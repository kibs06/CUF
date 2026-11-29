import 'dart:io';
import 'dart:typed_data';

import 'package:app/services/shoe_model_index.dart';
import 'package:app/services/shoe_model_service.dart';
import 'package:app/utils/shoe_model_resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The device index is the answer to one question no network can be asked
/// offline: *can this phone draw this product's shoe?* It is only ever allowed
/// to say yes while the verified file it names is still in the cache, because a
/// remembered spec without bytes is how the product page ends up showing a 3D
/// entry that can only apologise.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late Directory cacheDir;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    prefs = await SharedPreferences.getInstance();
    tempRoot = await Directory.systemTemp.createTemp('shoe_model_index_test');
    cacheDir = Directory('${tempRoot.path}${Platform.pathSeparator}cache');
    await cacheDir.create(recursive: true);
  });

  tearDown(() async {
    if (tempRoot.existsSync()) await tempRoot.delete(recursive: true);
  });

  final sha = 'a' * 64;

  ShoeModelSpec specFor({int id = 1, String? variantId, int version = 1}) =>
      ShoeModelSpec(
        id: id,
        variantId: variantId,
        storagePath: 'store-1/product-1/model.glb',
        sha256: sha,
        version: version,
        authoredLengthMm: 285,
        materialMap: const <String, dynamic>{
          'upper': <String, dynamic>{'baseColorHex': '#6B4226'},
        },
        shoeSide: 'left',
      );

  File fileFor(ShoeModelSpec spec) =>
      File(ShoeModelService.cachePathFor(spec, cacheDir));

  ShoeModelIndex indexWith({DateTime Function()? clock}) => ShoeModelIndex(
    models: ShoeModelService(
      dataSource: _NoopSource(),
      cacheDirectoryProvider: () async => cacheDir,
    ),
    preferences: prefs,
    clock: clock,
  );

  test(
    'a remembered spec comes back, with every field the renderer needs',
    () async {
      final spec = specFor(version: 4, variantId: 'variant-blue');
      await fileFor(spec).writeAsBytes(Uint8List.fromList(<int>[1, 2, 3]));

      final index = indexWith();
      await index.remember(ShoeModelIndex.keyFor(productId: 'product-1'), spec);

      final recalled = await index.recall(
        ShoeModelIndex.keyFor(productId: 'product-1'),
      );

      expect(recalled, isNotNull);
      expect(recalled!.id, spec.id);
      expect(recalled.version, 4);
      expect(recalled.variantId, 'variant-blue');
      expect(recalled.sha256, sha);
      expect(recalled.shoeSide, 'left');
      expect(recalled.authoredLengthMm, 285);
      expect(recalled.materialMap?['upper'], isA<Map>());
    },
  );

  test(
    'an evicted file is not evidence, even though the entry survived',
    () async {
      // The cache budget deletes by mtime without telling this index, so recall
      // has to ask the filesystem rather than trust its own memory.
      final spec = specFor();
      final file = fileFor(spec);
      await file.writeAsBytes(Uint8List.fromList(<int>[1, 2, 3]));

      final index = indexWith();
      await index.remember(ShoeModelIndex.keyFor(productId: 'product-1'), spec);
      await file.delete();

      expect(
        await index.recall(ShoeModelIndex.keyFor(productId: 'product-1')),
        isNull,
        reason:
            'an icon drawn from this entry would open a viewer with no shoe',
      );
    },
  );

  test('a product or variant that was never resolved has no answer', () async {
    final spec = specFor();
    await fileFor(spec).writeAsBytes(Uint8List.fromList(<int>[1, 2, 3]));
    final index = indexWith();
    await index.remember(ShoeModelIndex.keyFor(productId: 'product-1'), spec);

    expect(
      await index.recall(ShoeModelIndex.keyFor(productId: 'product-2')),
      isNull,
    );
    expect(
      await index.recall(
        ShoeModelIndex.keyFor(productId: 'product-1', variantId: 'variant-red'),
      ),
      isNull,
    );
  });

  test(
    'the newest ${ShoeModelIndex.maxEntries} entries survive a write',
    () async {
      // One SharedPreferences string must not grow with the catalogue: past the
      // limit the oldest answers fall out, and the page simply reads the table on
      // the next visit.
      var tick = 0;
      final index = indexWith(
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000 + tick++),
      );

      for (var i = 0; i < ShoeModelIndex.maxEntries + 5; i++) {
        final spec = specFor(id: i + 1);
        await fileFor(spec).writeAsBytes(Uint8List.fromList(<int>[i]));
        await index.remember(
          ShoeModelIndex.keyFor(productId: 'product-$i'),
          spec,
        );
      }

      expect(
        await index.recall(ShoeModelIndex.keyFor(productId: 'product-0')),
        isNull,
        reason: 'the five oldest fell out of the store',
      );
      expect(
        await index.recall(
          ShoeModelIndex.keyFor(
            productId: 'product-${ShoeModelIndex.maxEntries + 4}',
          ),
        ),
        isNotNull,
        reason: 'the newest answer is what a phone is most likely to need next',
      );
    },
  );

  test('forgetting one product leaves the others', () async {
    final spec = specFor();
    await fileFor(spec).writeAsBytes(Uint8List.fromList(<int>[1]));
    final index = indexWith();
    await index.remember(ShoeModelIndex.keyFor(productId: 'product-1'), spec);
    await index.remember(ShoeModelIndex.keyFor(productId: 'product-2'), spec);

    await index.forget(ShoeModelIndex.keyFor(productId: 'product-1'));

    expect(
      await index.recall(ShoeModelIndex.keyFor(productId: 'product-1')),
      isNull,
    );
    expect(
      await index.recall(ShoeModelIndex.keyFor(productId: 'product-2')),
      isNotNull,
    );
  });
}

/// The index never reads rows or downloads, but `ShoeModelService` needs a seam.
class _NoopSource implements ShoeModelDataSource {
  @override
  Future<List<Map<String, dynamic>>> activeModelRows(String productId) async =>
      <Map<String, dynamic>>[];

  @override
  Future<Uint8List> download(String storagePath) async =>
      throw StateError('the index never downloads');
}
