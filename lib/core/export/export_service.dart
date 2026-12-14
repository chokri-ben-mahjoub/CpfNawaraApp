import 'package:flutter/material.dart';
import '../widgets/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../l10n/app_strings.dart';
import '../platform/app_platform.dart';
import 'csv_exporter.dart';
import 'docx_table_exporter.dart';
import 'download_saver.dart';
import 'excel_exporter.dart';
import 'export_format_sheet.dart';
import 'export_table.dart';
import 'pdf_chart.dart';
import 'pdf_table_exporter.dart';
import 'share_files.dart';

const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const _csvMime = 'text/csv';
const _pdfMime = 'application/pdf';
const _docxMime = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

/// Mime du fichier Word (aussi utilisé par les rapports sur mesure).
const docxMime = _docxMime;

/// Nom lisible d'un export : dates AAAA-MM-JJ écrites 06-Oct-2026, première
/// lettre en majuscule.
String prettyExportName(String name) {
  var out = name.replaceAllMapped(RegExp(r'(\d{4})-(\d{2})-(\d{2})'), (m) {
    final d = DateTime.tryParse('${m[1]}-${m[2]}-${m[3]}');
    return d == null ? m[0]! : DateFormat('dd-MMM-yyyy', 'en').format(d);
  });
  if (out.isNotEmpty) out = out[0].toUpperCase() + out.substring(1);
  return out;
}

class _GeneratedFile {
  final String name;
  final String mime;
  final List<int> bytes;
  const _GeneratedFile(this.name, this.mime, this.bytes);
}

/// Point d'entrée unique de tous les exports de l'app : vérifie qu'il y a
/// quelque chose à exporter, demande le format (Excel/CSV) et l'action
/// (télécharger sur le téléphone ou partager), génère le(s) fichier(s) puis
/// informe l'utilisateur du résultat.
///
/// En Excel, chaque [ExportTable] devient une feuille du même classeur ; en
/// CSV (un seul tableau par fichier), un fichier est généré par tableau.
/// [charts] : courbes ajoutées en tête du PDF (ignorées en Excel/CSV, qui ne
/// peuvent pas en afficher).
Future<void> runExport({
  required BuildContext context,
  required Locale locale,
  required String baseName,
  required List<ExportTable> tables,
  List<PdfReportChart> charts = const [],
  String? shareSubject,
  String? pdfHeaderName,

  /// Word sur mesure à la place du tableau générique.
  Future<Uint8List> Function()? docxBuilder,
}) async {
  String s(String key) => tr(locale, key);
  final nonEmpty = tables.where((t) => !t.isEmpty).toList();

  if (nonEmpty.isEmpty) {
    AppToast.show(s('exportEmpty'), type: ToastType.warning);
    return;
  }

  final choice = await chooseExport(context, locale);
  if (choice == null || !context.mounted) return;
  await exportWithChoice(
    context: context,
    locale: locale,
    choice: choice,
    baseName: baseName,
    tables: nonEmpty,
    charts: charts,
    shareSubject: shareSubject,
    pdfHeaderName: pdfHeaderName,
    docxBuilder: docxBuilder,
  );
}

