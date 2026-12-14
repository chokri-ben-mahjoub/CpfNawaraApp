import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_providers.dart';
import '../../../core/data/wells_repository.dart';
import '../../../core/export/docx_table_exporter.dart';
import '../../../core/export/export_service.dart';
import '../../../core/export/export_table.dart';
import '../../../core/lab/pigging_repository.dart';
import '../../lab/pigging_report.dart';
import '../../../core/export/pdf_chart.dart';
import '../../../core/export/report_tables.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/models/analysis_record.dart';
import '../../../core/models/analysis_type.dart';
import '../../../core/models/user_role.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/responsive.dart';
import 'widgets/record_edit_sheet.dart';

/// Historique complet et détaillé d'un puits : toutes les analyses, toutes
/// dates confondues, groupées par jour, avec filtre par type — contrairement
/// à l'aperçu (20 dernières) affiché sur la fiche puits.
class WellHistoryScreen extends ConsumerStatefulWidget {
  final String wellId;
  const WellHistoryScreen({super.key, required this.wellId});

  @override
  ConsumerState<WellHistoryScreen> createState() => _WellHistoryScreenState();
}

const _pageSize = 20;

class _WellHistoryScreenState extends ConsumerState<WellHistoryScreen> {
  String? _typeFilter; // null = tous les types
  int _page = 0;

  Future<void> _export(List<AnalysisRecord> records) async {
    final locale = ref.read(localeProvider);
    String s(String key) => tr(locale, key);
    final data = ref.read(wellsControllerProvider);
    final well = ref.read(wellsControllerProvider.notifier).wellById(widget.wellId);
    final pigging = await loadPiggingRunsForWell(name: well.name, code: well.code);
    if (!mounted) return;
    final base = analysesTable(data, records, s);
    await runExport(
      context: context,
      locale: locale,
      baseName: well.code,
      shareSubject: '${well.name} (${well.code})',
      tables: [base, if (pigging.isNotEmpty) piggingExportTable(pigging)],
      charts: _charts(data, records, s),
      docxBuilder: () => DocxTableExporter.encode(
        [if (!base.isEmpty) base],
        title: prettyExportName(well.code),
        extraBlocks: (cfg) => piggingDocxBlocks(pigging, cfg),
      ),
    );
  }

