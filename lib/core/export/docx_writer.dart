import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Générateur Word (.docx) minimal, sans dépendance externe : paragraphes,
/// tableaux (cellules fusionnées verticalement, fonds, bordures), images,
/// en-tête / pied de page avec numéro de page. Les unités publiques sont les
/// points (pt) ; le XML OOXML utilise des twips (1 pt = 20) et des demi-points
/// pour les polices.

/// Morceau de texte au style homogène.
class DocxRun {
  final String text;
  final bool bold;
  final bool italic;
  final bool underline;

  /// Couleur RRGGBB (sans #) ou null (couleur par défaut du texte).
  final String? color;

  /// Taille en points ou null (taille du bloc).
  final double? size;

  const DocxRun(this.text, {this.bold = false, this.italic = false, this.underline = false, this.color, this.size});
}

enum DocxAlign { left, center, right }

abstract class DocxBlock {
  const DocxBlock();
}

/// Paragraphe : texte, alignement, fond (bandeau), espacement.
class DocxPara extends DocxBlock {
  final List<DocxRun> runs;
  final DocxAlign align;

  /// Fond du paragraphe RRGGBB (bandeau coloré).
  final String? fill;
  final double spaceBefore;
  final double spaceAfter;
  final bool keepNext;
  final bool pageBreakBefore;

  /// Filet sous le paragraphe (RRGGBB).
  final String? borderBottom;

  const DocxPara(
    this.runs, {
    this.align = DocxAlign.left,
    this.fill,
    this.spaceBefore = 0,
    this.spaceAfter = 0,
    this.keepNext = false,
    this.pageBreakBefore = false,
    this.borderBottom,
  });

  DocxPara.text(
    String text, {
    DocxAlign align = DocxAlign.left,
    bool bold = false,
    bool italic = false,
    bool underline = false,
    String? color,
    double? size,
    String? fill,
    double spaceBefore = 0,
    double spaceAfter = 0,
    bool keepNext = false,
    bool pageBreakBefore = false,
  }) : this(
         [DocxRun(text, bold: bold, italic: italic, underline: underline, color: color, size: size)],
         align: align,
         fill: fill,
         spaceBefore: spaceBefore,
         spaceAfter: spaceAfter,
         keepNext: keepNext,
         pageBreakBefore: pageBreakBefore,
       );
}

/// Saut de page.
class DocxPageBreak extends DocxBlock {
  const DocxPageBreak();
}

/// Image centrée (PNG ou JPEG), taille en points.
class DocxImage extends DocxBlock {
  final Uint8List bytes;
  final double width;
  final double height;
  final DocxAlign align;
  const DocxImage(this.bytes, {required this.width, required this.height, this.align = DocxAlign.center});
}

enum DocxMerge { none, start, cont }

/// Cellule de tableau.
class DocxCell {
  final List<DocxRun> runs;
  final DocxAlign align;
  final String? fill;
  final DocxMerge merge;

  const DocxCell(this.runs, {this.align = DocxAlign.left, this.fill, this.merge = DocxMerge.none});

  DocxCell.text(
    String text, {
    DocxAlign align = DocxAlign.left,
    bool bold = false,
    String? color,
    String? fill,
    DocxMerge merge = DocxMerge.none,
  }) : this([DocxRun(text, bold: bold, color: color)], align: align, fill: fill, merge: merge);

  static const empty = DocxCell([]);
  static const continued = DocxCell([], merge: DocxMerge.cont);
}

/// Tableau : une ligne d'en-tête (répétée à chaque page) puis les lignes.
class DocxTable extends DocxBlock {
  final List<DocxCell> header;
  final List<List<DocxCell>> rows;

  /// Largeurs relatives des colonnes (ramenées à la largeur utile de la page).
  final List<double> weights;
  final double fontSize;

  /// Bordures : quadrillage complet ou seulement des filets horizontaux.
  final bool fullGrid;
  final String borderColor;
  final double borderWidth;

  /// Marges intérieures des cellules (pt).
  final double padH;
  final double padV;

  /// Fond de l'en-tête (null : sans fond) et couleur de son texte.
  final String? headerFill;
  final String headerColor;

  /// Lignes (indices dans [rows]) à teinter (lignes alternées).
  final String? stripeFill;

  /// Découpe des lignes en groupes insécables (indices de début de groupe) :
  /// un groupe n'est pas coupé entre deux pages.
  final List<int> groupStarts;

