import 'package:flutter/material.dart';
import '../../../core/widgets/app_toast.dart';
import 'package:flutter/services.dart';

import 'report_send_sheet.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/analysis/series.dart';
import '../../../core/auth/auth_providers.dart';
import '../../../core/config/shared_config.dart';
import '../../../core/export/export_format_sheet.dart';
import '../../../core/export/export_service.dart';
import '../../../core/export/export_table.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/export/pdf_export_settings.dart';
import '../report_options.dart';
import '../../../core/models/user_role.dart';
import '../../../core/plant/plant_catalog.dart';
import '../../../core/plant/plant_repository.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/status_style.dart';
import '../../../core/widgets/hero_header.dart';
import '../../../core/widgets/responsive.dart';
import '../plant_report.dart';
import 'plant_schema_screens.dart';
import 'widgets/plant_diagram.dart';
import 'widgets/plant_heatmap_view.dart';
import 'widgets/plant_trends_view.dart';
import '../../../core/widgets/app_loader.dart';
import '../../../core/theme/status_colors.dart';

enum PlantView { diagram, list, trends, heatmap }

final plantViewProvider = StateProvider<PlantView>((ref) => PlantView.diagram);

/// Circuit choisi dans la vue « Liste » (onglets, un circuit affiché à la
/// fois) : évite de dérouler tous les circuits les uns sous les autres
/// quand il y en a beaucoup (configurables par l'administrateur).
/// `null` : pas encore choisi, le premier circuit s'affiche.
final plantListCircuitProvider = StateProvider<String?>((ref) => null);

String plantDayLabel(DateTime day, Locale locale, String Function(String) s) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (day == today) return s('navToday');
  if (day == today.subtract(const Duration(days: 1)))
    return s('wellHistoryYesterday');
  return DateFormat('EEE d MMM yyyy', locale.languageCode).format(day);
}

/// Rapport court des seules valeurs hors seuil du jour affiché (PDF ou
/// Excel au choix) : point, essai, valeur mesurée et seuil.
Future<void> exportPlantOutOfRange(WidgetRef ref, BuildContext context) async {
  final locale = ref.read(localeProvider);
  String s(String key) => tr(locale, key);
  final controller = ref.read(plantControllerProvider.notifier);
  final day = ref.read(plantDayProvider);
  String fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  final rows = <List<Object?>>[];
  for (final point in ref.read(plantControllerProvider).points.where((p) => p.active)) {
    for (final a in controller.analysesOnDay(point.id, day)) {
      for (final param in controller.outOfRange(point, a)) {
        final raw = a.values[param.key];
        final t = controller.threshold(point.id, param.key);
        final (mn, mx) = param.rangeToDisplay(t?.min, t?.max);
        rows.add([
          DateOnly(day),
          a.startTime ?? '',
          point.code,
          point.name,
          param.unit.isEmpty ? s(param.labelKey) : '${s(param.labelKey)} (${param.unit})',
          param.isNumeric && raw is num ? fmt(param.toDisplay(raw.toDouble())) : s('$raw'),
          param.isNumeric ? PlantThreshold(min: mn, max: mx).label(fmt) : '',
        ]);
      }
    }
  }
  if (rows.isEmpty) {
    AppToast.show(s('plantOutNone'), type: ToastType.warning);
    return;
  }
  await runExport(
    context: context,
    locale: locale,
    baseName: 'usine_hors_seuil_${plantDateKey(day)}',
    tables: [
      ExportTable(
        name: s('plantOutReportTitle'),
        headers: [
          s('colDate'),
          s('plantSamplingTimeColumn'),
          s('plantColPoint'),
          s('plantColName'),
          s('plantColTest'),
          s('plantColResults'),
          s('plantColSpec'),
        ],
        rows: rows,
      ),
    ],
  );
}

