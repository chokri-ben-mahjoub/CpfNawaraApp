import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../branding/app_logo.dart';
import '../l10n/app_strings.dart';
import 'export_table.dart';
import 'pdf_chart.dart';
import 'pdf_export_settings.dart';
import 'pdf_style.dart';

const _navy = PdfColor.fromInt(0xFF0B1E2D);
const _grey = PdfColor.fromInt(0xFF757575);

/// Document PDF générique (une section tableau par [ExportTable]) : le
/// troisième format proposé par `chooseExport`, à côté d'Excel et CSV, pour
/// les exports déjà en place dans l'app (alertes, historique, stock...) —
/// voir `export_service.dart`.
///
/// Polices standard du PDF (Helvetica) : les caractères accentués français
/// sont pris en charge, pas les tirets longs ni ≤ / ≥ (remplacés).
class PdfTableExporter {
  static final _dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');
  static final _dateFormat = DateFormat('dd/MM/yyyy');

  static Future<Uint8List> encode(
    List<ExportTable> tables, {
    required String title,
    String operatorName = '',
    List<PdfReportChart> charts = const [],

    /// Remplace le nom de l'app dans l'en-tête des pages (ex: rapport des relevés puits).
    String? headerName,

    /// Réglages à utiliser à la place de ceux enregistrés (aperçu en direct
    /// pendant l'édition, avant enregistrement).
    PdfExportSettings? settings,
  }) async {
    final cfg = settings ?? await PdfExportSettings.load();
    final look = PdfLook(cfg);
    final k = cfg.textScale;
    final safeTitle = _safe(title);
    final doc = pw.Document(title: safeTitle, author: currentAppName);
    final logo = currentAppLogo;
    final logoImage = logo == null || !cfg.showLogo ? null : pw.MemoryImage(logo);
    final generated = cfg.stamp();

    // Beaucoup de colonnes (analyses usine...) : texte plus petit et marge
    // réduite, sinon les en-têtes se retrouvent coupés lettre par lettre.
    final maxColumns = tables.isEmpty ? 0 : tables.map((t) => t.headers.length).reduce((a, b) => a > b ? a : b);
    final fontSize = maxColumns > 12
        ? 6.5 * k
        : maxColumns > 8
            ? 7.5 * k
            : 8.5 * k;
    final cellPadding = maxColumns > 8
        ? pw.EdgeInsets.symmetric(horizontal: maxColumns > 12 ? 2.5 : 3, vertical: 4)
        : const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5);

    final sections = <pw.Widget>[];
    final chartWidgets = <pw.Widget>[
      if (cfg.charts != PdfChartsPosition.hidden)
        for (final chart in charts) ...[pw.SizedBox(height: 16), buildPdfChartSection(chart, look: look)],
    ];
    if (cfg.charts == PdfChartsPosition.before) sections.addAll(chartWidgets);
    // Largeur utile de la page, pour répartir les colonnes (voir _columnWidths).
    var pageFormat = switch (cfg.orientation) {
      PdfOrientation.portrait => PdfPageFormat.a4,
      PdfOrientation.landscape => PdfPageFormat.a4.landscape,
      PdfOrientation.auto => maxColumns > 6 ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
    };
    final margin = look.margin(20, 24);
    // Trop de colonnes pour tenir en A4 sans couper de mot avec une police
    // lisible (analyses usine : une trentaine de colonnes) : page A3 paysage,
    // l'impression A4 « ajuster à la page » donne la même chose en plus net à l'écran.
    if (pageFormat.width > pageFormat.height &&
        tables.any((t) => _columnWidths(t, 5.5, pageFormat.width - margin.left - margin.right, cellPadding.left) == null)) {
      pageFormat = PdfPageFormat.a3.landscape;
    }
    final available = pageFormat.width - margin.left - margin.right;
    for (final table in tables) {
      // Police réduite jusqu'à ce que chaque colonne tienne sans couper de mot.
      var tableFont = fontSize;
      Map<int, pw.TableColumnWidth>? widths;
      while (true) {
        widths = _columnWidths(table, tableFont, available, cellPadding.left);
        if (widths != null || tableFont <= 4.5) break;
        tableFont -= 0.25;
      }
      sections.add(pw.SizedBox(height: cfg.style.table.spaceBeforeTable));
      sections.add(look.title(_safe(table.name), cfg.style.tableTitle, size: 12, color: _navy));
      sections.add(pw.SizedBox(height: cfg.style.table.spaceAfterTitle));
      sections.add(
        look.table(
          headers: table.headers.map(_safe).toList(),
          data: [for (final row in table.rows) row.map(_cell).toList()],
          columnWidths: widths,
          fontSize: tableFont,
          cellPadding: cellPadding,
          highlight: {
            for (var r = 0; r < table.rows.length; r++)
              for (var c = 0; c < table.rows[r].length; c++)
                if (table.rows[r][c] is AlertCell) (r, c),
          },
        ),
      );
    }