/// Génère et livre l'export (Excel, CSV ou PDF de tableaux) pour un [choice]
/// déjà fait — pour les écrans qui proposent le format eux-mêmes (ex: le
/// rapport usine, dont le PDF a sa propre mise en page).
Future<void> exportWithChoice({
  required BuildContext context,
  required Locale locale,
  required ExportChoice choice,
  required String baseName,
  required List<ExportTable> tables,
  List<PdfReportChart> charts = const [],
  String? shareSubject,
  String? pdfHeaderName,

  /// Ajoute l'heure d'export au nom du fichier (désactivé : nom stable).
  bool timestamp = true,

  /// PDF sur mesure à la place du tableau générique.
  Future<Uint8List> Function()? pdfBuilder,

  /// Word sur mesure (même mise en page que le PDF sur mesure) à la place du
  /// tableau générique.
  Future<Uint8List> Function()? docxBuilder,
}) async {
  String s(String key) => tr(locale, key);
  final messenger = ScaffoldMessenger.of(context);
  final nonEmpty = tables.where((t) => !t.isEmpty).toList();
  if (nonEmpty.isEmpty) {
    AppToast.show(s('exportEmpty'), type: ToastType.warning);
    return;
  }

  AppToast.show(s('exportStarted'), type: ToastType.success);
  final pretty = prettyExportName(baseName);
  final safeBase = _safeFileName(pretty);
  final suffix = timestamp ? '_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}' : '';

  try {
    final files = <_GeneratedFile>[];
    switch (choice.format) {
      case ExportFormat.excel:
        final bytes = ExcelExporter.encode(nonEmpty);
        if (bytes == null) throw StateError('excel encode failed');
        files.add(_GeneratedFile('${safeBase}$suffix.xlsx', _xlsxMime, bytes));
      case ExportFormat.csv:
        for (final table in nonEmpty) {
          final name = nonEmpty.length == 1
              ? '${safeBase}$suffix.csv'
              : '${safeBase}_${_safeFileName(table.name)}$suffix.csv';
          files.add(_GeneratedFile(name, _csvMime, CsvExporter.encode(table)));
        }
      case ExportFormat.pdf:
        final bytes = pdfBuilder != null
            ? await pdfBuilder()
            : await PdfTableExporter.encode(nonEmpty, title: pretty, charts: charts, headerName: pdfHeaderName);
        files.add(_GeneratedFile('${safeBase}$suffix.pdf', _pdfMime, bytes));
      case ExportFormat.word:
        final bytes = docxBuilder != null
            ? await docxBuilder()
            : await DocxTableExporter.encode(nonEmpty, title: pretty, headerName: pdfHeaderName);
        files.add(_GeneratedFile('${safeBase}$suffix.docx', _docxMime, bytes));
    }

    if (choice.action == ExportAction.download && DownloadSaver.isSupported) {
      final saved = <SavedDownload>[];
      for (final file in files) {
        saved.add(await DownloadSaver.save(fileName: file.name, mimeType: file.mime, bytes: file.bytes));
      }
      // Web : le navigateur a téléchargé le fichier lui-même (pas de dossier
      // PuitsTrack ni de bouton "Ouvrir").
      final one = isWeb ? 'exportDownloadedOne' : 'exportSavedOne';
      final many = isWeb ? 'exportDownloadedMany' : 'exportSavedMany';
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Text(saved.length == 1 ? '${s(one)}\n${saved.first.fileName}' : '${saved.length} ${s(many)}'),
          action: DownloadSaver.canOpen
              ? SnackBarAction(
                  label: s('exportOpen'),
                  onPressed: () async {
                    final opened = await DownloadSaver.open(saved.first);
                    if (!opened) {
                      AppToast.show(s('exportNoAppToOpen'), type: ToastType.error);
                    }
                  },
                )
              : null,
        ),
      );
      return;
    }

    messenger.hideCurrentSnackBar();
    await shareFiles([
      for (final file in files) ShareableFile(file.name, file.mime, file.bytes),
    ], subject: shareSubject ?? baseName);
  } on PlatformException catch (e) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(e.code == 'permission_denied' ? s('exportPermissionDenied') : s('exportError'))),
    );
  } catch (_) {
    messenger.hideCurrentSnackBar();
    AppToast.show(s('exportError'), type: ToastType.error);
  }
}

/// Fichier déjà généré (ex: rapport PDF) : propose "Télécharger" ou
/// "Partager", puis informe l'utilisateur du résultat.
Future<void> saveOrShareFile({
  required BuildContext context,
  required Locale locale,
  required String baseName,
  required String extension,
  required String mimeType,
  required List<int> bytes,
  String? shareSubject,
}) async {
  String s(String key) => tr(locale, key);
  final messenger = ScaffoldMessenger.of(context);
  final download = await showModalBottomSheet<bool>(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s('exportSheetTitle'),
              style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            if (DownloadSaver.isSupported) ...[
              SizedBox(
                height: 52,
                child: FilledButton.icon(
                  onPressed: () => Navigator.of(sheetContext).pop(true),
                  icon: const Icon(Icons.download_rounded),
                  label: Text(s('exportActionDownload'), style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(height: 10),
            ],
            SizedBox(
              height: 52,
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(sheetContext).pop(false),
                icon: const Icon(Icons.ios_share_outlined),
                label: Text(s('exportActionShare'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (download == null) return;
  final suffix = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
  final name = '${_safeFileName(baseName)}_$suffix.$extension';
  try {
    if (download && DownloadSaver.isSupported) {
      final saved = await DownloadSaver.save(fileName: name, mimeType: mimeType, bytes: bytes);
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('${s(isWeb ? 'exportDownloadedOne' : 'exportSavedOne')}\n${saved.fileName}'),
          action: DownloadSaver.canOpen
              ? SnackBarAction(
                  label: s('exportOpen'),
                  onPressed: () async {
                    if (!await DownloadSaver.open(saved)) {
                      AppToast.show(s('exportNoAppToOpen'), type: ToastType.error);
                    }
                  },
                )
              : null,
        ),
      );
    } else {
      await shareFiles([ShareableFile(name, mimeType, bytes)], subject: shareSubject ?? baseName);
    }
  } on PlatformException catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(e.code == 'permission_denied' ? s('exportPermissionDenied') : s('exportError'))),
    );
  } catch (_) {
    AppToast.show(s('exportError'), type: ToastType.error);
  }
}

String _safeFileName(String raw) {
  final cleaned = raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_').replaceAll(RegExp(r'_+'), '_');
  final trimmed = cleaned.replaceAll(RegExp(r'^_|_$'), '');
  return trimmed.isEmpty ? 'export' : trimmed;
}