  /// Une courbe par type d'analyse présent dans [records] (valeur au fil du
  /// temps, triée par date) — affichée en tête du PDF exporté.
  List<PdfReportChart> _charts(WellsState data, List<AnalysisRecord> records, String Function(String) s) {
    final byType = <String, List<AnalysisRecord>>{};
    for (final record in records) {
      (byType[record.typeId] ??= []).add(record);
    }
    final typesById = {for (final t in data.analysisTypes) t.id: t};
    final typeIds = byType.keys.toList()..sort((a, b) => (typesById[a]?.label ?? a).compareTo(typesById[b]?.label ?? b));

    return [
      for (var i = 0; i < typeIds.length; i++)
        if (typesById[typeIds[i]] != null)
          PdfReportChart(
            title: '${typesById[typeIds[i]]!.shownLabel} (${typesById[typeIds[i]]!.unit})',
            series: [
              PdfChartSeries(
                label: typesById[typeIds[i]]!.shownLabel,
                color: pdfChartPalette[i % pdfChartPalette.length],
                points: (byType[typeIds[i]]!..sort((a, b) => a.dateTime.compareTo(b.dateTime)))
                    .map((r) => (r.dateTime, r.value))
                    .toList(),
              ),
            ],
          ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final data = ref.watch(wellsControllerProvider);
    final controller = ref.read(wellsControllerProvider.notifier);
    String s(String key) => tr(locale, key);

    final well = controller.wellById(widget.wellId);
    final allHistory = controller.recordsForWell(widget.wellId);
    final usedTypeIds = allHistory.map((r) => r.typeId).toSet();
    final filterTypes = data.analysisTypes.where((t) => usedTypeIds.contains(t.id)).toList()
      ..sort((a, b) => a.label.compareTo(b.label));

    final history = _typeFilter == null ? allHistory : allHistory.where((r) => r.typeId == _typeFilter).toList();

    // Pagination par bloc de [_pageSize] analyses (toutes dates confondues) —
    // l'historique complet d'un puits actif peut contenir des milliers de
    // lignes, trop pour un seul ListView.
    final totalPages = history.isEmpty ? 1 : (history.length / _pageSize).ceil();
    final page = _page.clamp(0, totalPages - 1);
    final pageRecords = history.skip(page * _pageSize).take(_pageSize).toList();

    final byDay = <DateTime, List<AnalysisRecord>>{};
    for (final record in pageRecords) {
      final day = DateTime(record.dateTime.year, record.dateTime.month, record.dateTime.day);
      (byDay[day] ??= []).add(record);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));

    final today = DateTime.now();
    final todayDay = DateTime(today.year, today.month, today.day);
    final yesterdayDay = todayDay.subtract(const Duration(days: 1));
    final dayHeaderFormat = DateFormat('EEEE d MMMM yyyy', locale.languageCode);
    final timeFormat = DateFormat('HH:mm');

    String dayLabel(DateTime day) {
      if (day == todayDay) return s('navToday');
      if (day == yesterdayDay) return s('wellHistoryYesterday');
      final label = dayHeaderFormat.format(day);
      return label[0].toUpperCase() + label.substring(1);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('${s('wellHistoryTitle')} · ${well.name}'),
        actions: [
          IconButton(
            tooltip: s('exportTooltip'),
            icon: const Icon(Icons.download_outlined),
            onPressed: () => _export(history),
          ),
        ],
      ),
      body: Column(
        children: [
          if (filterTypes.length > 1)
            Padding(
              padding: pagePadding(context, top: 12, bottom: 0),
              child: SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _FilterChip(
                      label: s('wellHistoryAllTypes'),
                      selected: _typeFilter == null,
                      onTap: () => setState(() {
                        _typeFilter = null;
                        _page = 0;
                      }),
                    ),
                    const SizedBox(width: 8),
                    for (final type in filterTypes) ...[
                      _FilterChip(
                        label: type.shownLabel,
                        selected: _typeFilter == type.id,
                        onTap: () => setState(() {
                          _typeFilter = type.id;
                          _page = 0;
                        }),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
              ),
            ),
          Expanded(
            child: history.isEmpty
                ? Center(
                    child: Text(s('wellHistoryEmpty'), style: TextStyle(color: scheme.onSurfaceVariant)),
                  )
                : ListView(
                    padding: pagePadding(context, top: 12, bottom: 24),
                    children: [
                      for (final day in days) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                          child: Text(
                            dayLabel(day),
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurfaceVariant),
                          ),
                        ),
                        Card(
                          child: Column(
                            children: [
                              for (var i = 0; i < byDay[day]!.length; i++) ...[
                                if (i > 0) Divider(height: 1, color: scheme.outlineVariant),
                                _DetailedHistoryTile(
                                  record: byDay[day]![i],
                                  type: controller.typeById(byDay[day]![i].typeId),
                                  timeFormat: timeFormat,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
          if (history.isNotEmpty)
            Padding(
              padding: pagePadding(context, top: 8, bottom: 12),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                    onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
                    icon: const Icon(Icons.chevron_left),
                    label: Text(s('paginationPrevious')),
                  ),
                  Text(
                    fill(s('paginationPageOf'), {'page': '${page + 1}', 'total': '$totalPages'}),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                    onPressed: page < totalPages - 1 ? () => setState(() => _page = page + 1) : null,
                    icon: const Icon(Icons.chevron_right),
                    label: Text(s('paginationNext')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: accentColor.withValues(alpha: 0.18),
      labelStyle: TextStyle(
        color: selected ? accentColor : scheme.onSurfaceVariant,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      side: BorderSide(color: selected ? accentColor : scheme.outlineVariant),
      backgroundColor: scheme.surface,
    );
  }
}

class _DetailedHistoryTile extends ConsumerWidget {
  final AnalysisRecord record;
  final AnalysisType type;
  final DateFormat timeFormat;

  const _DetailedHistoryTile({required this.record, required this.type, required this.timeFormat});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final locale = ref.watch(localeProvider);
    final role = ref.watch(currentRoleProvider);
    String s(String key) => tr(locale, key);
    final outOfRange = type.isOutOfRange(record.value);
    final statusColor = outOfRange ? scheme.error : Colors.green.shade600;

    return InkWell(
      onTap: role.canEnterData ? () => showRecordEditSheet(context, record: record, type: type) : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                outOfRange ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                color: statusColor,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(type.shownLabel, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      ),
                      Text(
                        '${record.value} ${type.unit}',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: statusColor),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${s('colService')} : ${s(record.serviceKey)}  ·  ${timeFormat.format(record.dateTime)}  ·  ${record.operatorName}'
                    '${record.startTime == null ? '' : '  ·  ${record.startTime}${record.endTime == null ? '' : ' – ${record.endTime}'}'}',
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                  ),
                  Text(
                    outOfRange
                        ? '${s('outOfRangeBadge')} (${type.min} – ${type.max} ${type.unit})'
                        : '${s('trendThreshold')} : ${type.min} – ${type.max} ${type.unit}',
                    style: TextStyle(color: statusColor, fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                  if (record.comment != null && record.comment!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      record.comment!,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5, fontStyle: FontStyle.italic),
                    ),
                  ],
                ],
              ),
            ),
            if (role.canEnterData) ...[
              const SizedBox(width: 4),
              Icon(Icons.edit_outlined, color: scheme.onSurfaceVariant, size: 18),
            ],
          ],
        ),
      ),
    );
  }
}
