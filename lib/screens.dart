import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pdf_import.dart';
import 'pdf_preview_sheet.dart';
import 'storage.dart';
import 'study.dart';

const paper = Color(0xfff7f6f2);
const ink = Color(0xff1d2320);
const green = Color(0xff1e6b57);
const mint = Color(0xffe3efea);
const stroke = Color(0xffe3e0d8);
const muted = Color(0xff5d615c);
const errorSurface = Color(0xffffeee5);
const errorAccent = Color(0xff9b4e2f);

class StudyHome extends StatefulWidget {
  const StudyHome({
    super.key,
    required this.sample,
    required this.storage,
    this.pdfService,
    this.generatorUrl,
    this.pickFile,
    this.httpClientFactory,
  });
  final StudyPack sample;
  final SharedPreferencesAsync storage;
  final PdfImportService? pdfService;
  final String? generatorUrl;
  final Future<PickedPdf?> Function({required bool pdf})? pickFile;
  final http.Client Function()? httpClientFactory;

  @override
  State<StudyHome> createState() => _StudyHomeState();
}

class _StudyHomeState extends State<StudyHome> {
  static const generator = String.fromEnvironment('KODIGO_GENERATOR_URL');
  late final store = KodiGoStore(widget.storage);
  final packs = <String, StudyPack>{};
  final Mastery mastery = {};
  final history = <String, List<SessionRecord>>{};
  // Pack files written or removed on the next save.
  final unsavedPacks = <StudyPack>{};
  final removedPacks = <String>{};
  final tts = FlutterTts();
  Future<void> writes = Future.value();
  final scroll = ScrollController();
  late StudyPack pack;
  StudyRun? run;
  http.Client? request;
  String locale = 'en';
  String? error;
  PdfImportException? pdfError;
  PdfImportStage? importStage;
  String? importFileName;
  int importSession = 0;
  int tab = 0;
  bool loading = true;
  bool busy = false;
  bool speaking = false;
  int speechRequest = 0;

  PdfImportService get _pdfService =>
      widget.pdfService ?? const PdfImportService();
  String get _generatorUrl {
    if (widget.generatorUrl != null) return widget.generatorUrl!;
    if (kIsWeb && generator.isEmpty) {
      return Uri.base.resolve('/generate').toString();
    }
    return generator;
  }

  http.Client _createClient() =>
      widget.httpClientFactory?.call() ?? http.Client();

  String tr(String en, String tl) => locale == 'en' ? en : tl;
  String copy(Copy text) => localized(text, locale);
  String get stage => run?.stage ?? '';
  bool get inSession =>
      ['summary', 'question', 'cards', 'cards-done'].contains(stage);