/// Export Excel/CSV de toutes les analyses de l'usine : une feuille par
/// circuit, une colonne par paramètre (action de la barre du haut).
Future<void> exportPlantAnalyses(WidgetRef ref, BuildContext context) async {
  final locale = ref.read(localeProvider);
  String s(String key) => tr(locale, key);
  final controller = ref.read(plantControllerProvider.notifier);
  final tables = <ExportTable>[];
  for (final circuit in ref.read(plantControllerProvider).circuits) {
    final points = controller.pointsOf(circuit);
    final params = <String, PlantParam>{
      for (final p in points)
        for (final param in p.params) param.key: param,
    }.values.toList();
    final rows = <List<Object?>>[];
    for (final point in points) {
      for (final a in controller.analysesFor(point.id)) {
        rows.add([
          DateOnly(a.date),
          a.startTime ?? '',
          a.endTime ?? '',
          point.code,
          point.name,
          for (final param in params)
            param.isNumeric
                ? a.number(param.key)
                : (a.values[param.key] == null
                      ? null
                      : s('${a.values[param.key]}')),
          a.operatorName,
          a.comment ?? '',
        ]);
      }
    }
    rows.sort(
      (a, b) => (b[0] as DateOnly).date.compareTo((a[0] as DateOnly).date),
    );
    tables.add(
      ExportTable(
        name: s(circuit.labelKey),
        headers: [
          s('colDate'),
          s('colStartTime'),
          s('colEndTime'),
          s('plantColPoint'),
          s('plantColName'),
          for (final param in params)
            param.unit.isEmpty
                ? s(param.labelKey)
                : '${s(param.labelKey)} (${param.unit})',
          s('colOperator'),
          s('colComment'),
        ],
        rows: rows,
      ),
    );
  }
  await runExport(
    context: context,
    locale: locale,
    baseName: 'usine_analyses',
    tables: tables,
  );
}

/// Onglet "Usine" : schéma interactif ou liste par circuit, état du jour de
/// chaque point de prélèvement, rapport journalier PDF.
class PlantScreen extends ConsumerWidget {
  const PlantScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final day = ref.watch(plantDayProvider);
    final view = ref.watch(plantViewProvider);
    final state = ref.watch(plantControllerProvider);
    final controller = ref.read(plantControllerProvider.notifier);
    String s(String key) => tr(locale, key);

