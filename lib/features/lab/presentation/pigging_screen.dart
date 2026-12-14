import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/auth/auth_providers.dart';
import '../../../core/export/export_format_sheet.dart';
import '../../../core/export/export_service.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/lab/pigging_repository.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/responsive.dart';
import '../../admin/presentation/widgets/admin_widgets.dart';
import '../../plant/presentation/plant_schema_screens.dart' show pickSchemaImage;
import '../pigging_report.dart';

/// Flowline sélectionnée (null = toutes).
final piggingFlowlineFilterProvider = StateProvider<String?>((ref) => null);

String _dateText(PiggingRun r) => DateFormat('dd-MMM-yyyy', 'en').format(r.day);

/// Opérations de pigging des flowlines : un run par ligne (type de pig, date,
/// sel / fer / sable en %, boue collectée en kg). Reprises en fin de rapport
/// Usine (CPF) et de rapport Relevé puits pour le jour du run.
class PiggingScreen extends ConsumerWidget {
  const PiggingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    String s(String key) => tr(locale, key);
    final all = ref.watch(piggingControllerProvider);
    final filter = ref.watch(piggingFlowlineFilterProvider);
    final flowlines = ref.read(piggingControllerProvider.notifier).flowlines;
    final runs = (filter == null ? all : all.where((r) => r.flowline == filter).toList())
      ..sort((a, b) {
        final byLine = a.flowline.toLowerCase().compareTo(b.flowline.toLowerCase());
        if (byLine != 0) return byLine;
        final byDate = a.date.compareTo(b.date);
        return byDate != 0 ? byDate : a.sortOrder.compareTo(b.sortOrder);
      });

    Future<void> export() async {
      // Mois présents dans les runs affichés (le plus récent d'abord).
      final months = (runs.map((r) => DateTime(r.day.year, r.day.month)).toSet().toList()..sort((a, b) => b.compareTo(a)));
      DateTime? month;
      var picked = months.length <= 1;
      if (months.length == 1) month = months.first;
      if (!picked) {
        final res = await showDialog<Object>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: Text(s('piggingExportMonthTitle')),
            children: [
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'all'), child: Text(s('piggingExportAllMonths'))),
              for (final m in months)
                SimpleDialogOption(onPressed: () => Navigator.pop(ctx, m), child: Text(DateFormat('MMMM yyyy', 'en').format(m))),
            ],
          ),
        );
        if (res == null || !context.mounted) return;
        month = res is DateTime ? res : null;
        picked = true;
      }
      final exported = month == null
          ? runs
          : runs.where((r) => r.day.year == month!.year && r.day.month == month.month).toList();
      final monthLabel = month == null ? null : DateFormat('MMMM yyyy', 'en').format(month);
      final subtitle = [if (filter != null) filter, if (monthLabel != null) monthLabel].join(' · ');
      final choice = await chooseExport(context, locale);
      if (choice == null || !context.mounted) return;
      await exportWithChoice(
        context: context,
        locale: locale,
        choice: choice,
        baseName: month == null ? 'Pigging_Operation' : 'Pigging_Operation_${DateFormat('yyyy-MM').format(month)}',
        pdfHeaderName: 'Flowline Pigging Operation',
        pdfBuilder: () => buildPiggingPdf(runs: exported, subtitle: subtitle),
        docxBuilder: () => buildPiggingDocx(runs: exported, subtitle: subtitle),
        tables: [piggingExportTable(exported)],
      );
    }

    void edit([PiggingRun? run]) => showAdminSheet<void>(context, builder: (_) => _PiggingFormSheet(existing: run));

    return Scaffold(
      appBar: AppBar(
        title: Text(s('piggingTitle')),
        actions: [IconButton(tooltip: s('piggingExport'), onPressed: runs.isEmpty ? null : export, icon: const Icon(Icons.ios_share_outlined))],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: edit,
        icon: const Icon(Icons.add),
        label: Text(s('piggingAdd')),
      ),
      body: all.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.cleaning_services_outlined, size: 56, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    const SizedBox(height: 12),
                    Text(s('piggingEmpty'), textAlign: TextAlign.center),
                  ],
                ),
              ),
            )
          : ListView(
              padding: pagePadding(context, top: 12, bottom: 100),
              children: [
                Text(s('piggingHint'), style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12.5)),
                const SizedBox(height: 10),
                if (flowlines.length > 1)
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(s('piggingAllFlowlines')),
                        selected: filter == null,
                        onSelected: (_) => ref.read(piggingFlowlineFilterProvider.notifier).state = null,
                      ),
                      for (final f in flowlines)
                        ChoiceChip(
                          label: Text(f),
                          selected: filter == f,
                          onSelected: (_) => ref.read(piggingFlowlineFilterProvider.notifier).state = f,
                        ),
                    ],
                  ),
                const SizedBox(height: 14),
                AdminTable<PiggingRun>(
                  items: runs,
                  onTap: edit,
                  columns: [
                    AdminColumn(s('piggingColFlowline'), (r) => Text(r.flowline, style: const TextStyle(fontWeight: FontWeight.w700))),
                    AdminColumn(s('piggingColRun'), (r) => Text(r.runLabel)),
                    AdminColumn(s('piggingColPigType'), (r) => Text(r.pigType.isEmpty ? '—' : r.pigType)),
                    AdminColumn(s('piggingColDate'), (r) => Text(_dateText(r))),
                    AdminColumn('Salt (W%)', (r) => Text(piggingNumber(r.salt).ifEmpty('—')), numeric: true),
                    AdminColumn('Iron (W%)', (r) => Text(piggingNumber(r.iron).ifEmpty('—')), numeric: true),
                    AdminColumn('Sand (W%)', (r) => Text(piggingNumber(r.sand).ifEmpty('—')), numeric: true),
                    AdminColumn('Sludge (kg)', (r) => Text(piggingNumber(r.sludgeKg).ifEmpty('—')), numeric: true),
                    AdminColumn('Condensate (m³)', (r) => Text(piggingNumber(r.condensateM3).ifEmpty('—')), numeric: true),
                    AdminColumn('Water (m³)', (r) => Text(piggingNumber(r.waterM3).ifEmpty('—')), numeric: true),
                  ],
                  card: (context, r) => AdminCard(
                    leading: const IconBadge(Icons.cleaning_services_outlined, color: accentColor),
                    title: '${r.flowline} · ${r.runLabel}${r.photo == null ? '' : ' 📷'}',
                    subtitle: '${r.pigType.isEmpty ? '—' : r.pigType} · ${_dateText(r)}\n'
                        'Salt ${piggingNumber(r.salt).ifEmpty('—')} · Iron ${piggingNumber(r.iron).ifEmpty('—')} · '
                        'Sand ${piggingNumber(r.sand).ifEmpty('—')} · Sludge ${piggingNumber(r.sludgeKg).ifEmpty('—')} kg\n'
                        'Condensate ${piggingNumber(r.condensateM3).ifEmpty('—')} m³ · Water ${piggingNumber(r.waterM3).ifEmpty('—')} m³',
                    onTap: () => edit(r),
                  ),
                ),
              ],
            ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