    if (cfg.charts == PdfChartsPosition.after) sections.addAll(chartWidgets);

    final dateText = '${(dataLanguage == 'en' ? 'Generated on' : 'Genere le')} $generated';
    final footerParts = [
      if (cfg.datePlacement == PdfDatePlacement.footer) dateText,
      if (cfg.showOperator && operatorName.isNotEmpty) _safe(operatorName),
      if (cfg.footerText.trim().isNotEmpty) _safe(cfg.footerText.trim()),
    ];

    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: pageFormat,
          margin: margin,
          buildBackground: look.background,
        ),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Row(
              children: [
                if (logoImage != null) ...[pw.Image(logoImage, height: 20), pw.SizedBox(width: 8)],
                if (cfg.showAppName)
                  pw.Text(
                    _safe(headerName ?? currentAppName),
                    style: look.note(cfg.style.pageHeader, size: 12 * k, color: look.accent, bold: true),
                  ),
                pw.Spacer(),
                if (cfg.showTitle) pw.Text(safeTitle, style: look.note(cfg.style.pageHeader, size: 9 * k, color: _grey)),
                if (cfg.datePlacement == PdfDatePlacement.header) ...[
                  if (cfg.showTitle) pw.SizedBox(width: 10),
                  pw.Text(generated, style: look.note(cfg.style.pageHeader, size: 9 * k, color: _navy, bold: true)),
                ],
              ],
            ),
            if (cfg.headerText.trim().isNotEmpty)
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 2),
                child: pw.Text(_safe(cfg.headerText.trim()), style: look.note(cfg.style.pageHeader, size: 8.5 * k, color: _grey)),
              ),
            pw.Divider(color: look.accent, thickness: 1.5),
          ],
        ),
        footer: (context) => pw.Row(
          children: [
            pw.Text(footerParts.join(' - '), style: look.note(cfg.style.pageFooter, size: 8 * k, color: _grey)),
            pw.Spacer(),
            if (cfg.showPageNumbers)
              pw.Text(
                '${context.pageNumber} / ${context.pagesCount}',
                style: look.note(cfg.style.pageFooter, size: 8 * k, color: _grey),
              ),
          ],
        ),
        build: (context) => [
          // Bandeaux : jaune (nom du rapport / de l'app) puis bleu (titre).
          pw.Container(
            width: double.infinity,
            color: const PdfColor.fromInt(0xFFFFFF00),
            padding: const pw.EdgeInsets.symmetric(vertical: 4),
            alignment: pw.Alignment.center,
            child: pw.Text(_safe(headerName ?? currentAppName), style: pw.TextStyle(fontSize: 11 * k)),
          ),
          pw.SizedBox(height: 6),
          if (cfg.showTitle)
            pw.Container(
              color: const PdfColor.fromInt(0xFF5B9BD5),
              padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: pw.Text(safeTitle.replaceAll('_', ' '), style: pw.TextStyle(fontSize: 11 * k, fontWeight: pw.FontWeight.bold)),
            ),
          if (cfg.datePlacement == PdfDatePlacement.top)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 3),
              child: pw.Text(dateText, style: look.note(cfg.style.secondary, size: 10 * k, color: _grey)),
            ),
          ...sections,
        ],
      ),
    );
    return doc.save();
  }

  /// Largeurs en points : chaque colonne a au moins la place de son mot le
  /// plus long (en-tête compris) et une colonne courte (date, heure, nombre)
  /// reste sur une seule ligne ; le reste de la page va aux colonnes de texte
  /// long (commentaire, aspect), qui passent à la ligne. Retourne null si les
  /// minimums ne tiennent pas dans [available] à cette taille de police.
  static Map<int, pw.TableColumnWidth>? _columnWidths(ExportTable table, double fontSize, double available, double padH) {
    const textCap = 30;
    final n = table.headers.length;
    final minW = List<double>.filled(n, 0);
    final wantW = List<double>.filled(n, 0);
    final wraps = List<bool>.filled(n, false);
    for (var c = 0; c < n; c++) {
      var headWord = 0;
      for (final w in _safe(table.headers[c]).split(RegExp(r'\s+'))) {
        if (w.length > headWord) headWord = w.length;
      }
      var maxLen = 0;
      var longestWord = 0;
      for (final row in table.rows) {
        if (c >= row.length) continue;
        final text = _cell(row[c]);
        if (text.length > maxLen) maxLen = text.length;
        for (final w in text.split(RegExp(r'\s+'))) {
          if (w.length > longestWord) longestWord = w.length;
        }
      }
      wraps[c] = maxLen > textCap;
      final cellMin = wraps[c] ? (longestWord > 18 ? 18 : longestWord) : maxLen;
      final cellWant = maxLen > textCap ? textCap : maxLen;
      final pad = 2 * padH + 2;
      minW[c] = [headWord * 0.64 * fontSize, cellMin * 0.58 * fontSize, 3 * fontSize].reduce((a, b) => a > b ? a : b) + pad;
      wantW[c] = [minW[c], cellWant * 0.58 * fontSize + pad].reduce((a, b) => a > b ? a : b);
    }
    final minTotal = minW.fold<double>(0, (a, b) => a + b);
    if (minTotal > available) return null;
    // Place restante : d'abord pour que les colonnes de texte atteignent leur
    // largeur souhaitée, puis répartie sur les colonnes qui passent à la ligne.
    var spare = available - minTotal;
    final widths = List<double>.from(minW);
    final grow = [for (var c = 0; c < n; c++) if (wantW[c] > minW[c]) c];
    final needTotal = grow.fold<double>(0, (a, c) => a + (wantW[c] - minW[c]));
    if (needTotal > 0) {
      final f = spare >= needTotal ? 1.0 : spare / needTotal;
      for (final c in grow) {
        widths[c] += (wantW[c] - minW[c]) * f;
      }
      spare -= needTotal * f;
    }
    if (spare > 0) {
      final targets = [for (var c = 0; c < n; c++) if (wraps[c]) c];
      final list = targets.isEmpty ? [for (var c = 0; c < n; c++) c] : targets;
      final base = list.fold<double>(0, (a, c) => a + widths[c]);
      for (final c in list) {
        widths[c] += spare * widths[c] / base;
      }
    }
    return {for (var c = 0; c < n; c++) c: pw.FixedColumnWidth(widths[c])};
  }

  static String _cell(Object? value) {
    if (value is AlertCell) return _cell(value.value);
    if (value == null) return '';
    if (value is DateOnly) return _dateFormat.format(value.date);
    if (value is DateTime) return _dateTimeFormat.format(value);
    if (value is int) return value.toString();
    if (value is double) {
      if (value.isNaN || value.isInfinite) return '';
      if (value == value.roundToDouble() && value.abs() < 1e15) return value.toInt().toString();
      // 4 décimales au plus à l'écran : les longues traînes (264.7629719999...) restent dans l'Excel.
      return double.parse(value.toStringAsFixed(4)).toString();
    }
    return _safe(value.toString());
  }

  static String _safe(String text) => text
      .replaceAll('—', '-')
      .replaceAll('–', '-')
      .replaceAll('≤', '<=')
      .replaceAll('≥', '>=')
      .replaceAll('’', "'")
      .replaceAll('…', '...');
}
