import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'study.dart';

/// Correct and attempted counts per skill, keyed by pack ID.
typedef Mastery = Map<String, Map<String, List<int>>>;

/// One finished Catch-up or Practice session.
class SessionRecord {
  const SessionRecord({
    required this.date,
    required this.mode,
    required this.answered,
    required this.correct,
    required this.hints,
  });

  factory SessionRecord.fromJson(Json json) => SessionRecord(
    date: DateTime.parse(json['date'] as String),
    mode: json['mode'] as int,
    answered: json['answered'] as int,
    correct: json['correct'] as int,
    hints: json['hints'] as int,
  );

  final DateTime date;
  final int mode;
  final int answered;
  final int correct;
  final int hints;

  Json toJson() => {
    'date': date.toIso8601String(),
    'mode': mode,
    'answered': answered,
    'correct': correct,
    'hints': hints,
  };
}

/// Everything restored from the phone when the app starts.
class SavedState {
  SavedState({
    required this.packs,
    required this.packId,
    required this.tab,
    required this.locale,
    required this.mastery,
    required this.history,
    required this.run,
    required this.mode,
    this.damagedPacks = 0,
  });

  final List<StudyPack> packs;
  final String? packId;
  final int tab;
  final String locale;
  final Mastery mastery;
  final Map<String, List<SessionRecord>> history;
  final Json? run;
  final int? mode;

  /// Saved packs that could not be read and were skipped.
  final int damagedPacks;
}

/// Offline storage for KodiGo.
///
/// Each study pack is stored under its own key so a damaged pack cannot
/// block the rest from loading. A small state record lists the pack IDs and
/// holds the session, language, mastery and history.
class KodiGoStore {
  KodiGoStore(this.prefs);

  final SharedPreferencesAsync prefs;

  static const schemaVersion = 2;
  static const legacyKey = 'kodigo-state-v1';
  static const stateKey = 'kodigo-state-v2';
  static const packPrefix = 'kodigo-pack-';

  /// Sessions kept per pack. Older ones are dropped first.
  static const historyLimit = 20;

  static String packKey(String id) => '$packPrefix${Uri.encodeComponent(id)}';

  /// Reads saved data, migrating the v1 format on first launch after an
  /// update. Returns null on a fresh install.
  Future<SavedState?> load() async {
    final raw = await prefs.getString(stateKey);
    if (raw == null) return _migrateLegacy();
    final data = jsonDecode(raw) as Json;
    if ((data['schema'] as int? ?? 0) > schemaVersion) {
      throw const FormatException('Saved data is from a newer version');
    }
    final packs = <StudyPack>[];
    var damaged = 0;
    for (final id in (data['packIds'] as List? ?? const []).cast<String>()) {
      try {
        final contents = await prefs.getString(packKey(id));
        final value = StudyPack.decode(contents!);
        if (value.id != id) throw const FormatException('Pack ID mismatch');
        packs.add(value);
      } catch (_) {
        damaged++;
      }
    }
    return _parse(data, packs, damaged);
  }

  Future<SavedState?> _migrateLegacy() async {
    final raw = await prefs.getString(legacyKey);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Json;
    final packs = <StudyPack>[];
    var damaged = 0;
    for (final value in data['packs'] as List? ?? const []) {
      try {
        final pack = StudyPack.fromJson(value as Json);
        if (!pack.sample) packs.add(pack);
      } catch (_) {
        damaged++;
      }
    }
    final state = _parse(data, packs, damaged);
    for (final pack in packs) {
      await savePack(pack);
    }
    await writeState(
      encodeState(
        packIds: [for (final pack in packs) pack.id],
        packId: state.packId,
        tab: state.tab,
        locale: state.locale,
        mastery: state.mastery,
        history: state.history,
        run: state.run,
        mode: state.mode,
      ),
    );
    // Only drop the old record once the new one is fully written.
    await prefs.remove(legacyKey);
    return state;
  }

  SavedState _parse(Json data, List<StudyPack> packs, int damaged) {
    final mastery = <String, Map<String, List<int>>>{};
    (data['mastery'] as Json? ?? const {}).forEach((id, value) {
      mastery[id] = (value as Json).map(
        (skill, counts) => MapEntry(skill, (counts as List).cast<int>()),
      );
    });
    final history = <String, List<SessionRecord>>{};
    (data['history'] as Json? ?? const {}).forEach((id, value) {
      history[id] = [
        for (final record in value as List)
          SessionRecord.fromJson(record as Json),
      ];
    });
    return SavedState(
      packs: packs,
      packId: data['pack'] as String?,
      tab: data['tab'] as int? ?? 0,
      locale: data['locale'] == 'tl' ? 'tl' : 'en',
      mastery: mastery,
      history: history,
      run: data['run'] as Json?,
      mode: data['mode'] as int?,
      damagedPacks: damaged,
    );
  }

  /// Builds the state record. Encoding happens synchronously so a queued
  /// write always stores the state as it was when the change was made.
  static String encodeState({
    required List<String> packIds,
    required String? packId,
    required int tab,
    required String locale,
    required Mastery mastery,
    required Map<String, List<SessionRecord>> history,
    required Json? run,
    required int? mode,
  }) => jsonEncode({
    'schema': schemaVersion,
    'packIds': packIds,
    'pack': packId,
    'tab': tab,
    'locale': locale,
    'mastery': mastery,
    'history': history.map(
      (id, records) =>
          MapEntry(id, [for (final record in records) record.toJson()]),
    ),
    'run': run,
    'mode': mode,
  });

  Future<void> writeState(String encoded) => prefs.setString(stateKey, encoded);

  Future<void> savePack(StudyPack pack) =>
      prefs.setString(packKey(pack.id), jsonEncode(pack.json));

  Future<void> removePack(String id) => prefs.remove(packKey(id));
}

/// Adds [record] to a pack's history, keeping the newest
/// [KodiGoStore.historyLimit] sessions.
void addSession(
  Map<String, List<SessionRecord>> history,
  String packId,
  SessionRecord record,
) {
  final records = history.putIfAbsent(packId, () => [])..add(record);
  if (records.length > KodiGoStore.historyLimit) {
    records.removeRange(0, records.length - KodiGoStore.historyLimit);
  }
}

/// The skill with the lowest share of correct answers, or null when no
/// skill has an answered question yet or every answer was correct.
String? weakestSkill(Map<String, List<int>>? bySkill) {
  String? weakest;
  var lowest = double.infinity;
  for (final skill in skills) {
    final counts = bySkill?[skill];
    if (counts == null || counts[1] == 0) continue;
    final score = counts[0] / counts[1];
    if (score < lowest) {
      lowest = score;
      weakest = skill;
    }
  }
  return lowest < 1 ? weakest : null;
}

/// A copy of [pack] under an unused ID, for "Keep both" on import.
StudyPack copyWithFreeId(StudyPack pack, Set<String> taken) {
  var n = 2;
  while (taken.contains('${pack.id}-$n')) {
    n++;
  }
  return StudyPack.fromJson({
    ...pack.json,
    'id': '${pack.id}-$n',
    'title': '${pack.title} ($n)',
  });
}