class _PiggingFormSheet extends ConsumerStatefulWidget {
  final PiggingRun? existing;
  const _PiggingFormSheet({this.existing});

  @override
  ConsumerState<_PiggingFormSheet> createState() => _PiggingFormSheetState();
}

class _PiggingFormSheetState extends ConsumerState<_PiggingFormSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _flowline;
  late final TextEditingController _run;
  late final TextEditingController _pig;
  late final TextEditingController _salt;
  late final TextEditingController _iron;
  late final TextEditingController _sand;
  late final TextEditingController _sludge;
  late final TextEditingController _condensate;
  late final TextEditingController _water;
  late final TextEditingController _comment;
  late DateTime _day;
  String? _photo;

  bool get _isNew => widget.existing == null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final filter = ref.read(piggingFlowlineFilterProvider);
    _flowline = TextEditingController(text: e?.flowline ?? filter ?? '');
    _run = TextEditingController(text: e?.runLabel ?? (filter == null ? '' : ref.read(piggingControllerProvider.notifier).nextRunLabel(filter)));
    _pig = TextEditingController(text: e?.pigType ?? '');
    _salt = TextEditingController(text: piggingNumber(e?.salt));
    _iron = TextEditingController(text: piggingNumber(e?.iron));
    _sand = TextEditingController(text: piggingNumber(e?.sand));
    _sludge = TextEditingController(text: piggingNumber(e?.sludgeKg));
    _condensate = TextEditingController(text: piggingNumber(e?.condensateM3));
    _water = TextEditingController(text: piggingNumber(e?.waterM3));
    _comment = TextEditingController(text: e?.comment ?? '');
    _photo = e?.photo;
    _day = e?.day ?? DateTime.now();
    _day = DateTime(_day.year, _day.month, _day.day);
  }

  @override
  void dispose() {
    for (final c in [_flowline, _run, _pig, _salt, _iron, _sand, _sludge, _condensate, _water, _comment]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _num(TextEditingController c) => double.tryParse(c.text.trim().replaceAll(',', '.'));

  String? _optionalNumber(String? v, String Function(String) s) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return null;
    return double.tryParse(t.replaceAll(',', '.')) == null ? s('piggingInvalidNumber') : null;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final locale = ref.read(localeProvider);
    final s = (String key) => tr(locale, key);
    await ref.read(piggingControllerProvider.notifier).save(
      id: widget.existing?.id,
      flowline: _flowline.text,
      runLabel: _run.text,
      pigType: _pig.text,
      day: _day,
      salt: _num(_salt),
      iron: _num(_iron),
      sand: _num(_sand),
      sludgeKg: _num(_sludge),
      condensateM3: _num(_condensate),
      waterM3: _num(_water),
      comment: _comment.text,
      photo: _photo,
      operatorName: widget.existing?.operatorName.isNotEmpty == true
          ? widget.existing!.operatorName
          : (ref.read(profileProvider)?.fullName ?? ''),
    );
    AppToast.show(s(_isNew ? 'piggingAdded' : 'piggingUpdated'), type: ToastType.success);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _pickPhoto() async {
    final locale = ref.read(localeProvider);
    final image = await pickSchemaImage(context, (key) => tr(locale, key));
    if (image != null && mounted) setState(() => _photo = image.base64);
  }

  Future<void> _delete() async {
    final locale = ref.read(localeProvider);
    String s(String key) => tr(locale, key);
    final confirmed = await confirmDanger(
      context,
      title: s('piggingDeleteConfirmTitle'),
      body: s('piggingDeleteConfirmBody'),
      confirm: s('piggingDelete'),
      cancel: s('cancel'),
    );
    if (!confirmed) return;
    await ref.read(piggingControllerProvider.notifier).delete(widget.existing!.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final locale = ref.watch(localeProvider);
    String s(String key) => tr(locale, key);
    final flowlines = ref.read(piggingControllerProvider.notifier).flowlineChoices;
    final today = DateTime.now();

    Widget numberField(TextEditingController c, String label) => TextFormField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label),
      validator: (v) => _optionalNumber(v, s),
    );

    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _isNew ? s('piggingNew') : s('piggingEdit'),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _flowline,
            decoration: InputDecoration(labelText: s('piggingColFlowline'), hintText: 'Ritma#1'),
            validator: (v) => (v ?? '').trim().isEmpty ? s('piggingInvalidFlowline') : null,
            onChanged: (v) {
              if (_isNew) setState(() => _run.text = ref.read(piggingControllerProvider.notifier).nextRunLabel(v));
            },
          ),
          if (flowlines.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final f in flowlines)
                  ActionChip(
                    label: Text(f),
                    onPressed: () => setState(() {
                      _flowline.text = f;
                      if (_isNew) _run.text = ref.read(piggingControllerProvider.notifier).nextRunLabel(f);
                    }),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          ResponsiveWrapGrid(
            minItemWidth: 200,
            spacing: 12,
            children: [
              TextFormField(
                controller: _run,
                decoration: InputDecoration(labelText: s('piggingColRun'), hintText: 'Run-1'),
                validator: (v) => (v ?? '').trim().isEmpty ? s('piggingInvalidRun') : null,
              ),
              TextFormField(controller: _pig, decoration: InputDecoration(labelText: s('piggingColPigType'))),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _day,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(today.year, today.month, today.day),
                  );
                  if (picked != null) setState(() => _day = DateTime(picked.year, picked.month, picked.day));
                },
                child: InputDecorator(
                  decoration: InputDecoration(labelText: s('piggingColDate'), prefixIcon: const Icon(Icons.event_outlined)),
                  child: Text(DateFormat('dd-MMM-yyyy', 'en').format(_day)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final t in piggingPigTypeSuggestions) ActionChip(label: Text(t), onPressed: () => setState(() => _pig.text = t)),
            ],
          ),
          const SizedBox(height: 16),
          Text(s('piggingAnalysisResult'), style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          ResponsiveWrapGrid(
            minItemWidth: 140,
            spacing: 12,
            children: [
              numberField(_salt, 'Salt (W%)'),
              numberField(_iron, 'Iron (W%)'),
              numberField(_sand, 'Sand (W%)'),
              numberField(_sludge, 'Sludge Collected (kg)'),
            ],
          ),
          const SizedBox(height: 12),
          ResponsiveWrapGrid(
            minItemWidth: 260,
            spacing: 12,
            children: [
              numberField(_condensate, 'Estimated Condensate collected in test separator during pigging operation (m³)'),
              numberField(_water, 'Estimated Water collected in test separator during pigging operation (m³)'),
            ],
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _comment,
            minLines: 1,
            maxLines: 4,
            decoration: InputDecoration(labelText: s('piggingComment')),
          ),
          const SizedBox(height: 16),
          Text(s('plantPhotoLabel'), style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          if (_photo == null)
            OutlinedButton.icon(
              onPressed: _pickPhoto,
              icon: const Icon(Icons.add_a_photo_outlined),
              label: Text(s('plantPhotoAdd')),
            )
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                children: [
                  Image.memory(base64Decode(_photo!), height: 180, width: double.infinity, fit: BoxFit.cover),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Row(
                      children: [
                        IconButton.filledTonal(tooltip: s('plantPhotoReplace'), icon: const Icon(Icons.sync), onPressed: _pickPhoto),
                        const SizedBox(width: 6),
                        IconButton.filledTonal(
                          tooltip: s('plantPhotoRemove'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() => _photo = null),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: FilledButton(
              onPressed: _submit,
              style: FilledButton.styleFrom(backgroundColor: accentColor, foregroundColor: Colors.white),
              child: Text(s('piggingSave'), style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ),
          if (!_isNew) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 46,
              child: OutlinedButton.icon(
                onPressed: _delete,
                icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
                label: Text(s('piggingDelete'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
