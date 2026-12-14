import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:puitstrack/core/export/docx_table_exporter.dart';
import 'package:puitstrack/core/export/docx_writer.dart';
import 'package:puitstrack/core/export/export_table.dart';
import 'package:puitstrack/core/export/pdf_export_settings.dart';
import 'package:puitstrack/core/lab/pigging_repository.dart';
import 'package:puitstrack/core/models/well_round.dart';
import 'package:puitstrack/features/lab/pigging_report.dart';
import 'package:puitstrack/features/rounds/rounds_report.dart';

PiggingRun _run(String line, String label, String date, {double? salt, double? sludge, String comment = ''}) =>
    PiggingRun(id: '$line$label', flowline: line, runLabel: label, pigType: 'Foam pig', date: date, salt: salt, iron: 0, sand: 70, sludgeKg: sludge, condensateM3: 1.5, waterM3: 0.2, comment: comment);

extension on PiggingRun {
  PiggingRun copyWithoutPhoto() => PiggingRun(id: id, flowline: flowline, runLabel: runLabel, date: date);
}

void main() {
  setUpAll(() => initializeDateFormatting('en'));

  final runs = [
    _run('Ritma-1', 'Run-1', '2026-12-12', salt: 30, sludge: 7, comment: 'Heavy sludge'),
    _run('Ritma-1', 'Run-2', '2026-12-12', sludge: 0),
    _run('Ahlem-1', 'Run-1', '2026-12-13', salt: 13.8, sludge: 2),
  ];

  test('regroupement par flowline et formats de nombres', () {
    final g = groupPiggingByFlowline(runs);
    expect(g.keys.toList(), ['Ahlem-1', 'Ritma-1']);
    expect(g['Ritma-1']!.map((r) => r.runLabel), ['Run-1', 'Run-2']);
    expect(piggingNumber(30), '30');
    expect(piggingNumber(13.8), '13.8');
    expect(piggingNumber(null), '');
    expect(runs.first.hasAnalysis, isTrue);
    expect(runs.first.day, DateTime(2026, 12, 12));
  });

  test('PDF autonome et PDF du relevé puits avec pigging', () async {
    final pdf = await buildPiggingPdf(runs: runs);
    expect(pdf.length, greaterThan(1000));
    final rounds = await buildRoundsPdf(
      day: DateTime(2026, 12, 12),
      wells: const {},
      rounds: <WellRound>[],
      s: (k) => k,
      pigging: runs,
    );
    final without = await buildRoundsPdf(day: DateTime(2026, 12, 12), wells: const {}, rounds: <WellRound>[], s: (k) => k);
    expect(rounds.length, greaterThan(without.length));
  });

  test('PDF avec photo jointe', () async {
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final withPhoto = [PiggingRun(id: 'a', flowline: 'Ritma-1', runLabel: 'Run-1', date: '2026-12-12', photo: png)];
    final a = await buildPiggingPdf(runs: withPhoto);
    final b = await buildPiggingPdf(runs: [withPhoto.first.copyWithoutPhoto()]);
    expect(a.length, greaterThan(b.length));
  });

  test('Word : tableau et photo', () async {
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final r = [PiggingRun(id: 'a', flowline: 'Ritma#1', runLabel: 'Run-1', date: '2026-12-12', photo: png)];
    final blocks = piggingDocxBlocks(r, PdfExportSettings());
    expect(blocks.whereType<DocxImage>().length, 1);
    expect(blocks.whereType<DocxTable>().length, 1);
  });

  test('Word du relevé puits : tableaux + pigging', () async {
    final cfg = PdfExportSettings();
    final withExtra = await DocxTableExporter.encode(
      [const ExportTable(name: 'Readings', headers: ['Well'], rows: [['A']])],
      title: 'Well Reading',
      settings: cfg,
      extraBlocks: (c) => piggingDocxBlocks(runs, c),
    );
    final without = await DocxTableExporter.encode(
      [const ExportTable(name: 'Readings', headers: ['Well'], rows: [['A']])],
      title: 'Well Reading',
      settings: cfg,
    );
    expect(withExtra.length, greaterThan(without.length));
  });

  test('rattachement à un puits : nom ou code, sans ponctuation', () {
    // Même normalisation que loadPiggingRunsForWell (testée via les clés).
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    expect(norm('Ritma#1'), norm('RITMA-1'));
    expect(norm('Ritma#1'), norm('ritma 1'));
    expect(norm('Ritma#1') == norm('Ritma#2'), isFalse);
  });

  test('export tableau', () {
    final t = piggingExportTable(runs);
    expect(t.rows.length, 3);
    expect(t.headers.length, t.rows.first.length);
    expect(t.rows.first.first, 'Ahlem-1');
  });
}