    final points = state.points.where((p) => p.active).toList();
    final statuses = {for (final p in points) p.id: controller.status(p, day)};
    final analysed = statuses.values
        .where((st) => st != PlantStatus.missing)
        .length;
    final out = statuses.values
        .where((st) => st == PlantStatus.outOfRange)
        .length;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    return ListView(
      padding: pagePadding(context, top: 8, bottom: 32),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: s('plantPreviousDay'),
              onPressed: () => ref.read(plantDayProvider.notifier).state = day
                  .subtract(const Duration(days: 1)),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: day,
                    firstDate: DateTime(2000),
                    lastDate: today,
                  );
                  if (picked != null)
                    ref.read(plantDayProvider.notifier).state = picked;
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.event_outlined, size: 18),
                      const SizedBox(width: 8),
                      Text(
                        plantDayLabel(day, locale, s),
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: s('plantNextDay'),
              onPressed: day.isBefore(today)
                  ? () => ref.read(plantDayProvider.notifier).state = day.add(
                      const Duration(days: 1),
                    )
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        Wrap(
          alignment: WrapAlignment.end,
          children: [
            if (ref.watch(currentRoleProvider).canEnterData)
              TextButton.icon(
                onPressed: () => context.push('/plant/batch?date=${plantDateKey(day)}'),
                icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
                label: Text(s('plantBatchTitle')),
              ),
            TextButton.icon(
              onPressed: () => exportPlantOutOfRange(ref, context),
              icon: const Icon(Icons.report_gmailerrorred_rounded, size: 18),
              label: Text(s('plantOutReportBtn')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        HeroHeader(
          icon: Icons.factory_outlined,
          title: s('navPlant'),
          subtitle:
              '${points.length} ${s('plantHeroPoints')} · ${state.circuits.length} ${s('plantHeroCircuits')}',
          pillLabel: out > 0
              ? s('plantStatusOut')
              : (points.isNotEmpty && analysed == points.length
                    ? s('plantHeroAllDone')
                    : s('plantHeroInProgress')),
          pillColor: out > 0
              ? AppStatus.out.color(scheme)
              : (points.isNotEmpty && analysed == points.length
                    ? AppStatus.ok.color(scheme)
                    : AppStatus.todo.color(scheme)),
          stats: [
            HeroStat(
              value: '$analysed/${points.length}',
              label: s('plantSummaryAnalysed'),
            ),
            HeroStat(
              value: '$out',
              label: s('plantSummaryOut'),
              valueColor: out > 0 ? const Color(0xFFFF8A80) : null,
            ),
            HeroStat(
              value: '${points.length - analysed}',
              label: s('plantSummaryMissing'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            // Titres complets sur 2 lignes au besoin (« CPF Sampling Points &
            // Analyses » est long pour 4 onglets).
            // Téléphone : texte seul (sans icône), police plus petite, jusqu'à
            // 3 lignes ; grand écran : icône + texte sur 2 lignes.
            final narrow = constraints.maxWidth < 560;
            Widget tabLabel(String text) => Text(
              text,
              maxLines: narrow ? 3 : 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: narrow ? 11 : 13, height: 1.15),
            );
            final viewSelector = SegmentedButton<PlantView>(
              showSelectedIcon: false,
              style: ButtonStyle(
                padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: narrow ? 4 : 8, vertical: 8)),
              ),
              segments: [
                ButtonSegment(
                  value: PlantView.diagram,
                  icon: narrow ? null : const Icon(Icons.account_tree_outlined),
                  label: tabLabel(s('plantTitleDiagram')),

                  tooltip: s('plantTitleDiagram'),
                ),
                ButtonSegment(
                  value: PlantView.list,
                  icon: narrow ? null : const Icon(Icons.view_list_outlined),
                  label: tabLabel(s('plantTitleList')),

                  tooltip: s('plantTitleList'),
                ),
                ButtonSegment(
                  value: PlantView.trends,
                  icon: narrow ? null : const Icon(Icons.show_chart),
                  label: tabLabel(s('plantTitleTrends')),

                  tooltip: s('plantTitleTrends'),
                ),
                ButtonSegment(
                  value: PlantView.heatmap,
                  icon: narrow ? null : const Icon(Icons.grid_view_rounded),
                  label: tabLabel(s('plantViewHeatmap')),

                  tooltip: s('plantViewHeatmap'),
                ),
              ],
              selected: {view},
              onSelectionChanged: (sel) =>
                  ref.read(plantViewProvider.notifier).state = sel.first,
            );
            final report = FilledButton.tonalIcon(
              onPressed: () => _chooseReport(context, ref),
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: Text(s('plantReport')),
            );
            if (constraints.maxWidth < 640) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [viewSelector, const SizedBox(height: 8), report],
              );
            }
            return Row(
              children: [
                Expanded(child: viewSelector),
                const SizedBox(width: 8),
                report,
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        if (view == PlantView.diagram)
          _DiagramSection(day: day)
        else if (view == PlantView.trends)
          const PlantTrendsView()
        else if (view == PlantView.heatmap)
          const PlantHeatmapView()
        else
          _CircuitTabs(circuits: state.circuits, day: day),
      ],
    );
  }

  Future<void> _chooseReport(BuildContext context, WidgetRef ref) async {
    final locale = ref.read(localeProvider);
    final allCircuits = ref.read(plantControllerProvider).circuits;
    String s(String key) => tr(locale, key);
    // `all` vient du choix explicite de l'utilisateur, pas du nombre de
    // circuits : même s'il ne reste qu'un circuit, « Produced water » ne doit
    // pas être traité comme le rapport complet (pigging inclus).
    final choice = await showModalBottomSheet<({List<PlantCircuit> circuits, bool all})>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text(
                s('plantReportChoose'),
                style: Theme.of(sheetContext).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.select_all),
              title: Text(
                s('plantReportAllCircuits'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              onTap: () => Navigator.of(sheetContext).pop((circuits: allCircuits, all: true)),
            ),
            for (final c in allCircuits)
              ListTile(
                leading: Icon(c.icon, color: c.color),
                title: Text(s(c.labelKey)),
                onTap: () => Navigator.of(sheetContext).pop((circuits: [c], all: false)),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    final circuits = choice.circuits;
    final day = ref.read(plantDayProvider);
    final plantController = ref.read(plantControllerProvider.notifier);
    // Format d'abord : Excel / CSV exportent les mêmes données en tableaux ;
    // seul le PDF est le rapport mis en page.
    final fmt = await chooseExport(context, locale);
    if (fmt == null || !context.mounted) return;
    final asWord = fmt.format == ExportFormat.word;
    if (fmt.format != ExportFormat.pdf && !asWord) {
      await exportWithChoice(
        context: context,
        locale: locale,
        choice: fmt,
        baseName: 'rapport_usine_${choice.all ? s('plantReportAllShort') : s(circuits.first.labelKey)}_${plantDateKey(day)}',
        tables: plantReportTables(controller: plantController, day: day, circuits: circuits, s: s),
      );
      return;
    }
    final missingCount = [
      for (final c in circuits)
        for (final p in plantController.pointsOf(c))
          if (plantController.analysisOn(p.id, day) == null) p,
    ].length;
    // Des points sans analyse ce jour-là : on demande avant de générer s'il
    // faut les lister ("Non analysé") ou les laisser de côté (par défaut).
    var includeMissing = false;
    if (missingCount > 0) {
      final includeChoice = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(s('plantReportMissingTitle')),
          content: Text(
            fill(s('plantReportMissingBody'), {'n': '$missingCount'}),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(s('plantReportMissingInclude')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(s('plantReportMissingExclude')),
            ),
          ],
        ),
      );
      if (includeChoice == null || !context.mounted) return;
      includeMissing = includeChoice;
    }
    final allCircuitsReport = choice.all;
    final options = await askPlantReportOptions(
      context,
      s,
      kind: allCircuitsReport ? PdfReportKind.allCircuits : PdfReportKind.samples,
      circuitId: !allCircuitsReport && circuits.length == 1 ? circuits.first.id : null,
    );
    if (options == null || !context.mounted) return;
    final config = ref.read(sharedConfigProvider.notifier);
    final numberController = TextEditingController(
      text: '${config.peekNextReportNumber()}',
    );
    final chosen = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(s('plantReportNumberTitle')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: numberController,
              keyboardType: TextInputType.number,
              autofocus: true,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            ),
            const SizedBox(height: 8),
            Text(s('plantReportNumberHint')),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () {
              final n = int.tryParse(numberController.text);
              if (n != null && n > 0) Navigator.of(dialogContext).pop(n);
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
    numberController.dispose();
    if (chosen == null || !context.mounted) return;
    final reportNumber = await config.nextReportNumber(number: chosen);
    if (!context.mounted) return;
    final bytes = await runWithLoading(
      context,
      s('loadingReport'),
      () => buildPlantDailyReport(
        controller: ref.read(plantControllerProvider.notifier),
        day: day,
        circuits: circuits,
        s: s,
        languageCode: locale.languageCode,
        operatorName: ref.read(profileProvider)?.fullName ?? '',
        reportNumber: reportNumber,
        includeMissing: includeMissing,
        allCircuits: allCircuitsReport,
        options: options,
        word: asWord,
      ),
    );
    if (!context.mounted) return;
    final scope = allCircuitsReport
        ? s('plantReportAllShort')
        : s(circuits.first.labelKey);
    final dayText = DateFormat('dd/MM/yyyy').format(day);
    await showReportSendSheet(
      context: context,
      locale: locale,
      fileName: 'rapport_usine_${scope}_${plantDateKey(day)}.${asWord ? 'docx' : 'pdf'}'.replaceAll(
        RegExp(r'[^A-Za-z0-9_.-]+'),
        '_',
      ),
      bytes: bytes,
      subject: '${await plantReportTitleOf(s, allCircuits: allCircuitsReport)} N° $reportNumber — $dayText',
      body: fill(s('reportMailBody'), {
        'n': reportNumber,
        'date': dayText,
        'name': ref.read(profileProvider)?.fullName ?? '',
      }),
    );
  }
}

/// Exporte une seule analyse (une ligne de l'historique d'un point).
Future<void> exportSinglePlantAnalysis(
  WidgetRef ref,
  BuildContext context,
  SamplePoint point,
  PlantAnalysis analysis,
) => exportPlantAnalysesSelection(ref, context, point, [analysis]);

/// Choix des paramètres à exporter (ex: seulement TPH) : `null` = annulé,
/// ensemble vide = tous les paramètres.
Future<Set<String>?> askPlantParams(
  BuildContext context,
  SamplePoint point,
  List<PlantAnalysis> analyses,
  String Function(String) s,
) {
  final chosen = <String>{};
  // Seulement les paramètres réellement mesurés dans les analyses choisies.
  final available = [
    for (final param in point.params)
      if (analyses.any((a) => a.values[param.key] != null)) param,
  ];
  return showDialog<Set<String>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setState) => AlertDialog(
        title: Text(s('plantParamsTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s('plantParamsHint'),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              for (final param in available)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s(param.labelKey)),
                  value: chosen.contains(param.key),
                  onChanged: (v) => setState(
                    () => v == true
                        ? chosen.add(param.key)
                        : chosen.remove(param.key),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(s('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop({...chosen}),
            child: Text(s('ok')),
          ),
        ],
      ),
    ),
  );
}

/// Exporte les analyses choisies d'un point (une, plusieurs ou toutes) en
/// rapport PDF — même mise en page et mêmes options que le rapport
/// journalier, avec en plus le choix des paramètres (ex: seulement TPH).
Future<void> exportPlantAnalysesSelection(
  WidgetRef ref,
  BuildContext context,
  SamplePoint point,
  List<PlantAnalysis> analyses,
) async {
  if (analyses.isEmpty) return;
  final locale = ref.read(localeProvider);
  String s(String key) => tr(locale, key);
  final fmt = await chooseExport(context, locale);
  if (fmt == null || !context.mounted) return;
  final params = await askPlantParams(context, point, analyses, s);
  if (params == null || !context.mounted) return;
  final asWord = fmt.format == ExportFormat.word;
  if (fmt.format != ExportFormat.pdf && !asWord) {
    final lastDay = analyses.map((a) => a.date).reduce((a, b) => a.isAfter(b) ? a : b);
    await exportWithChoice(
      context: context,
      locale: locale,
      choice: fmt,
      baseName: 'analyse_${point.code}_${plantDateKey(lastDay)}',
      tables: plantReportTables(
        controller: ref.read(plantControllerProvider.notifier),
        day: lastDay,
        circuits: [point.circuit],
        s: s,
        onlyPointId: point.id,
        analysisIds: {for (final a in analyses) a.id},
        paramKeys: params.isEmpty ? null : params,
      ),
    );
    return;
  }
  final options = await askPlantReportOptions(context, s, circuitId: point.circuit.id);
  if (options == null || !context.mounted) return;
  final reportNumber = await ref
      .read(sharedConfigProvider.notifier)
      .nextReportNumber();
  if (!context.mounted) return;
  final latest = analyses
      .map((a) => a.date)
      .reduce((a, b) => a.isAfter(b) ? a : b);
  final bytes = await runWithLoading(
    context,
    s('loadingReport'),
    () => buildPlantDailyReport(
      controller: ref.read(plantControllerProvider.notifier),
      day: latest,
      circuits: [point.circuit],
      s: s,
      languageCode: locale.languageCode,
      operatorName: ref.read(profileProvider)?.fullName ?? '',
      reportNumber: reportNumber,
      options: options,
      onlyPointId: point.id,
      analysisIds: {for (final a in analyses) a.id},
      paramKeys: params.isEmpty ? null : params,
      word: asWord,
    ),
  );
  if (!context.mounted) return;
  final dayText = DateFormat('dd/MM/yyyy').format(latest);
  final suffix = analyses.length == 1
      ? analyses.first.samplingTime
      : '${analyses.length}x';
  await showReportSendSheet(
    context: context,
    locale: locale,
    fileName: 'analyse_${point.code}_${plantDateKey(latest)}_$suffix.${asWord ? 'docx' : 'pdf'}'
        .replaceAll(RegExp(r'[^A-Za-z0-9_.-]+'), '_'),
    bytes: bytes,
    subject:
        '${await plantReportTitleOf(s)} N° $reportNumber - ${point.code} - $dayText',
    body: fill(s('reportMailBody'), {
      'n': reportNumber,
      'date': dayText,
      'name': ref.read(profileProvider)?.fullName ?? '',
    }),
  );
}

/// Feuille « Contenu du rapport » : le client coche ce qui doit apparaître ;
/// le choix est mémorisé pour les prochains exports.
Future<ReportOptions?> askPlantReportOptions(
  BuildContext context,
  String Function(String) s, {
  PdfReportKind kind = PdfReportKind.samples,
  String? circuitId,
}) async {
  final settings = await PdfExportSettings.load(kind, circuitId);
  final initial = ReportOptions.of(settings);
  if (!context.mounted) return null;
  final values = {for (final k in ReportOptions.keys) k: initial[k]};
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (_, setState) => AlertDialog(
        title: Text(s('reportOptTitle')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final k in ReportOptions.keys)
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s('reportOpt_$k')),
                  value: values[k]!,
                  onChanged: (v) => setState(() => values[k] = v),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(s('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(s('ok')),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return null;
  final chosen = ReportOptions.fromMap(values);
  await chosen.applyTo(settings).save();
  return chosen;
}

/// Vue "Schéma" : choix du schéma (s'il y en a plusieurs), configuration et
/// ajout pour l'administrateur, schéma interactif et légende.
class _DiagramSection extends ConsumerWidget {
  final DateTime day;
  const _DiagramSection({required this.day});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final role = ref.watch(currentRoleProvider);
    final plant = ref.watch(plantControllerProvider);
    final selectedId = ref.watch(plantSchemaIdProvider);
    String s(String key) => tr(locale, key);
    final schemas = plant.visibleSchemas;
    final schema = schemas.firstWhere(
      (sc) => sc.id == selectedId,
      orElse: () => schemas.first,
    );
    final unplaced = plant.points
        .where((p) => p.active && schema.positionOf(p) == null)
        .length;
    final admin = role.canConfigure;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (schemas.length > 1 || admin)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final sc in schemas)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              showCheckmark: false,
                              avatar: Icon(plantSchemaIcon(sc.kind), size: 16),
                              selected: sc.id == schema.id,
                              label: Text(s(sc.name)),
                              onSelected: (_) =>
                                  ref
                                          .read(plantSchemaIdProvider.notifier)
                                          .state =
                                      sc.id,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (admin) ...[
                  IconButton(
                    tooltip: s('schemaConfigure'),
                    onPressed: () => context.push('/plant/schema/${schema.id}'),
                    icon: const Icon(Icons.tune),
                  ),
                  IconButton(
                    tooltip: s('schemaAdd'),
                    onPressed: () => addPlantSchema(context, ref),
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                  ),
                ],
              ],
            ),
          ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: PlantDiagram(
              schema: schema,
              day: day,
              onPointTap: (p) => showPlantPointSheet(context, p),
            ),
          ),
        ),
        const SizedBox(height: 10),
        PlantDiagramLegend(schema: schema),
        const SizedBox(height: 6),
        Text(
          s('plantDiagramHint'),
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        if (unplaced > 0 && admin) ...[
          const SizedBox(height: 4),
          InkWell(
            onTap: () => context.push('/plant/schema/${schema.id}'),
            child: Text(
              fill(s('schemaUnplacedHint'), {'n': '$unplaced'}),
              style: TextStyle(
                fontSize: 12,
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Circuit sélectionné par [PlantCircuitChips] ([plantListCircuitProvider]),
/// ou le premier circuit tant que rien n'est choisi.
PlantCircuit selectedPlantCircuit(List<PlantCircuit> circuits, String? selectedId) =>
    circuits.firstWhere((c) => c.id == selectedId, orElse: () => circuits.first);

/// Onglets des circuits : une rangée de puces défilante horizontalement, un
/// seul circuit affiché à la fois en dessous — pour ne pas dérouler toute la
/// page quand l'administrateur a configuré beaucoup de circuits (puits
/// d'essai, boues, laboratoire, bassins d'évaporation...). Partagée par les
/// vues Liste, Courbes et Carte thermique ([plantListCircuitProvider]
/// commun : le circuit choisi reste le même en changeant de vue).
class PlantCircuitChips extends ConsumerWidget {
  final List<PlantCircuit> circuits;
  const PlantCircuitChips({super.key, required this.circuits});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (circuits.isEmpty) return const SizedBox.shrink();
    final locale = ref.watch(localeProvider);
    String s(String key) => tr(locale, key);
    final selected = selectedPlantCircuit(circuits, ref.watch(plantListCircuitProvider));
    Widget chip(PlantCircuit c) => ChoiceChip(
      avatar: Icon(c.icon, size: 16, color: c.id == selected.id ? Colors.white : c.color),
      label: Text(s(c.labelKey)),
      selected: c.id == selected.id,
      selectedColor: c.color,
      labelStyle: TextStyle(
        color: c.id == selected.id ? Colors.white : null,
        fontWeight: FontWeight.w700,
      ),
      onSelected: (_) => ref.read(plantListCircuitProvider.notifier).state = c.id,
    );

    // Glisser-déposer : maintenir une puce puis la déposer sur une autre pour
    // la placer à sa position. L'ordre est enregistré et suivi par le rapport.
    Future<void> move(String draggedId, String targetId) async {
      if (draggedId == targetId) return;
      final ids = [for (final c in circuits) c.id];
      final from = ids.indexOf(draggedId);
      final to = ids.indexOf(targetId);
      if (from < 0 || to < 0) return;
      ids.removeAt(from);
      ids.insert(to, draggedId);
      await ref.read(plantControllerProvider.notifier).reorderCircuits(ids);
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final c in circuits)
          DragTarget<String>(
            onWillAcceptWithDetails: (d) => d.data != c.id,
            onAcceptWithDetails: (d) => move(d.data, c.id),
            builder: (context, candidate, _) => LongPressDraggable<String>(
              data: c.id,
              delay: const Duration(milliseconds: 250),
              feedback: Material(color: Colors.transparent, elevation: 6, child: chip(c)),
              childWhenDragging: Opacity(opacity: 0.3, child: chip(c)),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: candidate.isNotEmpty
                      ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
                      : null,
                ),
                child: chip(c),
              ),
            ),
          ),
        if (circuits.length > 1)
          ActionChip(
            avatar: const Icon(Icons.swap_vert, size: 16),
            label: Text(s('plantCircuitsReorder')),
            tooltip: s('plantCircuitsReorderTitle'),
            onPressed: () => _showCircuitOrderSheet(context, ref, circuits, s),
          ),
      ],
    );
  }
}

/// Feuille « Ordre des circuits » : liste à poignées de glisser et flèches
/// haut/bas, plus simple que de glisser les puces. Chaque changement est
/// enregistré tout de suite (puces et rapport suivent cet ordre).
Future<void> _showCircuitOrderSheet(
  BuildContext context,
  WidgetRef ref,
  List<PlantCircuit> circuits,
  String Function(String) s,
) {
  final items = [...circuits];
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (sheetContext) => StatefulBuilder(
      builder: (ctx, setState) {
        void move(int from, int to) {
          if (to < 0 || to >= items.length || from == to) return;
          setState(() => items.insert(to, items.removeAt(from)));
          ref.read(plantControllerProvider.notifier).reorderCircuits([for (final c in items) c.id]);
        }

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                  child: Text(
                    s('plantCircuitsReorderTitle'),
                    style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(s('plantCircuitsReorderHint'), style: Theme.of(ctx).textTheme.bodySmall),
                ),
                Flexible(
                  child: ReorderableListView(
                    shrinkWrap: true,
                    buildDefaultDragHandles: false,
                    onReorder: (oldIndex, newIndex) => move(oldIndex, newIndex > oldIndex ? newIndex - 1 : newIndex),
                    children: [
                      for (var i = 0; i < items.length; i++)
                        ListTile(
                          key: ValueKey(items[i].id),
                          leading: Icon(items[i].icon, color: items[i].color),
                          title: Text('${i + 1}. ${s(items[i].labelKey)}', style: const TextStyle(fontWeight: FontWeight.w600)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.keyboard_arrow_up),
                                onPressed: i == 0 ? null : () => move(i, i - 1),
                              ),
                              IconButton(
                                icon: const Icon(Icons.keyboard_arrow_down),
                                onPressed: i == items.length - 1 ? null : () => move(i, i + 1),
                              ),
                              ReorderableDragStartListener(
                                index: i,
                                child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _CircuitTabs extends ConsumerWidget {
  final List<PlantCircuit> circuits;
  final DateTime day;
  const _CircuitTabs({required this.circuits, required this.day});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (circuits.isEmpty) return const SizedBox.shrink();
    final selected = selectedPlantCircuit(circuits, ref.watch(plantListCircuitProvider));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlantCircuitChips(circuits: circuits),
        const SizedBox(height: 14),
        _CircuitSection(circuit: selected, day: day),
      ],
    );
  }
}

class _CircuitSection extends ConsumerWidget {
  final PlantCircuit circuit;
  final DateTime day;
  const _CircuitSection({required this.circuit, required this.day});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    ref.watch(plantControllerProvider);
    final controller = ref.read(plantControllerProvider.notifier);
    String s(String key) => tr(locale, key);
    final points = controller.pointsOf(circuit);
    if (points.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(circuit.icon, color: circuit.color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s(circuit.labelKey),
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              Container(
                width: 26,
                height: 4,
                decoration: BoxDecoration(
                  color: circuit.color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ResponsiveWrapGrid(
            minItemWidth: 340,
            spacing: 10,
            children: [for (final p in points) _PointTile(point: p, day: day)],
          ),
        ],
      ),
    );
  }
}

class _PointTile extends ConsumerWidget {
  final SamplePoint point;
  final DateTime day;
  const _PointTile({required this.point, required this.day});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final controller = ref.read(plantControllerProvider.notifier);
    String s(String key) => tr(locale, key);
    final status = controller.status(point, day);
    final color = plantStatusColor(status, scheme);
    final analysis = controller.analysisOn(point.id, day);
    final outParams = analysis == null
        ? const <PlantParam>[]
        : controller.outOfRange(point, analysis);
    final latest = controller.latest(point.id);

    final detail = switch (status) {
      PlantStatus.ok => s('plantStatusOk'),
      PlantStatus.outOfRange =>
        '${s('plantStatusOut')} : ${outParams.map((p) => s(p.labelKey)).join(', ')}',
      PlantStatus.missing =>
        latest == null
            ? s('plantNeverAnalysed')
            : '${s('plantLastAnalysis')} : ${DateFormat('d MMM', locale.languageCode).format(latest.date)}',
    };

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => context.push('/plant/point/${point.id}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(color: point.circuit.color, width: 3),
                ),
                child: Center(
                  child: Text(
                    point.code,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: status == PlantStatus.missing
                          ? scheme.surface
                          : Colors.white,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      point.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                    ),
                    Text(
                      point.equipment,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: status == PlantStatus.missing
                            ? scheme.onSurfaceVariant
                            : color,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.visibility_outlined, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fiche rapide d'un point (depuis le schéma) : dernière analyse et accès à
/// la saisie, aux détails et tendances.
Future<void> showPlantPointSheet(BuildContext context, SamplePoint point) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) => _PointSheet(point: point),
  );
}

class _PointSheet extends ConsumerWidget {
  final SamplePoint point;
  const _PointSheet({required this.point});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final role = ref.watch(currentRoleProvider);
    final day = ref.watch(plantDayProvider);
    ref.watch(plantControllerProvider);
    final controller = ref.read(plantControllerProvider.notifier);
    String s(String key) => tr(locale, key);
    final analysis =
        controller.analysisOn(point.id, day) ?? controller.latest(point.id);
    final status = controller.status(point, day);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: point.circuit.color,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      point.code,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          point.name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                        Text(
                          '${s(point.circuit.labelKey)} · ${point.equipment}',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PlantStatusChip(status: status),
                ],
              ),
              const SizedBox(height: 14),
              if (analysis == null)
                Text(
                  s('plantNeverAnalysed'),
                  style: TextStyle(color: scheme.onSurfaceVariant),
                )
              else ...[
                for (final a
                    in controller.analysesOnDay(point.id, day).isEmpty
                        ? [analysis]
                        : (controller.analysesOnDay(point.id, day).toList()
                            ..sort(
                              (x, y) =>
                                  x.samplingTime.compareTo(y.samplingTime),
                            ))) ...[
                  Text(
                    '${s('plantAnalysisOf')} ${DateFormat('EEEE d MMMM yyyy', locale.languageCode).format(a.date)} · ${a.samplingTime}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 8),
                  PlantValuesTable(point: point, analysis: a),
                  const SizedBox(height: 10),
                ],
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  if (role.canEnterData)
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: accentColor,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () {
                          Navigator.of(context).pop();
                          context.push(
                            '/plant/entry/${point.id}?date=${plantDateKey(day)}',
                          );
                        },
                        icon: const Icon(Icons.edit_note),
                        label: Text(s('plantEnter')),
                      ),
                    ),
                  if (role.canEnterData) const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).pop();
                        context.push('/plant/point/${point.id}');
                      },
                      icon: const Icon(Icons.show_chart),
                      label: Text(s('plantDetailsTrends')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PlantStatusChip extends ConsumerWidget {
  final PlantStatus status;
  const PlantStatusChip({super.key, required this.status});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final color = plantStatusColor(status, scheme);
    final key = switch (status) {
      PlantStatus.ok => 'plantStatusOk',
      PlantStatus.outOfRange => 'plantStatusOut',
      PlantStatus.missing => 'plantStatusMissing',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Text(
        tr(locale, key),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }
}

/// Tableau des valeurs d'une analyse : paramètre, valeur, unité, seuil,
/// valeur hors seuil en rouge. Toucher un paramètre numérique ouvre sa
/// courbe de tendance.
class PlantValuesTable extends ConsumerWidget {
  final SamplePoint point;
  final PlantAnalysis analysis;
  const PlantValuesTable({
    super.key,
    required this.point,
    required this.analysis,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final controller = ref.read(plantControllerProvider.notifier);
    String s(String key) => tr(locale, key);

    final rows = <Widget>[];
    for (final param in point.params) {
      final value = analysis.values[param.key];
      final out = controller.isOut(point.id, param, value);
      final t = controller.threshold(point.id, param.key);
      final variation = param.isNumeric
          ? controller.variation(point.id, param.key, at: analysis.date)
          : null;
      final color = out == true
          ? scheme.error
          : (out == false ? statusOk : scheme.onSurface);
      final text = value == null
          ? '—'
          : param.isNumeric
          ? '${formatNumber((value as num).toDouble())}${param.unit.isEmpty ? '' : ' ${param.unit}'}'
          : s('$value');
      rows.add(
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: param.isNumeric
              ? () =>
                    context.push('/plant/point/${point.id}/trend/${param.key}')
              : null,
          child: Container(
            decoration: out == true
                ? BoxDecoration(
                    color: statusBad.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: statusBad.withValues(alpha: 0.35)),
                  )
                : null,
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
            child: Row(
              children: [
                if (out == true)
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: scheme.error,
                  )
                else
                  const SizedBox(width: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    s(param.labelKey),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (t != null && param.isNumeric)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(
                      t.label(formatNumber),
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      text,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                        color: color,
                      ),
                    ),
                    if (variation != null) ...[
                      const SizedBox(height: 2),
                      PlantVariationBadge(variation: variation),
                    ],
                  ],
                ),
                if (param.isNumeric)
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(children: rows),
    );
  }
}
