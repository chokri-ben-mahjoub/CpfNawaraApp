import 'dart:convert';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/l10n/app_strings.dart' show currentAppName;
import '../../core/export/docx_table_exporter.dart';
import '../../core/export/docx_writer.dart';
import '../../core/export/export_table.dart';
import '../../core/export/pdf_export_settings.dart';
import '../../core/lab/pigging_repository.dart';

const _slate = PdfColor.fromInt(0xFF44546A);
const _blue = PdfColor.fromInt(0xFF5B9BD5);
const _greyCell = PdfColor.fromInt(0xFFD9D9D9);
const _border = PdfColor.fromInt(0xFF1F1F1F);

/// Polices standard du PDF : on retire ce qu'elles ne savent pas dessiner.
String _safe(String text) => String.fromCharCodes(text.runes.where((c) => c < 256));

String _date(String key) {
  final d = DateTime.tryParse(key);
  return d == null ? key : DateFormat('dd-MMM-yy', 'en').format(d);
}

pw.Widget _cell(String text, {PdfColor? bg, PdfColor? fg, bool bold = false, double size = 8, double? height, pw.Alignment align = pw.Alignment.center}) {
  return pw.Container(
    height: height,
    alignment: align,
    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3),
    decoration: pw.BoxDecoration(color: bg, border: pw.Border.all(color: _border, width: 0.5)),
    child: pw.Text(
      _safe(text),
      textAlign: align == pw.Alignment.centerLeft ? pw.TextAlign.left : pw.TextAlign.center,
      style: pw.TextStyle(fontSize: size, color: fg ?? PdfColors.black, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
    ),
  );
}

/// Tableau d'une flowline, comme la feuille Excel : titre « <Flowline>
/// Flowline Pigging Operation », puis Pigging Run / Pig Type / Date /
/// Analysis Result (Salt, Iron, Sand en W%) / Sludge Collected (kg) ; les
/// commentaires des runs suivent sous le tableau.
pw.Widget piggingFlowlineTable(String flowline, List<PiggingRun> runs) {
  const runFlex = 9, typeFlex = 14, dateFlex = 11, resFlex = 9, sludgeFlex = 11, volFlex = 15;
  const headH = 22.0, rowH = 20.0;

  pw.Widget head(String text, int flex) =>
      pw.Expanded(flex: flex, child: _cell(text, bg: _slate, fg: PdfColors.white, bold: true, size: 7.5, height: headH * 2));
  pw.Widget sub(String text) =>
      pw.Expanded(child: _cell(text, bg: _slate, fg: PdfColors.white, bold: true, size: 7.5, height: headH));

  final commented = runs.where((r) => r.comment.trim().isNotEmpty).toList();
  final photos = <(String, pw.MemoryImage)>[];
  for (final r in runs) {
    if (r.photo == null) continue;
    try {
      photos.add((r.runLabel, pw.MemoryImage(base64Decode(r.photo!))));
    } catch (_) {}
  }

  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Container(
        color: _blue,
        padding: const pw.EdgeInsets.symmetric(vertical: 5),
        alignment: pw.Alignment.center,
        child: pw.Text(
          _safe('${flowline.isEmpty ? '-' : flowline} Flowline Pigging Operation'),
          style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        ),
      ),
      pw.Row(children: [
        head('Pigging Run', runFlex),
        head('Pig Type', typeFlex),
        head('Date', dateFlex),
        pw.Expanded(
          flex: resFlex * 3,
          child: pw.Column(children: [
            _cell('Analysis Result', bg: _slate, fg: PdfColors.white, bold: true, size: 7.5, height: headH),
            pw.Row(children: [sub('Salt (W%)'), sub('Iron (W%)'), sub('Sand (W%)')]),
          ]),
        ),
        head('Sludge Collected (kg)', sludgeFlex),
        head('Est. Condensate collected in test separator (m³)', volFlex),
        head('Est. Water collected in test separator (m³)', volFlex),
      ]),
      for (final r in runs)
        pw.Row(children: [
          pw.Expanded(flex: runFlex, child: _cell(r.runLabel, bg: _greyCell, bold: true, height: rowH)),
          pw.Expanded(flex: typeFlex, child: _cell(r.pigType, height: rowH)),
          pw.Expanded(flex: dateFlex, child: _cell(_date(r.date), height: rowH)),
          pw.Expanded(flex: resFlex, child: _cell(piggingNumber(r.salt), height: rowH)),
          pw.Expanded(flex: resFlex, child: _cell(piggingNumber(r.iron), height: rowH)),
          pw.Expanded(flex: resFlex, child: _cell(piggingNumber(r.sand), height: rowH)),
          pw.Expanded(flex: sludgeFlex, child: _cell(piggingNumber(r.sludgeKg), height: rowH)),
          pw.Expanded(flex: volFlex, child: _cell(piggingNumber(r.condensateM3), height: rowH)),
          pw.Expanded(flex: volFlex, child: _cell(piggingNumber(r.waterM3), height: rowH)),
        ]),
      for (final r in commented)
        pw.Row(children: [
          pw.Expanded(flex: runFlex, child: _cell(r.runLabel, bg: _greyCell, bold: true, size: 7.5, align: pw.Alignment.centerLeft)),
          pw.Expanded(
            flex: typeFlex + dateFlex + resFlex * 3 + sludgeFlex + volFlex * 2,
            child: _cell(r.comment, size: 7.5, align: pw.Alignment.centerLeft),
          ),
        ]),
      if (photos.isNotEmpty) ...[
        pw.SizedBox(height: 8),
        pw.Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final (label, img) in photos)
              pw.Column(children: [
                pw.Image(img, height: 140, fit: pw.BoxFit.contain),
                pw.SizedBox(height: 2),
                pw.Text(_safe(label), style: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold)),
              ]),
          ],
        ),
      ],
    ],
  );
}

