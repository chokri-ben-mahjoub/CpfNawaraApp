import 'dart:typed_data';

import 'package:intl/intl.dart';

import '../branding/app_logo.dart';
import '../l10n/app_strings.dart';
import 'docx_writer.dart';
import 'export_table.dart';
import 'pdf_export_settings.dart';
import 'pdf_style_set.dart';

/// RRGGBB d'une couleur ARGB entière (ex: celles des réglages PDF).
String docxHex(int argb) => (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

/// Nom de police Word pour la famille choisie dans les réglages PDF.
String docxFont(PdfFontFamily f) => switch (f) {
  PdfFontFamily.helvetica => 'Arial',
  PdfFontFamily.times => 'Times New Roman',
  PdfFontFamily.courier => 'Courier New',
};

DocxAlign docxAlign(PdfTextAlign a) => switch (a) {
  PdfTextAlign.left => DocxAlign.left,
  PdfTextAlign.center => DocxAlign.center,
  PdfTextAlign.right => DocxAlign.right,
};

/// Apparence Word reprise des mêmes réglages que le PDF (Réglages › Exports
/// PDF) : couleurs, style de tableau, police, taille, marges, orientation.
class DocxLook {
  final PdfExportSettings cfg;
  const DocxLook(this.cfg);

  String get accent => docxHex(cfg.accentArgb);
  String get header => docxHex(cfg.headerArgb);
  double get k => cfg.textScale;
  String get font => docxFont(cfg.style.cell.family);

  /// En-tête de colonne plein (styles 0 et 2, ou fond personnalisé).
  bool get filled => cfg.tableStyle == 0 || cfg.tableStyle == 2 || cfg.style.table.headerBgArgb != null;
  String? get headerFill => filled ? (cfg.style.table.headerBgArgb == null ? header : docxHex(cfg.style.table.headerBgArgb!)) : null;
  String get headerText => filled ? 'FFFFFF' : (cfg.tableStyle == 3 ? '000000' : header);

  /// Lignes alternées (style 2) : l'accent à 8 % sur blanc, comme le PDF.
  String? get stripe {
    if (cfg.tableStyle != 2) return null;
    final c = cfg.accentArgb;
    int mix(int v) => (v * 0.08 + 255 * 0.92).round();
    final r = mix((c >> 16) & 0xFF), g = mix((c >> 8) & 0xFF), b = mix(c & 0xFF);
    return docxHex((r << 16) | (g << 8) | b);
  }

  DocxTable table({
    required List<String> headers,
    required List<List<DocxCell>> rows,
    required List<double> weights,
    required double fontSize,
    List<int> groupStarts = const [],
    List<DocxCell>? headerCells,
  }) {
    final st = cfg.style.table;
    return DocxTable(
      header: headerCells ?? [for (final h in headers) DocxCell.text(h, color: headerText)],
      rows: rows,
      weights: weights,
      fontSize: fontSize,
      fullGrid: cfg.tableStyle != 1,
      borderColor: docxHex(st.borderArgb),
      borderWidth: st.borderWidth,
      padH: st.padH ?? 4,
      padV: st.padV ?? 3,
      headerFill: headerFill,
      headerColor: headerText,
      stripeFill: stripe,
      groupStarts: groupStarts,
    );
  }

  /// Bloc de titre au style choisi (police, taille, couleur, alignement).
  DocxPara title(String text, PdfTextStyleSpec s, {required double size, String color = '0B1E2D', double before = 0, double after = 0}) {
    return DocxPara(
      [
        DocxRun(
          text,
          bold: s.bold,
          italic: s.italic,
          color: s.colorArgb == null ? color : docxHex(s.colorArgb!),
          size: (s.size ?? size) * k,
        ),
      ],
      align: docxAlign(s.align),
      spaceBefore: before,
      spaceAfter: after,
      keepNext: true,
    );
  }

  /// En-tête / pied communs d'après les réglages.
  DocxDocument document({
    required List<DocxBlock> blocks,
    required String title,
    required String headerName,
    required bool landscape,
    bool a3 = false,
    String operatorName = '',
    double marginH = 24,
    double marginV = 20,
    Uint8List? logo,
    bool forceLogo = false,
    bool titleInHeader = true,
  }) {
    final generated = cfg.stamp();
    final dateText = '${dataLanguage == 'en' ? 'Generated on' : 'Genere le'} $generated';
    final footerParts = [
      if (cfg.datePlacement == PdfDatePlacement.footer) dateText,
      if (cfg.showOperator && operatorName.isNotEmpty) operatorName,
      if (cfg.footerText.trim().isNotEmpty) cfg.footerText.trim(),
    ];
    return DocxDocument(
      blocks: blocks,
      title: title,
      author: currentAppName,
      landscape: landscape,
      a3: a3,
      marginH: marginH * cfg.marginScale,
      marginV: marginV * cfg.marginScale,
      font: font,
      baseSize: 10 * k,
      headerLogo: (forceLogo || cfg.showLogo) ? logo : null,
      headerLeft: cfg.showAppName ? headerName : '',
      headerRight: [
        if (titleInHeader && cfg.showTitle && title.isNotEmpty) title,
        if (cfg.datePlacement == PdfDatePlacement.header) generated,
      ].join('   '),
      headerNote: cfg.headerText.trim(),
      accent: accent,
      footerText: footerParts.join(' - '),
      pageNumbers: cfg.showPageNumbers,
    );
  }

  /// Bandeaux du haut de page : jaune (nom du rapport / de l'app) puis bleu
  /// (titre), comme dans le PDF de tableaux.
  List<DocxBlock> banners({required String headerName, required String title, required String dateText}) => [
    DocxPara.text(headerName, align: DocxAlign.center, size: 11 * k, fill: 'FFFF00', spaceBefore: 2, spaceAfter: 0),
    DocxPara.text('', size: 3, spaceAfter: 0),
    if (cfg.showTitle)
      DocxPara.text(title.replaceAll('_', ' '), bold: true, size: 11 * k, fill: '5B9BD5', spaceAfter: 2),
    if (cfg.datePlacement == PdfDatePlacement.top)
      DocxPara.text(dateText, size: 10 * k, color: '757575', spaceBefore: 3),
  ];
}

/// Poids de colonne d'après le contenu (le mot le plus long de l'en-tête et
/// la longueur des cellules, bornés) : les colonnes courtes (dates, unités)
/// restent étroites, les colonnes de texte (commentaires) restent larges
/// sans écraser les autres — pas de mot coupé lettre par lettre.
List<double> docxColumnWeights(List<String> headers, List<List<String>> rows, {double? capacityChars}) {
  final n = headers.length;
  final minC = List<double>.filled(n, 0);
  final wantC = List<double>.filled(n, 0);
  final wraps = List<bool>.filled(n, false);
  for (var c = 0; c < n; c++) {
    var headWord = 0;
    for (final w in headers[c].split(RegExp(r'\s+'))) {
      if (w.length > headWord) headWord = w.length;
    }
    var cellMax = 0;
    var cellSum = 0;
    var cellWord = 0;
    for (final r in rows) {
      final text = c < r.length ? r[c] : '';
      if (text.length > cellMax) cellMax = text.length;
      cellSum += text.length;
      for (final w in text.split(RegExp(r'\s+'))) {
        if (w.length > cellWord) cellWord = w.length;
      }
    }
    wraps[c] = cellMax > 30;
    final cellMin = wraps[c] ? (cellWord > 18 ? 18 : cellWord) : cellMax;
    final avg = rows.isEmpty ? 0 : cellSum / rows.length;
    // Un en-tête gras est plus large qu'une valeur ; +1,5 pour le remplissage.
    minC[c] = [headWord * 1.2, cellMin * 1.1, 3.0].reduce((a, b) => a > b ? a : b) + 2.5;
    final want = wraps[c] ? 30.0 : [avg * 0.6 + cellMax * 0.4, cellMax.toDouble()].reduce((a, b) => a > b ? a : b);
    wantC[c] = [minC[c], want + 1.5].reduce((a, b) => a > b ? a : b);
  }
  if (capacityChars == null) {
    // Sans largeur connue : poids relatifs (tableaux de quelques colonnes).
    return [for (var c = 0; c < n; c++) wantC[c].clamp(5, 36).toDouble()];
  }
  final minTotal = minC.fold<double>(0, (a, b) => a + b);
  if (minTotal >= capacityChars) return minC;
  var spare = capacityChars - minTotal;
  final w = List<double>.from(minC);
  final needTotal = [for (var c = 0; c < n; c++) wantC[c] - minC[c]].fold<double>(0, (a, b) => a + b);
  if (needTotal > 0) {
    final f = spare >= needTotal ? 1.0 : spare / needTotal;
    for (var c = 0; c < n; c++) {
      w[c] += (wantC[c] - minC[c]) * f;
    }
    spare -= needTotal * f;
  }
  if (spare > 0) {
    final list = [for (var c = 0; c < n; c++) if (wraps[c]) c];
    final targets = list.isEmpty ? [for (var c = 0; c < n; c++) c] : list;
    final base = targets.fold<double>(0, (a, c) => a + w[c]);
    for (final c in targets) {
      w[c] += spare * w[c] / base;
    }
  }
  return w;
}

/// Document Word générique (une section tableau par [ExportTable]) : même
/// présentation que `PdfTableExporter` — bandeaux, titre de tableau, en-têtes
/// colorés répétés à chaque page, cellules hors seuil en rouge — mais en
/// tableaux Word modifiables.
class DocxTableExporter {
  static final _dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');
  static final _dateFormat = DateFormat('dd/MM/yyyy');

  static Future<Uint8List> encode(
    List<ExportTable> tables, {
    required String title,
    String operatorName = '',
    String? headerName,
    PdfExportSettings? settings,

    /// Blocs ajoutés après les tableaux (ex : sections avec photos).
    List<DocxBlock> Function(PdfExportSettings cfg)? extraBlocks,
  }) async {
    final cfg = settings ?? await PdfExportSettings.load();
    final look = DocxLook(cfg);
    final k = look.k;
    final name = headerName ?? currentAppName;
    final maxColumns = tables.isEmpty ? 0 : tables.map((t) => t.headers.length).reduce((a, b) => a > b ? a : b);
    final fontSize = maxColumns > 24
        ? 5.5 * k
        : maxColumns > 12
        ? 6.5 * k
        : maxColumns > 8
            ? 7.5 * k
            : 8.5 * k;
    final landscape = switch (cfg.orientation) {
      PdfOrientation.portrait => false,
      PdfOrientation.landscape => true,
      PdfOrientation.auto => maxColumns > 6,
    };
    final a3 = landscape && maxColumns > 16;
    final dateText = '${dataLanguage == 'en' ? 'Generated on' : 'Genere le'} ${cfg.stamp()}';

    final blocks = <DocxBlock>[...look.banners(headerName: name, title: title, dateText: dateText)];
    for (final table in tables) {
      blocks.add(look.title(table.name, cfg.style.tableTitle, size: 12, before: cfg.style.table.spaceBeforeTable, after: cfg.style.table.spaceAfterTitle));
      final texts = [for (final r in table.rows) r.map(cellText).toList()];
      final pageW = (a3 ? 1190.55 : (landscape ? 841.89 : 595.28)) - 2 * 24 * cfg.marginScale;
      final capacity = pageW / (0.6 * fontSize);
      blocks.add(
        look.table(
          headers: table.headers,
          weights: docxColumnWeights(table.headers, texts, capacityChars: capacity),
          fontSize: fontSize,
          rows: [
            for (var r = 0; r < table.rows.length; r++)
              [
                for (var c = 0; c < table.rows[r].length; c++)
                  DocxCell.text(
                    texts[r][c],
                    align: table.rows[r][c] is num || table.rows[r][c] is AlertCell && (table.rows[r][c] as AlertCell).value is num
                        ? DocxAlign.right
                        : docxAlign(cfg.style.cell.align),
                    fill: table.rows[r][c] is AlertCell ? 'FFC7C7' : null,
                  ),
              ],
          ],
        ),
      );
    }
    if (extraBlocks != null) blocks.addAll(extraBlocks(cfg));
    final doc = look.document(
      blocks: blocks,
      title: title,
      headerName: name,
      landscape: landscape,
      a3: a3,
      operatorName: operatorName,
      logo: currentAppLogo,
    );
    return doc.encode();
  }

  static String cellText(Object? value) {
    if (value is AlertCell) return cellText(value.value);
    if (value == null) return '';
    if (value is DateOnly) return _dateFormat.format(value.date);
    if (value is DateTime) return _dateTimeFormat.format(value);
    if (value is int) return value.toString();
    if (value is double) {
      if (value.isNaN || value.isInfinite) return '';
      if (value == value.roundToDouble() && value.abs() < 1e15) return value.toInt().toString();
      // 4 décimales au plus (comme le PDF) ; l'Excel garde toute la précision.
      return double.parse(value.toStringAsFixed(4)).toString();
    }
    return value.toString();
  }
}