  const DocxTable({
    required this.header,
    required this.rows,
    required this.weights,
    this.fontSize = 9,
    this.fullGrid = true,
    this.borderColor = '999999',
    this.borderWidth = 0.5,
    this.padH = 4,
    this.padV = 3,
    this.headerFill,
    this.headerColor = '000000',
    this.stripeFill,
    this.groupStarts = const [],
  });
}

/// Document complet.
class DocxDocument {
  final String title;
  final String author;
  final bool landscape;

  /// Page A3 au lieu d'A4 (tableaux très larges).
  final bool a3;

  /// Marges de la page (pt).
  final double marginH;
  final double marginV;

  /// Police (Arial, Times New Roman, Courier New...).
  final String font;
  final double baseSize;

  /// En-tête : logo à gauche, texte gauche, texte droit, filet de couleur.
  final Uint8List? headerLogo;
  final String headerLeft;
  final String headerRight;
  final String headerNote;
  final String accent;

  /// Pied de page : texte et numéros « page / total ».
  final String footerText;
  final bool pageNumbers;

  final List<DocxBlock> blocks;

  const DocxDocument({
    required this.blocks,
    this.title = '',
    this.author = '',
    this.landscape = false,
    this.a3 = false,
    this.marginH = 28,
    this.marginV = 28,
    this.font = 'Arial',
    this.baseSize = 10,
    this.headerLogo,
    this.headerLeft = '',
    this.headerRight = '',
    this.headerNote = '',
    this.accent = '1F6FEB',
    this.footerText = '',
    this.pageNumbers = true,
  });

  static const _a4W = 595.28, _a4H = 841.89;

  double get _s => a3 ? 1.41421356 : 1.0;
  double get pageWidth => (landscape ? _a4H : _a4W) * _s;
  double get pageHeight => (landscape ? _a4W : _a4H) * _s;
  double get contentWidth => pageWidth - 2 * marginH;

  Uint8List encode() => _DocxEncoder(this).build();
}

/// Retire les caractères interdits en XML 1.0 et échappe le texte.
String _esc(String s) {
  final b = StringBuffer();
  for (final r in s.runes) {
    if (r == 0x9 || r == 0xA || r == 0xD || (r >= 0x20 && r <= 0xD7FF) || (r >= 0xE000 && r <= 0xFFFD) || r >= 0x10000) {
      switch (r) {
        case 0x26:
          b.write('&amp;');
        case 0x3C:
          b.write('&lt;');
        case 0x3E:
          b.write('&gt;');
        case 0x22:
          b.write('&quot;');
        default:
          b.writeCharCode(r);
      }
    }
  }
  return b.toString();
}

int _tw(double pt) => (pt * 20).round();
int _emu(double pt) => (pt * 12700).round();

class _DocxEncoder {
  final DocxDocument d;
  final _media = <String, Uint8List>{};
  final _rels = StringBuffer();
  final _hdrRels = StringBuffer();
  int _relId = 10;
  int _drawingId = 1;

  _DocxEncoder(this.d);

  String _addMedia(Uint8List bytes, {bool header = false}) {
    final isPng = bytes.length > 4 && bytes[0] == 0x89 && bytes[1] == 0x50;
    final name = 'image${_media.length + 1}.${isPng ? 'png' : 'jpeg'}';
    _media[name] = bytes;
    final id = 'rId${_relId++}';
    (header ? _hdrRels : _rels).write('<Relationship Id="$id" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/$name"/>');
    return id;
  }

  String _jc(DocxAlign a) => switch (a) {
    DocxAlign.left => 'left',
    DocxAlign.center => 'center',
    DocxAlign.right => 'right',
  };

