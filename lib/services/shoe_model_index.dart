/// What this device knows about a product's model **without a network**.
///
/// The renderer never does HTTP (architecture §2.8): it is handed a local `.glb`
/// and the spec that describes it — digest, version, authoring scale, alignment
/// — and the bytes are verified against that digest before anything is drawn.
/// The spec is therefore the *first* thing a render needs, and until 2026-11-29
/// the only source of it was `product_models` over Supabase. Offline that read
/// throws, so a phone holding a perfectly good cached `.glb` could not draw it,
/// and the product page hid its 3D entry — even though the file was on disk.
///
/// This index is the device's own answer to that question. It records the spec
/// each `product :: variant` resolved to, and reports one back only while the
/// file that spec names is still in the cache folder.
///
/// **The rule that keeps it honest: the index is never evidence on its own.**
/// A remembered spec whose bytes were evicted, corrupted or never written is
/// worse than no answer — the page would show an entry, the viewer would open,
/// and the customer would get an apology. So [remember] is called only after
/// `ShoeModelService.ensureLocal` has produced a verified file, and [recall]
/// re-checks that the file is still there before answering. What the page then
/// holds is exactly "there is something on this phone to draw", which is the
/// question the 3D icon has always meant to ask.
///
/// **Storage.** One SharedPreferences string, a JSON map of
/// `product::variant -> {at, spec}`, trimmed to the newest [maxEntries] on every
/// write. It is a cache, not a record: losing it costs one catalogue read, and
/// `ShoeModelService.enforceBudget` can evict the files behind it at any time —
/// which is why [recall] checks the filesystem instead of trusting the entry.
library;

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../utils/shoe_model_resolver.dart';
import 'shoe_model_service.dart';

class ShoeModelIndex {
  ShoeModelIndex({
    ShoeModelService? models,
    SharedPreferences? preferences,
    Future<SharedPreferences> Function()? loadPreferences,
    DateTime Function()? clock,
  }) : models = models ?? ShoeModelService(),
       // An injected store answers every call; otherwise the plugin is asked
       // once, through [_prefs], which remembers the answer.
       _loadPreferences = preferences != null
           ? (() async => preferences)
           : (loadPreferences ?? SharedPreferences.getInstance),
       _clock = clock ?? DateTime.now;

  /// Where the cache file a remembered spec names should be looked for.
  final ShoeModelService models;

  /// How many `product :: variant` answers survive one write. Small on purpose:
  /// this is the working set of the phones this ships to, and every entry that
  /// falls out is one more read when the network returns.
  static const int maxEntries = 32;

  static const String _storageKey = 'shoe_model_index_v1';

  /// How long the index may spend answering before it gives up and says
  /// "nothing remembered".
  ///
  /// ⚠️ **A bound is not politeness, it is the prefetch's contract.** This index
  /// sits on the product page's warm path and on the offline path, and both of
  /// them promise never to block the page. A preferences plugin that never
  /// answers — an unregistered channel in a widget test, a wedged store on a
  /// device — would otherwise turn "no index" into "the 3D box spins forever",
  /// which is exactly what the full suite caught when this landed.
  static const Duration budget = Duration(milliseconds: 300);

  late final Future<SharedPreferences> _preferences = _loadPreferences();
  final Future<SharedPreferences> Function() _loadPreferences;
  final DateTime Function() _clock;

  /// The key a caller remembers and recalls under. Public so the prefetch and
  /// its tests name the same thing.
  static String keyFor({
    required String productId,
    String? variantId,
    bool anyVariant = false,
  }) => '$productId::${variantId ?? ''}${anyVariant ? '::any' : ''}';

  /// Records that [key] resolved to [spec].
  ///
  /// Call this **after** the bytes are verified — the entry is a claim about a
  /// local file, and a claim made before the file exists is how an offline page
  /// ends up opening a viewer it cannot fill.
  Future<void> remember(String key, ShoeModelSpec spec) async {
    try {
      await _remember(key, spec).timeout(budget);
    } catch (_) {
      // Losing the memory of a cached model costs one read next time, never a
      // page that waits.
    }
  }

  Future<void> _remember(String key, ShoeModelSpec spec) async {
    final prefs = await _prefs();
    if (prefs == null) return;
    final entries = _read(prefs);
    entries.remove(key);
    entries[key] = <String, dynamic>{
      'at': _clock().millisecondsSinceEpoch,
      'spec': spec.toRow(),
    };
    _trim(entries);
    try {
      await prefs.setString(_storageKey, jsonEncode(entries));
    } catch (_) {
      // An index that cannot be written is a slower next visit, never a fault
      // the customer sees. The bytes are still cached; only the memory of them
      // is missing.
    }
  }

  /// The spec [key] resolved to, **only while its verified file is still on
  /// disk** — null otherwise, which is the honest answer for a product this
  /// device has never drawn.
  Future<ShoeModelSpec?> recall(String key) async {
    try {
      return await _recall(key).timeout(budget);
    } catch (_) {
      return null;
    }
  }

  Future<ShoeModelSpec?> _recall(String key) async {
    final prefs = await _prefs();
    if (prefs == null) return null;
    final entry = _read(prefs)[key];
    if (entry is! Map) return null;
    final raw = entry['spec'];
    if (raw is! Map) return null;

    // Through the same parser a database row goes through: a remembered entry is
    // validated exactly as a fresh one is, so a corrupted store cannot smuggle a
    // half-object into the render path.
    final spec = ShoeModelSpec.fromRow(Map<String, dynamic>.from(raw));
    if (spec == null) return null;

    try {
      final directory = await models.cacheDirectory();
      final file = File(ShoeModelService.cachePathFor(spec, directory));
      if (!await file.exists()) return null;
    } catch (_) {
      return null;
    }
    return spec;
  }

  /// Forgets one entry. Used by tests and by any future "clear cached models".
  Future<void> forget(String key) async {
    try {
      await _forget(key).timeout(budget);
    } catch (_) {
      /* see remember */
    }
  }

  Future<void> _forget(String key) async {
    final prefs = await _prefs();
    if (prefs == null) return;
    final entries = _read(prefs);
    if (entries.remove(key) == null) return;
    await prefs.setString(_storageKey, jsonEncode(entries));
  }

  Future<SharedPreferences?> _prefs() async {
    try {
      return await _preferences;
    } catch (_) {
      // No preferences plugin — a harness, or a device where storage is
      // unavailable. The index is then simply empty.
      return null;
    }
  }

  Map<String, dynamic> _read(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // A store written by an older build, or a corrupt string, is no store.
    }
    return <String, dynamic>{};
  }

  /// Keeps the newest [maxEntries], so one shared string cannot grow with the
  /// size of the catalogue.
  void _trim(Map<String, dynamic> entries) {
    if (entries.length <= maxEntries) return;
    final keys = entries.keys.toList()
      ..sort((a, b) => _at(entries[b]).compareTo(_at(entries[a])));
    for (final stale in keys.skip(maxEntries)) {
      entries.remove(stale);
    }
  }

  int _at(Object? entry) =>
      entry is Map && entry['at'] is num ? (entry['at'] as num).toInt() : 0;
}
