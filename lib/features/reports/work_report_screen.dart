import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../app/theme.dart';
import '../../core/api/api_client.dart';
import '../../core/auth/session.dart';
import '../../shared/models/team.dart';

String _siteTime(WorkSite s) {
  if (s.from == null && s.to == null) return '';
  return [s.from ?? '', s.to ?? ''].join(' - ');
}

/// The written daily report on the report screen: status, work done, and each site's work.
class WorkReportCard extends StatelessWidget {
  const WorkReportCard({super.key, required this.report, this.onEdit, this.own = true});
  final WorkReport? report;
  final VoidCallback? onEdit; // null = can't edit (someone else's report)
  final bool own;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final submitted = r?.submitted ?? false;
    final (String label, Color color) = r == null
        ? (own ? 'Not written yet' : 'No report written', HsColors.danger)
        : submitted
            ? ('Submitted${r.submittedOn != null ? ' at ${DateFormat('h:mm a').format(r.submittedOn!)}' : ''}', const Color(0xFF2E7D32))
            : ('Draft - not submitted', const Color(0xFFB26A00));
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(color: HsColors.card, borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.edit_note, color: HsColors.navy),
          const SizedBox(width: 8),
          Expanded(child: Text(own ? 'My work report' : 'Work report', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
            child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
          ),
        ]),
        if (r != null && r.workDone.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text('Work done', style: TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
          const SizedBox(height: 2),
          Text(r.workDone),
        ],
        if (r != null && r.sites.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('Sites (${r.sites.length})', style: const TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
          for (final s in r.sites)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.location_on_outlined, size: 18, color: HsColors.accent),
                  const SizedBox(width: 4),
                  Expanded(child: Text(s.site, style: const TextStyle(fontWeight: FontWeight.w700))),
                  if (_siteTime(s).isNotEmpty) Text(_siteTime(s), style: const TextStyle(fontSize: 12, color: HsColors.textSecondary)),
                ]),
                const SizedBox(height: 4),
                Text(s.workDone),
              ]),
            ),
        ],
        if (r == null && own)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Write what you did today. Worked at sites? Add each site with the work done there.',
                style: TextStyle(color: HsColors.textSecondary)),
          ),
        if (onEdit != null) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: r == null
                ? FilledButton.icon(onPressed: onEdit, icon: const Icon(Icons.edit), label: const Text('Write report'))
                : OutlinedButton.icon(
                    onPressed: onEdit, icon: const Icon(Icons.edit), label: Text(submitted ? 'Edit report' : 'Continue / submit report')),
          ),
        ],
      ]),
    );
  }
}

/// Write / edit my report for a day: work done + any number of sites, each with its own work.
class WorkReportEditor extends StatefulWidget {
  const WorkReportEditor({super.key, required this.day, this.existing});
  final DateTime day;
  final WorkReport? existing;

  @override
  State<WorkReportEditor> createState() => _WorkReportEditorState();
}

class _SiteForm {
  _SiteForm(WorkSite s)
      : site = TextEditingController(text: s.site),
        work = TextEditingController(text: s.workDone),
        from = s.from,
        to = s.to;
  final TextEditingController site;
  final TextEditingController work;
  String? from;
  String? to;
  final key = UniqueKey();
  final focus = FocusNode();

  WorkSite get value => WorkSite(site: site.text.trim(), workDone: work.text.trim(), from: from, to: to);
  bool get empty => site.text.trim().isEmpty && work.text.trim().isEmpty;
  void dispose() {
    site.dispose();
    work.dispose();
    focus.dispose();
  }
}