  String _run(DocxRun r, double size) {
    final props = StringBuffer()
      ..write('<w:rFonts w:ascii="${_esc(d.font)}" w:hAnsi="${_esc(d.font)}" w:cs="${_esc(d.font)}"/>');
    if (r.bold) props.write('<w:b/>');
    if (r.italic) props.write('<w:i/>');
    if (r.underline) props.write('<w:u w:val="single"/>');
    if (r.color != null) props.write('<w:color w:val="${r.color}"/>');
    final hs = ((r.size ?? size) * 2).round();
    props.write('<w:sz w:val="$hs"/><w:szCs w:val="$hs"/>');
    final lines = r.text.split('\n');
    final body = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) body.write('<w:br/>');
      body.write('<w:t xml:space="preserve">${_esc(lines[i])}</w:t>');
    }
    return '<w:r><w:rPr>$props</w:rPr>$body</w:r>';
  }

  String _para(
    List<DocxRun> runs, {
    required double size,
    DocxAlign align = DocxAlign.left,
    String? fill,
    double before = 0,
    double after = 0,
    bool keepNext = false,
    bool pageBreakBefore = false,
    String? borderBottom,
    String? extraRuns,
  }) {
    final p = StringBuffer('<w:p><w:pPr>');
    if (keepNext) p.write('<w:keepNext/>');
    if (pageBreakBefore) p.write('<w:pageBreakBefore/>');
    if (borderBottom != null) {
      p.write('<w:pBdr><w:bottom w:val="single" w:sz="12" w:space="2" w:color="$borderBottom"/></w:pBdr>');
    }
    if (fill != null) p.write('<w:shd w:val="clear" w:color="auto" w:fill="$fill"/>');
    p.write('<w:spacing w:before="${_tw(before)}" w:after="${_tw(after)}" w:line="240" w:lineRule="auto"/>');
    p.write('<w:jc w:val="${_jc(align)}"/></w:pPr>');
    for (final r in runs) {
      p.write(_run(r, size));
    }
    if (extraRuns != null) p.write(extraRuns);
    p.write('</w:p>');
    return p.toString();
  }

  String _image(DocxImage img) {
    final rid = _addMedia(img.bytes);
    final id = _drawingId++;
    final cx = _emu(img.width), cy = _emu(img.height);
    return '<w:p><w:pPr><w:spacing w:before="${_tw(4)}" w:after="${_tw(4)}"/><w:jc w:val="${_jc(img.align)}"/></w:pPr><w:r><w:drawing>'
        '<wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="$cx" cy="$cy"/>'
        '<wp:docPr id="$id" name="Image $id"/>'
        '<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
        '<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:nvPicPr><pic:cNvPr id="$id" name="Image $id"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="$rid"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
        '</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>';
  }

  String _table(DocxTable t) {
    final total = t.weights.fold<double>(0, (a, b) => a + b);
    final widths = [for (final w in t.weights) _tw(d.contentWidth * w / total)];
    final sum = widths.fold<int>(0, (a, b) => a + b);
    final bw = (t.borderWidth * 8).round().clamp(2, 96);
    String bdr(String side, bool on) => on
        ? '<w:$side w:val="single" w:sz="$bw" w:space="0" w:color="${t.borderColor}"/>'
        : '<w:$side w:val="nil"/>';

    final x = StringBuffer('<w:tbl><w:tblPr><w:tblW w:w="$sum" w:type="dxa"/><w:jc w:val="center"/><w:tblLayout w:type="fixed"/>');
    x.write('<w:tblBorders>');
    x.write(bdr('top', t.fullGrid));
    x.write(bdr('left', t.fullGrid));
    x.write(bdr('bottom', true));
    x.write(bdr('right', t.fullGrid));
    x.write(bdr('insideH', true));
    x.write(bdr('insideV', t.fullGrid));
    x.write('</w:tblBorders>');
    x.write('<w:tblCellMar><w:top w:w="${_tw(t.padV)}" w:type="dxa"/><w:left w:w="${_tw(t.padH)}" w:type="dxa"/>'
        '<w:bottom w:w="${_tw(t.padV)}" w:type="dxa"/><w:right w:w="${_tw(t.padH)}" w:type="dxa"/></w:tblCellMar>');
    x.write('</w:tblPr><w:tblGrid>');
    for (final w in widths) {
      x.write('<w:gridCol w:w="$w"/>');
    }
    x.write('</w:tblGrid>');

    String cell(DocxCell c, int i, {required bool head, String? stripe, bool keepNext = false}) {
      final fill = head ? (c.fill ?? t.headerFill) : (c.fill ?? stripe);
      final tc = StringBuffer('<w:tc><w:tcPr><w:tcW w:w="${widths[i]}" w:type="dxa"/>');
      if (c.merge == DocxMerge.start) tc.write('<w:vMerge w:val="restart"/>');
      if (c.merge == DocxMerge.cont) tc.write('<w:vMerge/>');
      if (fill != null) tc.write('<w:shd w:val="clear" w:color="auto" w:fill="$fill"/>');
      tc.write('<w:vAlign w:val="center"/></w:tcPr>');
      final runs = head
          ? [
              for (final r in c.runs)
                DocxRun(r.text, bold: true, italic: r.italic, color: r.color ?? t.headerColor, size: r.size),
            ]
          : c.runs;
      tc.write(_para(runs, size: t.fontSize, align: head ? DocxAlign.center : c.align, keepNext: keepNext));
      tc.write('</w:tc>');
      return tc.toString();
    }

    String row(List<DocxCell> cells, {bool head = false, String? stripe, bool keepNext = false}) {
      final r = StringBuffer('<w:tr><w:trPr><w:cantSplit/>');
      if (head) r.write('<w:tblHeader/>');
      r.write('</w:trPr>');
      for (var i = 0; i < t.weights.length; i++) {
        final c = i < cells.length ? cells[i] : DocxCell.empty;
        r.write(cell(c, i, head: head, stripe: stripe, keepNext: keepNext));
      }
      r.write('</w:tr>');
      return r.toString();
    }

    x.write(row(t.header, head: true, keepNext: true));
    // Lignes d'un même groupe : « garder avec la suivante » sauf la dernière,
    // pour qu'un groupe tienne sur une seule page quand c'est possible.
    final starts = t.groupStarts.toSet();
    for (var r = 0; r < t.rows.length; r++) {
      final nextStartsGroup = r + 1 >= t.rows.length || starts.contains(r + 1);
      final keep = starts.isNotEmpty && !nextStartsGroup;
      final stripe = t.stripeFill != null && r.isOdd ? t.stripeFill : null;
      x.write(row(t.rows[r], stripe: stripe, keepNext: keep));
    }
    x.write('</w:tbl>');
    // Paragraphe vide obligatoire après un tableau (et espace de respiration).
    x.write('<w:p><w:pPr><w:spacing w:before="0" w:after="${_tw(2)}"/></w:pPr></w:p>');
    return x.toString();
  }

  String _body() {
    final b = StringBuffer();
    for (final block in d.blocks) {
      switch (block) {
        case DocxPara p:
          b.write(_para(
            p.runs,
            size: d.baseSize,
            align: p.align,
            fill: p.fill,
            before: p.spaceBefore,
            after: p.spaceAfter,
            keepNext: p.keepNext,
            pageBreakBefore: p.pageBreakBefore,
            borderBottom: p.borderBottom,
          ));
        case DocxPageBreak():
          b.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
        case DocxImage i:
          b.write(_image(i));
        case DocxTable t:
          b.write(_table(t));
      }
    }
    final pw = _tw(d.pageWidth), ph = _tw(d.pageHeight);
    final mh = _tw(d.marginH), mv = _tw(d.marginV);
    b.write('<w:sectPr><w:headerReference w:type="default" r:id="rIdHdr"/><w:footerReference w:type="default" r:id="rIdFtr"/>'
        '<w:pgSz w:w="$pw" w:h="$ph"${d.landscape ? ' w:orient="landscape"' : ''}/>'
        '<w:pgMar w:top="${mv + _tw(26)}" w:right="$mh" w:bottom="${mv + _tw(10)}" w:left="$mh" w:header="${_tw(14)}" w:footer="${_tw(14)}" w:gutter="0"/></w:sectPr>');
    return b.toString();
  }

  static const _nsMain =
      'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"';

  String _header() {
    final contentTw = _tw(d.contentWidth);
    final logoRid = d.headerLogo == null ? null : _addMedia(d.headerLogo!, header: true);
    String logoRun = '';
    if (logoRid != null) {
      final id = _drawingId++;
      const h = 22.0;
      // Ratio inconnu ici : le logo garde une hauteur fixe, largeur = hauteur
      // × ratio lu dans l'image (PNG/JPEG) ; à défaut, carré.
      final ratio = _imageRatio(d.headerLogo!);
      final cx = _emu(h * ratio), cy = _emu(h);
      logoRun = '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="$cx" cy="$cy"/>'
          '<wp:docPr id="$id" name="Logo"/><a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
          '<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
          '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
          '<pic:nvPicPr><pic:cNvPr id="$id" name="Logo"/><pic:cNvPicPr/></pic:nvPicPr>'
          '<pic:blipFill><a:blip r:embed="$logoRid"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
          '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
          '</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>'
          '<w:r><w:t xml:space="preserve">  </w:t></w:r>';
    }
    final left = d.headerLeft.isEmpty ? '' : _run(DocxRun(d.headerLeft, bold: true, color: d.accent, size: 12), 12);
    final right = d.headerRight.isEmpty ? '' : _run(DocxRun(d.headerRight, color: '757575', size: 9), 9);
    final x = StringBuffer('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:hdr $_nsMain>');
    x.write('<w:p><w:pPr><w:tabs><w:tab w:val="right" w:pos="$contentTw"/></w:tabs>'
        '<w:spacing w:before="0" w:after="0"/></w:pPr>$logoRun$left'
        '${right.isEmpty ? '' : '<w:r><w:tab/></w:r>$right'}</w:p>');
    if (d.headerNote.isNotEmpty) {
      x.write(_para([DocxRun(d.headerNote, color: '757575', size: 8.5)], size: 8.5, before: 2));
    }
    x.write('<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="12" w:space="1" w:color="${d.accent}"/></w:pBdr>'
        '<w:spacing w:before="0" w:after="0" w:line="120" w:lineRule="exact"/></w:pPr></w:p>');
    x.write('</w:hdr>');
    return x.toString();
  }

  String _field(String instr) =>
      '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:fldChar w:fldCharType="begin"/></w:r>'
      '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:instrText xml:space="preserve"> $instr </w:instrText></w:r>'
      '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:fldChar w:fldCharType="separate"/></w:r>'
      '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:t>1</w:t></w:r>'
      '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:fldChar w:fldCharType="end"/></w:r>';

  String _footer() {
    final contentTw = _tw(d.contentWidth);
    final text = d.footerText.isEmpty ? '' : _run(DocxRun(d.footerText, color: '757575', size: 8), 8);
    final pages = !d.pageNumbers
        ? ''
        : '<w:r><w:tab/></w:r>${_field('PAGE')}'
              '<w:r><w:rPr><w:sz w:val="16"/><w:color w:val="757575"/></w:rPr><w:t xml:space="preserve"> / </w:t></w:r>'
              '${_field('NUMPAGES')}';
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:ftr $_nsMain>'
        '<w:p><w:pPr><w:tabs><w:tab w:val="right" w:pos="$contentTw"/></w:tabs><w:spacing w:before="0" w:after="0"/></w:pPr>'
        '$text$pages</w:p></w:ftr>';
  }

  /// Largeur / hauteur d'une image PNG ou JPEG (1 si illisible).
  static double _imageRatio(Uint8List b) {
    try {
      if (b.length > 24 && b[0] == 0x89 && b[1] == 0x50) {
        final w = (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19];
        final h = (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23];
        if (w > 0 && h > 0) return w / h;
      } else if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
        var i = 2;
        while (i + 9 < b.length) {
          if (b[i] != 0xFF) {
            i++;
            continue;
          }
          final m = b[i + 1];
          if (m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) {
            final h = (b[i + 5] << 8) | b[i + 6];
            final w = (b[i + 7] << 8) | b[i + 8];
            if (w > 0 && h > 0) return w / h;
            break;
          }
          i += 2 + ((b[i + 2] << 8) | b[i + 3]);
        }
      }
    } catch (_) {}
    return 1;
  }

  Uint8List build() {
    // Corps d'abord (il enregistre les images et leurs relations).
    final body = _body();
    final header = _header();
    final footer = _footer();

    final doc = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document $_nsMain><w:body>$body</w:body></w:document>';

    final styles = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="${_esc(d.font)}" w:hAnsi="${_esc(d.font)}" w:cs="${_esc(d.font)}"/>'
        '<w:sz w:val="${(d.baseSize * 2).round()}"/><w:szCs w:val="${(d.baseSize * 2).round()}"/><w:lang w:val="fr-FR"/></w:rPr></w:rPrDefault>'
        '<w:pPrDefault><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
        '</w:styles>';

    final docRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rIdSt" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '<Relationship Id="rIdHdr" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>'
        '<Relationship Id="rIdFtr" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>'
        '$_rels</Relationships>';

    final types = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="png" ContentType="image/png"/>'
        '<Default Extension="jpeg" ContentType="image/jpeg"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>'
        '<Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '</Types>';

    final rootRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '</Relationships>';

    final core = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>${_esc(d.title)}</dc:title><dc:creator>${_esc(d.author)}</dc:creator>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">${DateTime.now().toUtc().toIso8601String().split('.').first}Z</dcterms:created>'
        '</cp:coreProperties>';

    final archive = Archive();
    void add(String name, String content) {
      final data = utf8.encode(content);
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    add('[Content_Types].xml', types);
    add('_rels/.rels', rootRels);
    add('docProps/core.xml', core);
    add('word/document.xml', doc);
    add('word/styles.xml', styles);
    add('word/header1.xml', header);
    add('word/footer1.xml', footer);
    add('word/_rels/document.xml.rels', docRels);
    if (_hdrRels.isNotEmpty) {
      add(
        'word/_rels/header1.xml.rels',
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$_hdrRels</Relationships>',
      );
    }
    _media.forEach((name, bytes) => archive.addFile(ArchiveFile('word/media/$name', bytes.length, bytes)));
    return Uint8List.fromList(ZipEncoder().encode(archive)!);
  }
}

/// Rapport largeur / hauteur d'une image PNG ou JPEG (1 si illisible).
double docxImageRatio(Uint8List bytes) => _DocxEncoder._imageRatio(bytes);
