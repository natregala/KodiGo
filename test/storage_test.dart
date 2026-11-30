import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kodigo/pdf_import.dart';
import 'package:kodigo/screens.dart';
import 'package:kodigo/storage.dart';
import 'package:kodigo/study.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  final source = File('assets/water_cycle.json').readAsStringSync();
  final sample = StudyPack.decode(source);

  /// A valid non-sample pack built from the sample content.
  Json lessonJson(String id, String title) {
    final json = jsonDecode(source) as Json;
    json['id'] = id;
    json['title'] = title;
    (json['questions'] as List).last['level'] = 3;
    return json;
  }

  StudyPack lesson(String id, String title) =>
      StudyPack.fromJson(lessonJson(id, title));

  late SharedPreferencesAsync prefs;
  late KodiGoStore store;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
    store = KodiGoStore(prefs);
  });

  group('KodiGoStore', () {
    test('fresh install has nothing to restore', () async {
      expect(await store.load(), isNull);
    });

    test(
      'migrates v1 state into per-pack records and drops the v1 key',
      () async {
        final a = lesson('lesson-a', 'Lesson A');
        await prefs.setString(
          KodiGoStore.legacyKey,
          jsonEncode({
            'packs': [a.json],
            'pack': 'lesson-a',
            'tab': 2,
            'locale': 'tl',
            'mastery': {
              'lesson-a': {
                'main': [1, 2],
              },
            },
            'run': null,
            'mode': null,
          }),
        );

        final state = (await store.load())!;
        expect(state.packs.single.id, 'lesson-a');
        expect(state.packId, 'lesson-a');
        expect(state.tab, 2);
        expect(state.locale, 'tl');
        expect(state.mastery['lesson-a']!['main'], [1, 2]);
        expect(state.history, isEmpty);
        expect(await prefs.getString(KodiGoStore.legacyKey), isNull);
        expect(
          await prefs.getString(KodiGoStore.packKey('lesson-a')),
          isNotNull,
        );

        // A second launch reads the migrated v2 data.
        final again = (await store.load())!;
        expect(again.packs.single.title, 'Lesson A');
        expect(again.mastery['lesson-a']!['main'], [1, 2]);
      },
    );

    test('a damaged pack is skipped and the others still load', () async {
      final a = lesson('lesson-a', 'Lesson A');
      final b = lesson('lesson-b', 'Lesson B');
      await store.savePack(a);
      await store.savePack(b);
      await store.writeState(
        KodiGoStore.encodeState(
          packIds: ['lesson-a', 'lesson-b', 'missing'],
          packId: 'lesson-b',
          tab: 0,
          locale: 'en',
          mastery: {},
          history: {},
          run: null,
          mode: null,
        ),
      );
      await prefs.setString(KodiGoStore.packKey('lesson-a'), '{broken');

      final state = (await store.load())!;
      expect(state.packs.map((pack) => pack.id), ['lesson-b']);
      expect(state.damagedPacks, 2);
    });

    test('refuses saved data from a newer schema', () async {
      await prefs.setString(
        KodiGoStore.stateKey,
        jsonEncode({'schema': KodiGoStore.schemaVersion + 1}),
      );
      expect(store.load(), throwsFormatException);
    });

    test('session history round-trips and keeps the newest sessions', () async {
      final history = <String, List<SessionRecord>>{};
      for (var i = 0; i < KodiGoStore.historyLimit + 5; i++) {
        addSession(
          history,
          'lesson-a',
          SessionRecord(
            date: DateTime.utc(2026, 11, 1).add(Duration(days: i)),
            mode: i % 2,
            answered: 5,
            correct: i % 6,
            hints: 1,
          ),
        );
      }
      expect(history['lesson-a'], hasLength(KodiGoStore.historyLimit));
      expect(history['lesson-a']!.first.date, DateTime.utc(2026, 11, 6));

      await store.writeState(
        KodiGoStore.encodeState(
          packIds: [],
          packId: null,
          tab: 0,
          locale: 'en',
          mastery: {},
          history: history,
          run: null,
          mode: null,
        ),
      );
      final restored = (await store.load())!.history['lesson-a']!;
      expect(restored, hasLength(KodiGoStore.historyLimit));
      expect(restored.last.correct, (KodiGoStore.historyLimit + 4) % 6);
      expect(restored.last.mode, (KodiGoStore.historyLimit + 4) % 2);
    });

    test('removePack deletes only that pack record', () async {
      await store.savePack(lesson('lesson-a', 'Lesson A'));
      await store.savePack(lesson('lesson-b', 'Lesson B'));
      await store.removePack('lesson-a');
      expect(await prefs.getString(KodiGoStore.packKey('lesson-a')), isNull);
      expect(await prefs.getString(KodiGoStore.packKey('lesson-b')), isNotNull);
    });
  });

  group('helpers', () {
    test('weakestSkill picks the lowest score and ignores perfect runs', () {
      expect(weakestSkill(null), isNull);
      expect(
        weakestSkill({
          'main': [2, 2],
          'vocab': [1, 3],
          'detail': [1, 2],
        }),
        'vocab',
      );
      expect(
        weakestSkill({
          'main': [2, 2],
        }),
        isNull,
      );
    });

    test('copyWithFreeId picks the next unused ID and labels the title', () {
      final a = lesson('lesson-a', 'Lesson A');
      final copy = copyWithFreeId(a, {'lesson-a', 'lesson-a-2'});
      expect(copy.id, 'lesson-a-3');
      expect(copy.title, 'Lesson A (3)');
      expect(copy.questions.length, a.questions.length);
    });

    test('StudyRun records answers, score and hints for the session', () {
      final run = StudyRun(sample, 0)..next();
      run.answer(run.question.key);
      run.record();
      run.next();
      final wrong = (run.question.key + 1) % run.question.options.length;
      run.answer(wrong);
      run.retry();
      run.answer(wrong);
      run.retry();
      run.answer(run.question.key);
      run.record();
      expect(run.answered, 2);
      expect(run.score, 2);
      expect(run.hintsUsed, 2);
      // Restoring a run saved before these fields existed starts at zero.
      final old = StudyRun(
        sample,
        0,
        restored: {...run.data}
          ..remove('answered')
          ..remove('score')
          ..remove('hintsUsed'),
      );
      expect(old.answered, 0);
      expect(old.hintsUsed, 0);
    });
  });

  group('pack management', () {
    Future<void> pumpHome(
      WidgetTester tester, {
      Future<PickedPdf?> Function({required bool pdf})? pickFile,
    }) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flutter_tts'),
            (_) async => 1,
          );
      await tester.pumpWidget(
        MaterialApp(
          home: StudyHome(sample: sample, storage: prefs, pickFile: pickFile),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> seed(List<StudyPack> packs) async {
      for (final pack in packs) {
        await store.savePack(pack);
      }
      await store.writeState(
        KodiGoStore.encodeState(
          packIds: [for (final pack in packs) pack.id],
          packId: null,
          tab: 0,
          locale: 'en',
          mastery: {
            for (final pack in packs)
              pack.id: {
                'main': [1, 2],
              },
          },
          history: {},
          run: null,
          mode: null,
        ),
      );
    }

    Future<Json> savedState() async =>
        jsonDecode((await prefs.getString(KodiGoStore.stateKey))!) as Json;

    testWidgets('deleting a pack removes it and its progress', (tester) async {
      await seed([lesson('lesson-a', 'Lesson A')]);
      await pumpHome(tester);
      expect(find.text('Lesson A'), findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete this pack?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Delete').last);
      await tester.pumpAndSettle();

      expect(find.text('Lesson A'), findsNothing);
      final state = await savedState();
      expect(state['packIds'], isEmpty);
      expect(state['mastery'], isEmpty);
      expect(await prefs.getString(KodiGoStore.packKey('lesson-a')), isNull);
    });

    testWidgets('cancelling a delete keeps the pack', (tester) async {
      await seed([lesson('lesson-a', 'Lesson A')]);
      await pumpHome(tester);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Lesson A'), findsOneWidget);
      expect(await prefs.getString(KodiGoStore.packKey('lesson-a')), isNotNull);
    });

    testWidgets('importing a conflicting pack can keep both copies', (
      tester,
    ) async {
      await seed([lesson('lesson-a', 'Lesson A')]);
      final incoming = lessonJson('lesson-a', 'Lesson A revised');
      await pumpHome(
        tester,
        pickFile: ({required pdf}) async => PickedPdf(
          name: 'lesson.kodigo.json',
          bytes: utf8.encode(jsonEncode(incoming)),
        ),
      );

      await tester.tap(find.text('Open a pack file'));
      await tester.pumpAndSettle();
      expect(find.text('Pack already saved'), findsOneWidget);
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();

      final state = await savedState();
      expect(state['packIds'], ['lesson-a', 'lesson-a-2']);
      final copy = StudyPack.decode(
        (await prefs.getString(KodiGoStore.packKey('lesson-a-2')))!,
      );
      expect(copy.title, 'Lesson A revised (2)');
      expect(
        StudyPack.decode(
          (await prefs.getString(KodiGoStore.packKey('lesson-a')))!,
        ).title,
        'Lesson A',
      );
    });

    testWidgets('importing a conflicting pack can replace the saved one', (
      tester,
    ) async {
      await seed([lesson('lesson-a', 'Lesson A')]);
      final incoming = lessonJson('lesson-a', 'Lesson A revised');
      await pumpHome(
        tester,
        pickFile: ({required pdf}) async => PickedPdf(
          name: 'lesson.kodigo.json',
          bytes: utf8.encode(jsonEncode(incoming)),
        ),
      );

      await tester.tap(find.text('Open a pack file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();

      final state = await savedState();
      expect(state['packIds'], ['lesson-a']);
      expect(
        StudyPack.decode(
          (await prefs.getString(KodiGoStore.packKey('lesson-a')))!,
        ).title,
        'Lesson A revised',
      );
      // Progress for the saved pack is kept.
      expect((state['mastery'] as Json)['lesson-a'], isNotNull);
    });

    testWidgets('a finished session appears in history and can be reset', (
      tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(find.text('The Water Cycle'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start from the basics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start studying'));
      await tester.pumpAndSettle();
      for (var i = 0; i < sample.questions.length; i++) {
        final question = sample.questions[i];
        await tester.tap(find.text(question.options[question.key]['en']!));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
      }

      expect(find.text('Recent sessions'), findsOneWidget);
      expect(
        find.textContaining('Catch-up · 5/5 correct · 0 hints'),
        findsOneWidget,
      );
      expect(
        ((await savedState())['history'] as Json)['water-cycle'],
        hasLength(1),
      );

      await tester.tap(find.text('Reset progress'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Reset'));
      await tester.pumpAndSettle();
      expect(find.text('Recent sessions'), findsNothing);
      final state = await savedState();
      expect(state['history'], isEmpty);
      expect(state['mastery'], isEmpty);
    });
  });
}