class _WorkReportEditorState extends State<WorkReportEditor> {
  late final _work = TextEditingController(text: widget.existing?.workDone ?? '');
  late final List<_SiteForm> _sites = [for (final s in widget.existing?.sites ?? const <WorkSite>[]) _SiteForm(s)];
  List<String> _names = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _loadNames();
  }

  Future<void> _loadNames() async {
    try {
      final n = await context.read<SessionController>().repo.reportSiteNames();
      if (mounted) setState(() => _names = n);
    } on ApiException {
      // suggestions are optional
    }
  }

  @override
  void dispose() {
    _work.dispose();
    for (final s in _sites) {
      s.dispose();
    }
    super.dispose();
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _save({required bool submit}) async {
    final sites = _sites.where((s) => !s.empty).map((s) => s.value).toList();
    for (final s in sites) {
      if (s.site.isEmpty) {
        _snack('Give each site a name.');
        return;
      }
      if (s.workDone.isEmpty) {
        _snack('Write the work done at ${s.site}.');
        return;
      }
    }
    if (submit && _work.text.trim().isEmpty && sites.isEmpty) {
      _snack('Write the work you did, or add a site with the work done there.');
      return;
    }
    setState(() => _saving = true);
    try {
      final r = await context
          .read<SessionController>()
          .repo
          .saveWorkReport(widget.day, workDone: _work.text.trim(), sites: sites, submit: submit);
      if (!mounted) return;
      _snack(submit ? 'Report submitted' : 'Draft saved');
      Navigator.pop(context, r);
    } on ApiException catch (e) {
      if (mounted) _snack(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickTime(_SiteForm f, bool from) async {
    final cur = from ? f.from : f.to;
    final parts = (cur ?? (from ? '09:00' : '17:00')).split(':');
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: int.tryParse(parts[0]) ?? 9, minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0),
    );
    if (t == null) return;
    final v = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    setState(() => from ? f.from = v : f.to = v);
  }

  String _show(String? hhmm) {
    if (hhmm == null) return '';
    final p = hhmm.split(':');
    return DateFormat('h:mm a').format(DateTime(2000, 1, 1, int.tryParse(p[0]) ?? 0, int.tryParse(p.length > 1 ? p[1] : '0') ?? 0));
  }

  Widget _siteCard(int i, _SiteForm f) {
    Widget timeBox(String label, bool from) {
      final v = from ? f.from : f.to;
      return Expanded(
        child: InkWell(
          onTap: () => _pickTime(f, from),
          borderRadius: BorderRadius.circular(10),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              isDense: true,
              suffixIcon: v == null
                  ? const Icon(Icons.schedule, size: 18)
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => from ? f.from = null : f.to = null),
                    ),
            ),
            child: Text(v == null ? 'Optional' : _show(v), style: TextStyle(color: v == null ? HsColors.textSecondary : null)),
          ),
        ),
      );
    }

    return Card(
      key: f.key,
      elevation: 0,
      color: HsColors.card,
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('Site ${i + 1}', style: const TextStyle(fontWeight: FontWeight.w700)),
            const Spacer(),
            IconButton(
              tooltip: 'Remove site',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => _sites.removeAt(i).dispose()),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Column(children: [
              RawAutocomplete<String>(
                textEditingController: f.site,
                focusNode: f.focus,
                optionsBuilder: (v) {
                  final q = v.text.trim().toLowerCase();
                  if (q.isEmpty) return const Iterable<String>.empty();
                  return _names.where((n) => n.toLowerCase().contains(q) && n.toLowerCase() != q).take(6);
                },
                fieldViewBuilder: (context, c, node, onSubmit) => TextField(
                  controller: c,
                  focusNode: node,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Site name', prefixIcon: Icon(Icons.location_on_outlined)),
                ),
                optionsViewBuilder: (context, onSelected, options) => Align(
                  alignment: Alignment.topLeft,
                  child: Material(
                    elevation: 4,
                    borderRadius: BorderRadius.circular(12),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240, maxWidth: 320),
                      child: ListView(
                        padding: EdgeInsets.zero,
                        shrinkWrap: true,
                        children: [for (final o in options) ListTile(dense: true, title: Text(o), onTap: () => onSelected(o))],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [timeBox('From', true), const SizedBox(width: 10), timeBox('To', false)]),
              const SizedBox(height: 10),
              TextField(
                controller: f.work,
                minLines: 3,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Work done at this site', alignLabelWithHint: true),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final submitted = widget.existing?.submitted ?? false;
    final n = DateTime.now();
    final isToday = DateTime(widget.day.year, widget.day.month, widget.day.day) == DateTime(n.year, n.month, n.day);
    return Scaffold(
      appBar: AppBar(title: Text(isToday ? "Today's report" : 'Report - ${DateFormat('EEE d MMM').format(widget.day)}')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 120), children: [
        TextField(
          controller: _work,
          minLines: 4,
          maxLines: 12,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Work done today',
            hintText: 'Calls, follow-ups, support, development, meetings...',
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 18),
        Row(children: [
          const Expanded(child: Text('Sites worked at', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          Text(_sites.isEmpty ? 'Only if you went to a site' : '${_sites.length}', style: const TextStyle(color: HsColors.textSecondary)),
        ]),
        for (var i = 0; i < _sites.length; i++) _siteCard(i, _sites[i]),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: () => setState(() => _sites.add(_SiteForm(WorkSite()))),
          icon: const Icon(Icons.add_location_alt_outlined),
          label: Text(_sites.isEmpty ? 'Add a site' : 'Add another site'),
        ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(children: [
            if (!submitted) ...[
              Expanded(
                child: OutlinedButton(onPressed: _saving ? null : () => _save(submit: false), child: const Text('Save draft')),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                onPressed: _saving ? null : () => _save(submit: true),
                icon: _saving
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
                label: Text(submitted ? 'Save changes' : 'Submit report'),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
