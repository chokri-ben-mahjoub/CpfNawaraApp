import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/config/shared_config.dart';
import '../../core/export/docx_table_exporter.dart';
import '../../core/export/docx_writer.dart';
import '../../core/export/pdf_export_settings.dart';
import '../../core/lab/gas_bottle_repository.dart';

const _navy = PdfColor.fromInt(0xFF0B1E2D);
const _border = PdfColor.fromInt(0xFF1F1F1F);

/// Relevé des bouteilles de gaz et heure de lecture, repris sur la dernière
/// page d'un rapport (Relevé puits).
class GasBottlesSurvey {
  final List<GasBottle> bottles;
  final String readingTime;
  const GasBottlesSurvey(this.bottles, this.readingTime);
}

String _safe(String text) => String.fromCharCodes(text.runes.where((c) => c < 256));

String _pressure(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Charge les bouteilles ; null s'il n'y en a aucune ou en cas d'erreur.
Future<GasBottlesSurvey?> loadGasBottlesSurvey() async {
  try {
    final bottles = await loadGasBottles();
    if (bottles.isEmpty) return null;
    var time = await loadGasBottlesReadingTime();
    final date = DateTime.tryParse(await loadGasBottlesReadingDate());
    if (date != null) {
      final d = '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
      time = '$d $time'.trim();
    }
    return GasBottlesSurvey(bottles, time);
  } catch (_) {
    return null;
  }
}

pw.Widget _cell(String text, {PdfColor? bg, PdfColor? fg, bool bold = false, pw.Alignment align = pw.Alignment.center}) => pw.Container(
  alignment: align,
  padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
  decoration: pw.BoxDecoration(color: bg, border: pw.Border.all(color: _border, width: 0.5)),
  child: pw.Text(
    _safe(text),
    style: pw.TextStyle(fontSize: 8.5, color: fg ?? PdfColors.black, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
  ),
);

/// Dernière page PDF : titre, heure de lecture et tableau des bouteilles.
List<pw.Widget> gasBottlesPdfSections(GasBottlesSurvey? survey, String Function(String) s) {
  if (survey == null) return const [];
  return [
    pw.NewPage(),
    pw.Text(_safe(s('plantGasBottlesSurveyTitle')), style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: _navy)),
    if (survey.readingTime.isNotEmpty) ...[
      pw.SizedBox(height: 4),
      pw.Text(
        _safe('${s('plantGasBottlesReadingTime')}: ${survey.readingTime}'),
        style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: _navy),
      ),
    ],
    pw.SizedBox(height: 6),
    pw.Row(children: [
      pw.Expanded(flex: 6, child: _cell(s('plantGasBottlesColCylinder'), bg: _navy, fg: PdfColors.white, bold: true)),
      pw.Expanded(flex: 3, child: _cell(s('plantGasBottlesColPressure'), bg: _navy, fg: PdfColors.white, bold: true)),
      pw.Expanded(flex: 5, child: _cell(s('plantGasBottlesColLocation'), bg: _navy, fg: PdfColors.white, bold: true)),
    ]),
    for (final b in survey.bottles)
      pw.Row(children: [
        pw.Expanded(flex: 6, child: _cell(b.label, align: pw.Alignment.centerLeft)),
        pw.Expanded(flex: 3, child: _cell('${_pressure(b.pressure)} bars')),
        pw.Expanded(flex: 5, child: _cell(b.location)),
      ]),
  ];
}

/// Dernière page Word : saut de page, puis le même tableau.
List<DocxBlock> gasBottlesDocxBlocks(GasBottlesSurvey? survey, PdfExportSettings cfg, String Function(String) s) {
  if (survey == null) return const [];
  final wl = DocxLook(cfg);
  return [
    const DocxPageBreak(),
    wl.title(s('plantGasBottlesSurveyTitle'), cfg.style.tableTitle, size: 12, before: 0, after: 4),
    if (survey.readingTime.isNotEmpty)
      DocxPara.text('${s('plantGasBottlesReadingTime')}: ${survey.readingTime}', bold: true, size: 9, color: '0B1E2D', spaceAfter: 4, keepNext: true),
    wl.table(
      headers: [s('plantGasBottlesColCylinder'), s('plantGasBottlesColPressure'), s('plantGasBottlesColLocation')],
      weights: [3, 1.5, 2.5],
      fontSize: 8.5 * cfg.textScale,
      rows: [
        for (final b in survey.bottles)
          [
            DocxCell.text(_safe(b.label)),
            DocxCell.text('${_pressure(b.pressure)} bars', align: DocxAlign.center),
            DocxCell.text(_safe(b.location), align: DocxAlign.center),
          ],
      ],
    ),
  ];
}