/// Blocs « Pigging Operation » (un tableau par flowline) à insérer dans un
/// rapport existant ; vide s'il n'y a aucun run.
List<pw.Widget> piggingPdfSections(List<PiggingRun> runs) {
  if (runs.isEmpty) return const [];
  final groups = groupPiggingByFlowline(runs);
  return [
    for (final e in groups.entries) ...[
      pw.SizedBox(height: 14),
      piggingFlowlineTable(e.key, e.value),
    ],
  ];
}

/// PDF autonome des runs fournis (une flowline par tableau).
Future<Uint8List> buildPiggingPdf({required List<PiggingRun> runs, String? subtitle}) async {
  final doc = pw.Document(title: 'Flowline Pigging Operation');
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(24),
      build: (_) => [
        pw.Center(
          child: pw.Text(
            'Flowline Pigging Operation',
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: _slate),
          ),
        ),
        if (subtitle != null && subtitle.isNotEmpty)
          pw.Center(child: pw.Text(_safe(subtitle), style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700))),
        ...piggingPdfSections(runs),
      ],
    ),
  );
  return doc.save();
}

/// Tableau d'export (Excel / CSV / PDF générique) des runs de pigging.
ExportTable piggingExportTable(List<PiggingRun> runs) => ExportTable(
  name: 'Pigging Operation',
  headers: const [
    'Flowline',
    'Pigging Run',
    'Pig Type',
    'Date',
    'Salt (W%)',
    'Iron (W%)',
    'Sand (W%)',
    'Sludge Collected (kg)',
    'Est. Condensate collected in test separator during pigging operation (m³)',
    'Est. Water collected in test separator during pigging operation (m³)',
    'Comment',
    'Operator',
  ],
  rows: [
    for (final e in groupPiggingByFlowline(runs).entries)
      for (final r in e.value)
        [e.key, r.runLabel, r.pigType, DateOnly(r.day), r.salt, r.iron, r.sand, r.sludgeKg, r.condensateM3, r.waterM3, r.comment, r.operatorName],
  ],
);

/// Blocs Word « Pigging Operation » (un tableau par flowline, puis le
/// commentaire et la photo de chaque run) à insérer dans un document Word.
List<DocxBlock> piggingDocxBlocks(List<PiggingRun> runs, PdfExportSettings cfg) {
  final wl = DocxLook(cfg);
  final k = cfg.textScale;
  final blocks = <DocxBlock>[];
  for (final e in groupPiggingByFlowline(runs).entries) {
    blocks.add(wl.title('${_safe(e.key)} Flowline Pigging Operation', cfg.style.tableTitle, size: 12, before: 18, after: 4));
    blocks.add(
      wl.table(
        headers: ['Pigging Run', 'Pig Type', 'Date', 'Salt (W%)', 'Iron (W%)', 'Sand (W%)', 'Sludge Collected (kg)', 'Est. Condensate collected in test separator (m³)', 'Est. Water collected in test separator (m³)', 'Comment'],
        weights: [1.3, 1.8, 1.5, 1.1, 1.1, 1.1, 1.6, 2, 2, 2.2],
        fontSize: 8.5 * k,
        rows: [
          for (final r in e.value)
            [
              DocxCell.text(_safe(r.runLabel)),
              DocxCell.text(_safe(r.pigType)),
              DocxCell.text(_date(r.date), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.salt), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.iron), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.sand), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.sludgeKg), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.condensateM3), align: DocxAlign.center),
              DocxCell.text(piggingNumber(r.waterM3), align: DocxAlign.center),
              DocxCell.text(_safe(r.comment)),
            ],
        ],
      ),
    );
    for (final r in e.value) {
      if (r.photo == null) continue;
      try {
        final raw = base64Decode(r.photo!);
        blocks.add(DocxPara.text(_safe(r.runLabel), bold: true, size: 9, color: '0B1E2D', spaceBefore: 8, spaceAfter: 2, keepNext: true));
        blocks.add(DocxImage(raw, width: 150 * docxImageRatio(raw), height: 150));
      } catch (_) {}
    }
  }
  return blocks;
}

/// Word autonome des runs fournis.
Future<Uint8List> buildPiggingDocx({required List<PiggingRun> runs, String? subtitle}) async {
  final cfg = await PdfExportSettings.load();
  final wl = DocxLook(cfg);
  return wl
      .document(
        blocks: [
          DocxPara.text('Flowline Pigging Operation', align: DocxAlign.center, bold: true, size: 16 * cfg.textScale, color: '44546A'),
          if (subtitle != null && subtitle.isNotEmpty) DocxPara.text(_safe(subtitle), align: DocxAlign.center, size: 10 * cfg.textScale, color: '757575'),
          ...piggingDocxBlocks(runs, cfg),
        ],
        title: 'Flowline Pigging Operation',
        headerName: currentAppName,
        landscape: true,
      )
      .encode();
}