  @override
  void initState() {
    super.initState();
    pack = widget.sample;
    packs[pack.id] = pack;
    tts.setCompletionHandler(() {
      if (mounted) setState(() => speaking = false);
    });
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final saved = await store.load();
      if (saved != null) {
        for (final value in saved.packs) {
          if (!value.sample) packs[value.id] = value;
        }
        locale = saved.locale;
        final current = packs[saved.packId];
        pack = current ?? widget.sample;
        tab = saved.tab;
        mastery.addAll(saved.mastery);
        history.addAll(saved.history);
        final restored = saved.run;
        final mode = saved.mode;
        // A session is only resumed for the pack it belongs to.
        if (restored != null &&
            mode != null &&
            (current != null || saved.packId == widget.sample.id)) {
          run = StudyRun(pack, mode, restored: restored);
        }
        if (saved.damagedPacks > 0) {
          error = tr(
            '${saved.damagedPacks} saved pack(s) could not be opened and were skipped.',
            '${saved.damagedPacks} naka-save na pack ang hindi mabuksan at nilaktawan.',
          );
        }
      }
    } catch (_) {
      error = tr(
        'Could not restore your last session.',
        'Hindi naibalik ang huling session mo.',
      );
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> save() {
    final snapshot = KodiGoStore.encodeState(
      packIds: [
        for (final value in packs.values)
          if (!value.sample) value.id,
      ],
      packId: pack.id,
      tab: tab,
      locale: locale,
      mastery: mastery,
      history: history,
      run: run?.data,
      mode: run?.mode,
    );
    final added = unsavedPacks.toList();
    final removed = removedPacks.toList();
    unsavedPacks.clear();
    removedPacks.clear();
    // New pack files are written before the state that lists them, and
    // removed ones are deleted after it, so a crash never leaves the state
    // pointing at a missing pack.
    writes = writes
        .then((_) async {
          for (final value in added) {
            await store.savePack(value);
          }
          await store.writeState(snapshot);
          for (final id in removed) {
            await store.removePack(id);
          }
        })
        .catchError((Object _) {
          if (mounted) {
            setState(
              () => error = tr(
                'Could not save your changes.',
                'Hindi na-save ang mga pagbabago.',
              ),
            );
          }
        });
    return writes;
  }

  void update(VoidCallback action, {bool top = false}) {
    if (top && scroll.hasClients) scroll.jumpTo(0);
    setState(action);
    unawaited(save());
  }

  @override
  void dispose() {
    request?.close();
    if (speaking) unawaited(tts.stop());
    scroll.dispose();
    super.dispose();
  }

  Future<void> stopSpeech() async {
    speechRequest++;
    if (!speaking) return;
    setState(() => speaking = false);
    await tts.stop();
  }

  Future<void> speak(String text, {String? lang}) async {
    if (speaking) return stopSpeech();
    final active = ++speechRequest;
    final requestedLanguage = lang ?? locale;
    final language = switch (requestedLanguage) {
      'en' => 'en-US',
      'tl' => 'fil-PH',
      _ => requestedLanguage,
    };
    final code = language.toLowerCase().split('-').first;
    final isFilipino = code == 'fil' || code == 'tl';
    Object? voices;
    try {
      voices = await tts.getVoices;
    } catch (_) {
      // Some platforms support language selection without voice enumeration.
    }
    if (!mounted || active != speechRequest) return;
    final available = voices is List
        ? voices.whereType<Map>().where((voice) {
            final networkRequired = voice['network_required']
                .toString()
                .toLowerCase();
            if (networkRequired == '1' || networkRequired == 'true') {
              return false;
            }
            final name = voice['locale'].toString().toLowerCase();
            return name.startsWith(code) ||
                (isFilipino && name.startsWith('tl'));
          }).firstOrNull
        : null;
    try {
      if (!mounted || active != speechRequest) return;
      if (available == null) {
        await tts.setLanguage(language);
      } else {
        await tts.setVoice({
          'name': available['name'].toString(),
          'locale': available['locale'].toString(),
        });
      }
      if (!mounted || !inSession || active != speechRequest) return;
      setState(() => speaking = true);
      await tts.speak(text);
    } catch (_) {
      if (mounted && active == speechRequest) {
        setState(() => speaking = false);
        message(
          tr(
            'Could not read aloud. Check your text-to-speech settings.',
            'Hindi mabasa nang malakas. Suriin ang settings ng text-to-speech.',
          ),
        );
      }
    }
  }

  void message(String value) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(value)));

  void closeSession() {
    unawaited(stopSpeech());
    update(() {
      tab = stage.startsWith('cards') ? 2 : 1;
      run = null;
    }, top: true);
  }

  void openPack(StudyPack value) => update(() {
    if (value.id != pack.id) run = null;
    pack = value;
    tab = 1;
  }, top: true);

  void start(int mode) => update(() => run = StudyRun(pack, mode), top: true);

  void startCards() => update(() {
    run = StudyRun(pack, 0)..stage = 'cards';
  }, top: true);

  void nextQuestion() {
    final current = run;
    if (current == null ||
        (current.stage != 'summary' &&
            (current.stage != 'question' || !current.settled))) {
      return;
    }
    unawaited(stopSpeech());
    update(() {
      if (current.stage == 'question' && current.settled) {
        final bySkill = mastery.putIfAbsent(pack.id, () => {});
        final counts = bySkill.putIfAbsent(
          current.question.skill,
          () => [0, 0],
        );
        counts[0] += current.correct ? 1 : 0;
        counts[1]++;
        current.record();
      }
      current.next();
      if (current.stage == 'progress') {
        tab = 2;
        if (current.answered > 0) {
          addSession(
            history,
            pack.id,
            SessionRecord(
              date: DateTime.now(),
              mode: current.mode,
              answered: current.answered,
              correct: current.score,
              hints: current.hintsUsed,
            ),
          );
        }
      }
    }, top: true);
  }

  void _cancelImport() {
    importSession++;
    final client = request;
    request = null;
    client?.close();
    if (mounted) {
      setState(() {
        busy = false;
        importStage = null;
        importFileName = null;
      });
    }
  }

  Future<PickedPdf?> _defaultPickFile({required bool pdf}) async {
    final picked = await FilePicker.pickFiles(
      type: pdf ? FileType.custom : FileType.any,
      allowedExtensions: pdf ? ['pdf'] : null,
    );
    if (picked.isEmpty) return null;
    final file = picked.single;
    final maxBytes = pdf ? maxPdfBytes : maxPackBytes;
    if ((file.lengthSync() ?? 0) > maxBytes) {
      throw pdf
          ? const PdfImportException(PdfImportErrorCode.fileTooLarge)
          : const FormatException('file_size');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxBytes) {
      throw pdf
          ? const PdfImportException(PdfImportErrorCode.fileTooLarge)
          : const FormatException('file_size');
    }
    return PickedPdf(name: file.name, bytes: bytes);
  }

  Future<void> _storeAndOpenPack(StudyPack value, {required bool isPdf}) async {
    if (value.sample && !isPdf) {
      openPack(widget.sample);
      return;
    }
    final existing = packs[value.id];
    if (existing != null &&
        jsonEncode(existing.json) != jsonEncode(value.json)) {
      final choice = await _askConflict(existing);
      if (!mounted || choice == null) return;
      if (choice == 'both') value = copyWithFreeId(value, packs.keys.toSet());
    }
    packs[value.id] = value;
    unsavedPacks.add(value);
    openPack(value);
  }

  /// Asks what to do when an imported pack shares its ID with a saved pack
  /// that has different content. Returns 'replace', 'both' or null.
  Future<String?> _askConflict(StudyPack existing) => showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('Pack already saved', 'May naka-save nang pack')),
      content: Text(
        tr(
          '"${existing.title}" is already saved here with different content. '
              'Replace it, or keep both? Progress for the saved pack stays.',
          'Naka-save na rito ang "${existing.title}" pero iba ang laman. '
              'Palitan ito, o itago pareho? Mananatili ang progreso ng naka-save na pack.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel', 'Kanselahin')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, 'both'),
          child: Text(tr('Keep both', 'Itago pareho')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, 'replace'),
          child: Text(tr('Replace', 'Palitan')),
        ),
      ],
    ),
  );

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('Cancel', 'Kanselahin')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action, style: const TextStyle(color: errorAccent)),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> deletePack(StudyPack value) async {
    final confirmed = await _confirm(
      tr('Delete this pack?', 'Burahin ang pack na ito?'),
      tr(
        '"${value.title}" and its progress will be deleted. '
            'This cannot be undone.',
        'Mabubura ang "${value.title}" at ang progreso nito. '
            'Hindi na ito maibabalik.',
      ),
      tr('Delete', 'Burahin'),
    );
    if (!confirmed || !mounted) return;
    update(() {
      packs.remove(value.id);
      mastery.remove(value.id);
      history.remove(value.id);
      unsavedPacks.remove(value);
      removedPacks.add(value.id);
      if (pack.id == value.id) {
        pack = widget.sample;
        run = null;
      }
    });
    message(tr('Pack deleted.', 'Nabura ang pack.'));
  }

  Future<void> resetProgress() async {
    final confirmed = await _confirm(
      tr('Reset progress?', 'I-reset ang progreso?'),
      tr(
        'Mastery and session history for "${pack.title}" will be cleared. '
            'The pack stays saved.',
        'Mabubura ang mastery at kasaysayan ng session para sa "${pack.title}". '
            'Mananatiling naka-save ang pack.',
      ),
      tr('Reset', 'I-reset'),
    );
    if (!confirmed || !mounted) return;
    update(() {
      mastery.remove(pack.id);
      history.remove(pack.id);
    });
  }

  Future<void> chooseFile({required bool pdf}) async {
    if (busy) return;
    final session = ++importSession;
    setState(() {
      busy = true;
      error = null;
      pdfError = null;
      importStage = pdf ? PdfImportStage.reading : null;
      importFileName = null;
    });
    try {
      if (!pdf) {
        final picked = widget.pickFile != null
            ? await widget.pickFile!(pdf: false)
            : await _defaultPickFile(pdf: false);
        if (picked == null || !mounted || session != importSession) return;
        if (picked.bytes.length > maxPackBytes) {
          throw const FormatException('file_size');
        }
        final value = StudyPack.decode(utf8.decode(picked.bytes));
        await _storeAndOpenPack(value, isPdf: false);
        return;
      }

      while (true) {
        setState(() {
          importStage = PdfImportStage.reading;
          importFileName = null;
        });
        final picked = widget.pickFile != null
            ? await widget.pickFile!(pdf: true)
            : await _defaultPickFile(pdf: true);
        if (picked == null || !mounted || session != importSession) return;

        setState(() => importFileName = picked.name);
        validatePdfBytes(picked.bytes);

        final uri = _pdfService.parseGeneratorUri(_generatorUrl);
        if (uri == null) {
          throw const PdfImportException(PdfImportErrorCode.configuration);
        }

        final extractClient = _createClient();
        setState(() {
          request = extractClient;
          importStage = PdfImportStage.extracting;
        });
        final extracted = await _pdfService.extract(
          generatorUri: uri,
          file: picked,
          client: extractClient,
        );
        if (request == extractClient) {
          request = null;
          extractClient.close();
        }
        if (!mounted || session != importSession) return;

        if (extracted == null) {
          final genClient = _createClient();
          setState(() {
            request = genClient;
            importStage = PdfImportStage.generating;
          });
          final value = await _pdfService.generateFromPdf(
            generatorUri: uri,
            file: picked,
            client: genClient,
          );
          if (request == genClient) {
            request = null;
            genClient.close();
          }
          if (!mounted || session != importSession) return;
          await _storeAndOpenPack(value, isPdf: true);
          return;
        }

        setState(() => importStage = null);
        final previewResult = await showPdfPreviewSheet(
          context: context,
          document: extracted,
          locale: locale,
        );
        if (!mounted || session != importSession) return;
        if (previewResult is PdfPreviewRepick) {
          continue;
        }
        if (previewResult is! PdfPreviewConfirm) {
          return;
        }

        final genClient = _createClient();
        setState(() {
          request = genClient;
          importStage = PdfImportStage.generating;
          importFileName = previewResult.title;
        });
        final value = await _pdfService.generateFromExtracted(
          generatorUri: uri,
          title: previewResult.title,
          paragraphs: extracted.paragraphs,
          client: genClient,
        );
        if (request == genClient) {
          request = null;
          genClient.close();
        }
        if (!mounted || session != importSession) return;
        await _storeAndOpenPack(value, isPdf: true);
        return;
      }
    } catch (cause) {
      if (!mounted || session != importSession) return;
      if (cause is PdfImportException) {
        setState(() => pdfError = cause);
      } else if (cause is FormatException) {
        final code = cause.message;
        if (pdf && code != 'duplicate') {
          setState(
            () => pdfError = PdfImportException(switch (code) {
              'configuration' => PdfImportErrorCode.configuration,
              'file_size' => PdfImportErrorCode.fileTooLarge,
              'unreadable' => PdfImportErrorCode.unreadable,
              _ => PdfImportErrorCode.generationFailed,
            }),
          );
        } else {
          setState(
            () => error = switch (code) {
              'file_size' => tr(
                'Choose a readable file under 12 MB.',
                'Pumili ng file na mababasa at mas maliit sa 12 MB.',
              ),
              'duplicate' => tr(
                'A different pack with this ID is already saved.',
                'May ibang pack na naka-save gamit ang ID na ito.',
              ),
              _ => tr(
                'This file is not a supported KodiGo pack.',
                'Hindi suportadong KodiGo pack ang file na ito.',
              ),
            },
          );
        }
      } else if (pdf) {
        setState(
          () => pdfError = const PdfImportException(
            PdfImportErrorCode.connection,
          ),
        );
      } else {
        setState(
          () => error = tr(
            'This file is not a supported KodiGo pack.',
            'Hindi suportadong KodiGo pack ang file na ito.',
          ),
        );
      }
    } finally {
      if (session == importSession) {
        request?.close();
        request = null;
        if (mounted) {
          setState(() {
            busy = false;
            importStage = null;
            importFileName = null;
          });
        }
      }
    }
  }

  Future<void> share(StudyPack value, BuildContext anchor) async {
    try {
      final box = anchor.findRenderObject()! as RenderBox;
      final origin = box.localToGlobal(Offset.zero) & box.size;
      final name = value.title.replaceAll(RegExp('[^a-zA-Z0-9-]+'), '-');
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              utf8.encode(jsonEncode(value.json)),
              mimeType: 'application/json',
            ),
          ],
          fileNameOverrides: ['$name.kodigo.json'],
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      if (mounted) {
        message(tr('Could not share this pack.', 'Hindi ma-share ang pack.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !inSession,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && inSession) closeSession();
    },
    child: Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kIsWeb ? 680 : 480),
            child: loading
                ? const CircularProgressIndicator()
                : Column(
                    children: [
                      if (inSession) sessionHeader(),
                      Expanded(
                        child: ListView(
                          controller: scroll,
                          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                          children: [
                            if (error != null)
                              panel(
                                Text(error!),
                                color: const Color(0xffffeee5),
                              ),
                            if (inSession)
                              ...switch (stage) {
                                'summary' => summary(),
                                'question' => question(),
                                'cards-done' => [
                                  heading(
                                    '${pack.cards.length} ${tr('cards done', 'card ang natapos')}',
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    tr(
                                      'You went through all the vocabulary.',
                                      'Narepaso mo ang lahat ng salita.',
                                    ),
                                  ),
                                ],
                                _ => flashcards(),
                              }
                            else
                              ...switch (tab) {
                                0 => library(),
                                1 => paths(),
                                _ => progress(),
                              },
                          ],
                        ),
                      ),
                      if (!inSession) navigation(),
                      if (stage == 'summary')
                        footer(
                          tr('Start studying', 'Simulang mag-aral'),
                          nextQuestion,
                        ),
                      if (stage == 'question')
                        footer(
                          run!.selected == null
                              ? tr('Choose an answer', 'Pumili ng sagot')
                              : run!.settled
                              ? tr('Continue', 'Magpatuloy')
                              : tr('Try again', 'Subukan ulit'),
                          run!.selected == null
                              ? null
                              : run!.settled
                              ? nextQuestion
                              : () => update(run!.retry),
                        ),
                      if (stage == 'cards') cardActions(),
                      if (stage == 'cards-done')
                        footer(
                          tr('Back to Progress', 'Bumalik sa Pag-unlad'),
                          closeSession,
                        ),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );

  Widget heading(String label, {double size = 28}) => Text(
    label,
    style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: ink),
  );
  Widget logo() => Align(
    alignment: Alignment.centerLeft,
    widthFactor: 1,
    child: Image.asset('assets/logo.png', width: 114, semanticLabel: 'KodiGo'),
  );
  Widget panel(
    Widget child, {
    Color color = Colors.white,
    Color? border,
    double padding = 16,
  }) => Container(
    padding: EdgeInsets.all(padding),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(16),
      border: border == null ? null : Border.all(color: border),
    ),
    child: child,
  );
  Widget button(
    String label,
    VoidCallback? tap, {
    bool outline = false,
  }) => SizedBox(
    width: double.infinity,
    child: OutlinedButton(
      onPressed: tap,
      style: OutlinedButton.styleFrom(
        backgroundColor: outline ? Colors.white : green,
        foregroundColor: outline ? green : Colors.white,
        disabledBackgroundColor: stroke,
        disabledForegroundColor: muted,
        side: BorderSide(color: tap == null ? stroke : green),
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        minimumSize: const Size(0, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
      child: Text(label, textAlign: TextAlign.center),
    ),
  );

  Widget footer(String label, VoidCallback? tap) => Container(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: stroke)),
    ),
    child: button(label, tap),
  );

  Widget languageSelector() => Semantics(
    label: tr('Study language', 'Wika ng pag-aaral'),
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(0, 42),
        side: BorderSide.none,
        backgroundColor: stroke,
        selectedBackgroundColor: Colors.white,
        selectedForegroundColor: green,
        foregroundColor: muted,
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
      ),
      segments: const [
        ButtonSegment(value: 'en', label: Text('English')),
        ButtonSegment(value: 'tl', label: Text('Tagalog')),
      ],
      selected: {locale},
      onSelectionChanged: (choice) {
        unawaited(stopSpeech());
        update(() => locale = choice.single);
      },
    ),
  );

  Widget navigation() {
    final labels = [
      tr('Lessons', 'Aralin'),
      tr('Study', 'Mag-aral'),
      tr('Progress', 'Pag-unlad'),
    ];
    return Container(
      color: Colors.white,
      height: 66,
      child: Row(
        children: List.generate(
          labels.length,
          (index) => Expanded(
            child: Semantics(
              selected: tab == index,
              child: InkWell(
                onTap: () => update(() {
                  tab = index;
                  error = null;
                  pdfError = null;
                }, top: true),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 27,
                      height: 4,
                      decoration: BoxDecoration(
                        color: tab == index ? green : Colors.transparent,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      labels[index],
                      style: TextStyle(color: tab == index ? green : muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> library() => [
    Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 8,
      children: [logo(), languageSelector()],
    ),
    const SizedBox(height: 22),
    heading(tr('Add a lesson', 'Magdagdag ng aralin')),
    const SizedBox(height: 16),
    panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr(
              'Needs internet once to make the pack.',
              'Kailangan ng internet nang isang beses para gawin ang pack.',
            ),
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: green,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'After that, study with no internet.',
              'Pagkatapos, puwede kang mag-aral kahit walang internet.',
            ),
          ),
        ],
      ),
      color: mint,
    ),
    const SizedBox(height: 20),
    if (pdfError != null) ...[
      _pdfErrorBanner(pdfError!),
      const SizedBox(height: 16),
    ],
    if (busy && importStage != null)
      _pdfProgressPanel(importStage!, importFileName)
    else
      Semantics(
        button: true,
        child: InkWell(
          onTap: busy ? null : () => chooseFile(pdf: true),
          borderRadius: BorderRadius.circular(16),
          child: CustomPaint(
            foregroundPainter: const _DashedOutline(),
            child: panel(
              Column(
                children: [
                  const CircleAvatar(
                    backgroundColor: green,
                    foregroundColor: Colors.white,
                    child: Icon(Icons.add),
                  ),
                  const SizedBox(height: 8),
                  heading(
                    tr(
                      kIsWeb ? 'Choose a PDF' : 'Choose a file from your phone',
                      kIsWeb
                          ? 'Pumili ng PDF'
                          : 'Pumili ng file mula sa phone mo',
                    ),
                    size: 18,
                  ),
                  const SizedBox(height: 5),
                  Text(
                    tr('PDF · Selectable text', 'PDF · Mapipiling teksto'),
                    style: const TextStyle(color: muted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    const SizedBox(height: 20),
    button(
      tr('Open a pack file', 'Magbukas ng pack file'),
      busy ? null : () => chooseFile(pdf: false),
      outline: true,
    ),
    const SizedBox(height: 20),
    heading(tr('Your study packs', 'Mga study pack mo'), size: 15),
    const SizedBox(height: 10),
    ...packs.values.map(
      (value) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: panel(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Material(
                type: MaterialType.transparency,
                child: ListTile(
                  onTap: () => openPack(value),
                  title: heading(value.title, size: 16),
                  subtitle: Text(
                    '${value.sample ? tr('Sample · ', 'Halimbawa · ') : ''}'
                    '${value.advertisedCount} ${tr('questions · saved', 'tanong · naka-save')}',
                  ),
                  trailing: Text(
                    tr('Study', 'Mag-aral'),
                    style: const TextStyle(
                      color: green,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const Divider(height: 1, color: stroke),
              Row(
                children: [
                  Builder(
                    builder: (context) => TextButton.icon(
                      onPressed: () => share(value, context),
                      icon: const Icon(Icons.ios_share, size: 18),
                      label: Text(tr('Share', 'I-share')),
                    ),
                  ),
                  if (!value.sample) ...[
                    const Spacer(),
                    TextButton.icon(
                      onPressed: busy ? null : () => deletePack(value),
                      style: TextButton.styleFrom(foregroundColor: errorAccent),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: Text(tr('Delete', 'Burahin')),
                    ),
                  ],
                ],
              ),
            ],
          ),
          border: stroke,
          padding: 0,
        ),
      ),
    ),
  ];

  Widget _pdfProgressPanel(PdfImportStage stage, String? fileName) => Semantics(
    liveRegion: true,
    child: panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: const LinearProgressIndicator(
              minHeight: 6,
              color: green,
              backgroundColor: mint,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            pdfImportStageLabel(stage, locale),
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
          if (fileName != null && fileName.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: muted),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _cancelImport,
              style: OutlinedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: ink,
                side: const BorderSide(color: stroke),
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 12,
                ),
                minimumSize: const Size(0, 48),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                textStyle: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: Text(tr('Cancel', 'Kanselahin')),
            ),
          ),
        ],
      ),
      border: stroke,
    ),
  );

  Widget _pdfErrorBanner(PdfImportException failure) {
    final copy = pdfImportErrorCopy(failure, locale);
    return Semantics(
      liveRegion: true,
      child: panel(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              copy.title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: errorAccent,
              ),
            ),
            const SizedBox(height: 4),
            Text(copy.detail, style: const TextStyle(fontSize: 14, color: ink)),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: busy ? null : () => chooseFile(pdf: true),
                style: OutlinedButton.styleFrom(
                  backgroundColor: errorAccent,
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: errorAccent),
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 12,
                  ),
                  minimumSize: const Size(0, 46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Text(tr('Choose another PDF', 'Pumili ng ibang PDF')),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => setState(() => pdfError = null),
                style: OutlinedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: errorAccent,
                  side: const BorderSide(color: stroke),
                  padding: const EdgeInsets.symmetric(
                    vertical: 12,
                    horizontal: 12,
                  ),
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: Text(tr('Dismiss', 'Isara')),
              ),
            ),
          ],
        ),
        color: errorSurface,
        border: errorAccent,
      ),
    );
  }

  List<Widget> paths() => [
    heading(pack.title),
    const SizedBox(height: 4),
    Text(
      '${pack.advertisedCount} ${tr('questions', 'tanong')} · ${pack.cards.length} ${tr('vocabulary cards', 'vocabulary card')}',
    ),
    const SizedBox(height: 22),
    heading(
      tr('How do you want to study?', 'Paano mo gustong mag-aral?'),
      size: 18,
    ),
    const SizedBox(height: 16),
    modeCard(
      0,
      tr('CATCH-UP', 'PAGHABOL'),
      tr('Start from the basics', 'Magsimula sa mga batayan'),
      tr(
        'Simple language, one idea at a time. Good if the lesson is new to you.',
        'Simpleng salita, isang ideya sa bawat hakbang. Para sa bagong aralin.',
      ),
    ),
    const SizedBox(height: 16),
    modeCard(
      1,
      tr('PRACTICE', 'PAGSASANAY'),
      tr('Test what you know', 'Subukan ang iyong nalalaman'),
      tr(
        "Closer to the exam level. Good if you've already read the lesson.",
        'Mas malapit sa antas ng pagsusulit. Para sa nabasa mo nang aralin.',
      ),
    ),
    const SizedBox(height: 16),
    Semantics(
      button: true,
      child: InkWell(
        onTap: startCards,
        borderRadius: BorderRadius.circular(16),
        child: panel(
          Row(
            children: [
              const CircleAvatar(
                backgroundColor: mint,
                foregroundColor: green,
                child: Icon(Icons.style_outlined),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    heading(
                      tr('Review flashcards', 'Repasuhin ang mga flashcard'),
                      size: 19,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tr(
                        'Practice vocabulary in either direction.',
                        'Magpraktis ng talasalitaan sa alinmang direksyon.',
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: green),
            ],
          ),
          border: stroke,
        ),
      ),
    ),
  ];

  Widget badge(String label) => DecoratedBox(
    decoration: BoxDecoration(
      color: mint,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Text(
        label,
        style: const TextStyle(color: green, fontWeight: FontWeight.bold),
      ),
    ),
  );

  Widget modeCard(
    int mode,
    String label,
    String title,
    String description,
  ) => Semantics(
    button: true,
    child: InkWell(
      onTap: () => start(mode),
      borderRadius: BorderRadius.circular(16),
      child: panel(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            badge(label),
            const SizedBox(height: 5),
            heading(title, size: 21),
            const SizedBox(height: 4),
            Text(description, style: const TextStyle(fontSize: 16)),
            const SizedBox(height: 8),
            Text(
              '${tr('Starts at Level', 'Magsisimula sa Antas')} ${mode + 1}',
              style: const TextStyle(fontWeight: FontWeight.bold, color: muted),
            ),
          ],
        ),
        color: mode == 0 ? mint : Colors.white,
        border: mode == 0 ? green : stroke,
      ),
    ),
  );

  Widget sessionHeader() {
    final current = run!;
    final cards = stage == 'cards';
    final max = cards ? pack.cards.length : current.total;
    final index = cards ? max - current.queue.length + 1 : current.used.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: stroke)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: closeSession,
                tooltip: tr('Close session', 'Isara ang session'),
                icon: const Icon(Icons.close, size: 22),
              ),
              if (stage == 'question' || cards) ...[
                Expanded(
                  child: LinearProgressIndicator(
                    value: (index - 1) / max,
                    minHeight: 9,
                    borderRadius: BorderRadius.circular(8),
                    backgroundColor: stroke,
                  ),
                ),
                const SizedBox(width: 8),
                Text('$index ${tr('of', 'sa')} $max'),
              ],
            ],
          ),
          Row(
            children: [
              Expanded(child: heading(pack.title, size: 16)),
              if (stage == 'question')
                badge('${tr('Level', 'Antas')} ${current.level}'),
            ],
          ),
          Text(
            'ⓘ  ${tr('AI-made, check with your teacher', 'Gawa ng AI, ipasuri sa iyong guro')}',
            style: const TextStyle(color: muted),
          ),
          const SizedBox(height: 8),
          Align(alignment: Alignment.centerRight, child: languageSelector()),
        ],
      ),
    );
  }

  Widget readAloud(String text, {String? lang}) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        backgroundColor: stage == 'summary' ? mint : Colors.white,
        side: const BorderSide(color: stroke),
        foregroundColor: green,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        minimumSize: Size(stage == 'summary' ? double.infinity : 0, 46),
        alignment: Alignment.centerLeft,
      ),
      onPressed: () => speak(text, lang: lang),
      icon: Icon(speaking ? Icons.stop : Icons.volume_up_outlined, size: 18),
      label: Text(
        speaking
            ? tr('Stop reading', 'Itigil ang pagbasa')
            : tr('Read aloud', 'Basahin nang malakas'),
      ),
    ),
  );

  List<Widget> summary() {
    final index = run!.mode;
    final value = pack.summaries[index];
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: badge(
          '${tr('Level', 'Antas')} ${index + 1} · ${index == 0 ? tr('Catch-up', 'Paghabol') : tr('Practice', 'Pagsasanay')}',
        ),
      ),
      const SizedBox(height: 12),
      heading(tr('Lesson summary', 'Buod ng aralin'), size: 25),
      const SizedBox(height: 12),
      readAloud(copy(value.text)),
      const SizedBox(height: 16),
      Text(
        copy(value.text),
        style: const TextStyle(fontSize: 18, height: 1.55),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 7,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(tr('From:', 'Mula sa:')),
          for (final id in value.sources) sourceButton(id),
        ],
      ),
    ];
  }

  Widget sourceButton(int id, {bool label = false}) => TextButton(
    onPressed: () => showSource(id),
    style: TextButton.styleFrom(
      backgroundColor: label ? null : mint,
      foregroundColor: green,
      minimumSize: const Size(48, 48),
    ),
    child: Text(
      label ? '${tr('See in lesson', 'Tingnan sa aralin')} ¶$id' : '¶$id',
      semanticsLabel: '${tr('See paragraph', 'Tingnan ang talata')} $id',
    ),
  );

  Future<void> showSource(int id) => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: heading(
                      '${tr('FROM THE LESSON', 'MULA SA ARALIN')}  ¶$id',
                      size: 15,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: tr('Close', 'Isara'),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: Text(
                    pack.paragraphs[id - 1],
                    style: const TextStyle(fontSize: 18, height: 1.5),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> question() {
    final current = run!;
    final question = current.question;
    final answered = current.selected != null;
    final hint = answered && !current.settled;
    final feedback = hint
        ? question.hints[current.wrong - 1]
        : question.explanation;
    final spokenOptions = question.options
        .asMap()
        .entries
        .map(
          (entry) =>
              '${String.fromCharCode(65 + entry.key)}. ${copy(entry.value)}',
        )
        .join('. ');
    return [
      heading(copy(question.prompt), size: 22),
      const SizedBox(height: 8),
      readAloud('${copy(question.prompt)} $spokenOptions'),
      const SizedBox(height: 12),
      ...List.generate(question.options.length, (index) {
        final marked = current.selected == index;
        final right = current.settled && index == question.key;
        final color = right
            ? green
            : marked
            ? const Color(0xff9b4e2f)
            : muted;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Semantics(
            button: true,
            selected: marked,
            child: InkWell(
              onTap: answered
                  ? null
                  : () => update(() => current.answer(index)),
              borderRadius: BorderRadius.circular(16),
              child: panel(
                Row(
                  children: [
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: marked || right ? color : paper,
                      foregroundColor: marked || right ? Colors.white : ink,
                      child: Text(
                        right
                            ? '✓'
                            : marked
                            ? '×'
                            : String.fromCharCode(65 + index),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        copy(question.options[index]),
                        style: TextStyle(
                          fontSize: 17,
                          color: answered && !marked && !right ? muted : ink,
                        ),
                      ),
                    ),
                  ],
                ),
                border: marked || right ? color : stroke,
                color: right
                    ? mint
                    : marked
                    ? const Color(0xffffeee5)
                    : Colors.white,
                padding: 13,
              ),
            ),
          ),
        );
      }),
      if (answered)
        panel(
          Semantics(
            liveRegion: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                heading(
                  hint
                      ? '${tr('HINT', 'PAHIWATIG')} ${current.wrong} ${tr('OF', 'SA')} 2'
                      : current.correct
                      ? tr('Correct!', 'Tama!')
                      : tr("HERE'S THE ANSWER", 'ITO ANG SAGOT'),
                  size: 18,
                ),
                const SizedBox(height: 6),
                Text(copy(feedback), style: const TextStyle(fontSize: 16)),
                readAloud(copy(feedback)),
                sourceButton(question.source, label: true),
              ],
            ),
          ),
          color: current.correct ? mint : const Color(0xffffeee5),
        ),
    ];
  }

  List<Widget> flashcards() {
    final current = run!;
    final card = pack.cards[current.queue.first];
    final showingTagalog = current.showingTagalog;
    final language = showingTagalog ? 'tl' : 'en';
    final term = showingTagalog ? card.tl : card.en;
    final definition = localized(card.definition, language);
    return [
      const SizedBox(height: 8),
      heading(tr('Study direction', 'Direksyon ng pag-aaral'), size: 16),
      const SizedBox(height: 8),
      SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('EN → TL')),
          ButtonSegment(value: true, label: Text('TL → EN')),
        ],
        selected: {current.reverseCards},
        onSelectionChanged: (choice) {
          unawaited(stopSpeech());
          update(() => current.setCardDirection(choice.single));
        },
      ),
      const SizedBox(height: 16),
      Semantics(
        button: true,
        label: showingTagalog
            ? tr(
                'Showing Filipino side. Tap to flip.',
                'Nasa panig na Filipino. I-tap para baliktarin.',
              )
            : tr(
                'Showing English side. Tap to flip.',
                'Nasa panig na English. I-tap para baliktarin.',
              ),
        child: InkWell(
          onTap: () {
            unawaited(stopSpeech());
            update(current.flip);
          },
          borderRadius: BorderRadius.circular(16),
          child: panel(
            SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 54),
                child: Column(
                  children: [
                    badge(
                      showingTagalog ? 'FILIPINO' : tr('ENGLISH', 'INGLES'),
                    ),
                    const SizedBox(height: 12),
                    heading(term, size: 30),
                    const SizedBox(height: 10),
                    Text(
                      current.flipped
                          ? definition
                          : tr('Tap to flip', 'I-tap para baliktarin'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16),
                    ),
                  ],
                ),
              ),
            ),
            color: current.flipped ? mint : Colors.white,
            border: stroke,
          ),
        ),
      ),
      const SizedBox(height: 12),
      readAloud(current.flipped ? '$term. $definition' : term, lang: language),
    ];
  }

  Widget cardActions() => Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: button(tr('Show again', 'Ipakita ulit'), () {
                unawaited(stopSpeech());
                update(() => run!.rate(false));
              }, outline: true),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: button(tr('Got it', 'Nakuha ko'), () {
                unawaited(stopSpeech());
                update(() => run!.rate(true));
              }),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '${run!.queue.length} ${tr('cards remaining', 'card ang natitira')}',
        ),
      ],
    ),
  );

  List<Widget> progress() {
    final values = mastery[pack.id] ?? {};
    final sessions = history[pack.id] ?? const <SessionRecord>[];
    final weakest = weakestSkill(values);
    final labels = [
      tr('Main idea', 'Pangunahing ideya'),
      tr('Detail', 'Detalye'),
      tr('Vocabulary', 'Talasalitaan'),
      tr('Inference', 'Paghihinuha'),
    ];
    return [
      logo(),
      const SizedBox(height: 16),
      heading(tr('Your progress', 'Ang iyong pag-unlad')),
      const SizedBox(height: 4),
      Text(pack.title),
      const SizedBox(height: 16),
      for (var i = 0; i < skills.length; i++) ...[
        masteryRow(labels[i], values[skills[i]] ?? [0, 0]),
        const SizedBox(height: 10),
      ],
      if (values.isEmpty)
        Text(
          tr(
            'No questions answered yet. Pick a path to start.',
            'Wala ka pang nasagot. Pumili ng paraan para magsimula.',
          ),
        ),
      if (values.isNotEmpty)
        Text(
          '${values.values.fold<int>(0, (count, value) => count + value[1])} '
          '${tr('questions answered across all sessions.', 'tanong ang nasagot sa lahat ng session.')}',
        ),
      if (weakest != null) ...[
        const SizedBox(height: 12),
        panel(
          Text(
            '${tr('Focus next on', 'Pagtuunan susunod ang')} '
            '${labels[skills.indexOf(weakest)]}. '
            '${tr('It has your lowest score so far.', 'Dito pinakamababa ang iskor mo sa ngayon.')}',
          ),
          color: mint,
        ),
      ],
      if (sessions.isNotEmpty) ...[
        const SizedBox(height: 16),
        heading(tr('Recent sessions', 'Mga huling session'), size: 15),
        const SizedBox(height: 8),
        for (final record in sessions.reversed.take(5)) sessionRow(record),
      ],
      const SizedBox(height: 16),
      button(
        tr('Study again', 'Mag-aral ulit'),
        () => update(() {
          run = null;
          tab = 1;
        }, top: true),
      ),
      const SizedBox(height: 10),
      button(tr('Flashcards', 'Mga flashcard'), startCards, outline: true),
      if (values.isNotEmpty || sessions.isNotEmpty) ...[
        const SizedBox(height: 10),
        Center(
          child: TextButton(
            onPressed: resetProgress,
            style: TextButton.styleFrom(foregroundColor: errorAccent),
            child: Text(tr('Reset progress', 'I-reset ang progreso')),
          ),
        ),
      ],
    ];
  }

  Widget sessionRow(SessionRecord record) {
    const months = {
      'en': [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ],
      'tl': [
        'Ene', 'Peb', 'Mar', 'Abr', 'May', 'Hun', //
        'Hul', 'Ago', 'Set', 'Okt', 'Nob', 'Dis',
      ],
    };
    final date = record.date.toLocal();
    final path = record.mode == 0
        ? tr('Catch-up', 'Paghabol')
        : tr('Practice', 'Pagsasanay');
    final hints = record.hints == 1
        ? tr('1 hint', '1 hint')
        : '${record.hints} ${tr('hints', 'hint')}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        '${months[locale]![date.month - 1]} ${date.day} · $path · '
        '${record.correct}/${record.answered} ${tr('correct', 'tama')} · $hints',
      ),
    );
  }

  Widget masteryRow(String title, List<int> counts) {
    final count = counts[1];
    final score = count == 0 ? 0.0 : counts[0] / count;
    final description = count == 0
        ? ' · ${tr('not started yet', 'hindi pa nagsisimula')}'
        : '';
    return panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          heading(title, size: 16),
          Text('${(score * 100).round()}%$description'),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: score,
            minHeight: 8,
            semanticsLabel: title,
            borderRadius: BorderRadius.circular(8),
            backgroundColor: stroke,
          ),
        ],
      ),
      border: stroke,
    );
  }
}

class _DashedOutline extends CustomPainter {
  const _DashedOutline();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(1),
          const Radius.circular(16),
        ),
      );
    final paint = Paint()
      ..color = green
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    for (final metric in path.computeMetrics()) {
      for (double start = 0; start < metric.length; start += 8) {
        canvas.drawPath(metric.extractPath(start, start + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedOutline oldDelegate) => false;
}
