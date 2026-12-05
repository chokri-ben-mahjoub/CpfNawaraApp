import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:puitstrack/core/export/docx_writer.dart';

void main() {
  test('docx : zip valide, XML bien formé, cellules fusionnées', () {
    final doc = DocxDocument(
      title: 'Test & <titre>',
      headerLeft: 'CPF',
      footerText: 'pied',
      blocks: [
        DocxPara.text('Titre é à "q"', bold: true, fill: 'FFFF00', align: DocxAlign.center),
        DocxTable(
          header: [DocxCell.text('A'), DocxCell.text('B')],
          weights: const [1, 2],
          groupStarts: const [0],
          rows: [
            [const DocxCell([DocxRun('07:30', bold: true)], merge: DocxMerge.start), DocxCell.text('x\ny', fill: 'FFC7C7')],
            [DocxCell.continued, DocxCell.text('1 < 2 & 3')],
          ],
        ),
      ],
    );
    final bytes = doc.encode();
    final zip = ZipDecoder().decodeBytes(bytes);
    final names = zip.files.map((f) => f.name).toSet();
    for (final n in ['[Content_Types].xml', 'word/document.xml', 'word/header1.xml', 'word/footer1.xml', 'word/styles.xml']) {
      expect(names, contains(n));
    }
    final xml = utf8.decode(zip.findFile('word/document.xml')!.content as List<int>);
    expect(xml, contains('w:vMerge w:val="restart"'));
    expect(xml, contains('<w:vMerge/>'));
    expect(xml, contains('1 &lt; 2 &amp; 3'));
    expect(xml, contains('<w:tblHeader/>'));
  });
}
