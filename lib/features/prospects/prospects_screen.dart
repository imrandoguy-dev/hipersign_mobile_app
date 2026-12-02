import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/nav.dart';
import '../../app/refresh.dart';
import '../../app/theme.dart';
import '../../core/api/api_client.dart';
import '../../core/auth/session.dart';
import '../../core/callerid/call_log_sync.dart';
import '../../shared/models/models.dart';
import '../../shared/widgets/common.dart';
import '../../shared/widgets/contact_actions.dart';
import '../customers/customer_detail_screen.dart';

/// A number found on Google Maps, waiting to be called.
class Prospect {
  Prospect(this.j);
  final Map<String, dynamic> j;
  String get id => j['id'].toString();
  String get name => j['name']?.toString() ?? '';
  String get phone => j['phone']?.toString() ?? '';
  String? get address => j['address']?.toString();
  String? get mapsUrl => j['maps_url']?.toString();
  String get status => j['status']?.toString() ?? 'New';
  int get attempts => (j['attempts'] as num?)?.toInt() ?? 0;
  int get lastDuration => (j['last_duration'] as num?)?.toInt() ?? 0;
  String? get lead => j['lead']?.toString();
  String? get search => j['search']?.toString();
  String? get place => j['place']?.toString();
  String? get assignedName => j['assigned_name']?.toString();
  DateTime? get lastCalled => DateTime.tryParse(j['last_called']?.toString() ?? '');

  PhoneInfo get phoneInfo {
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    return PhoneInfo(raw: phone, e164: phone, valid: digits.length >= 8, label: 'Mobile', telUrl: 'tel:$phone', whatsappUrl: 'https://wa.me/$digits');
  }
}

/// "New numbers": the caller's list of businesses to call. A call that connects and lasts
/// more than 5 seconds turns the number into a lead; others stay here to try again.
class ProspectsScreen extends StatefulWidget {
  const ProspectsScreen({super.key});

  @override
  State<ProspectsScreen> createState() => _ProspectsScreenState();
}

class _ProspectsScreenState extends State<ProspectsScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _tabs = [('to_call', 'To call'), ('converted', 'Became leads'), ('not_interested', 'Not interested')];
  late final TabController _tc = TabController(length: _tabs.length, vsync: this);
  final Map<String, List<Prospect>?> _items = {};
  final Map<String, String?> _next = {}; // tab -> cursor of the next page (null: all loaded)
  final Set<String> _loadingMore = {};
  Map<String, dynamic> _counts = {};
  String? _place; // filters (null = all)
  String? _industry;
  String? _person; // managers: null = mine, 'all', or a caller
  String _personName = 'Mine';
  bool _manager = false; // sees everyone's numbers and gives numbers to callers
  bool _canFind = false; // can search Google Maps (managers for anyone, cold callers for themselves)
  ApiException? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final profile = context.read<SessionController>().profile;
    _manager = profile?.can('prospect_search') ?? false;
    _canFind = _manager || (profile?.can('prospect_find') ?? false);
    if (_manager) {
      _person = 'all';
      _personName = 'Everyone';
    }
    _tc.addListener(() {
      if (!_tc.indexIsChanging) _load(_tabs[_tc.index].$1);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _load('to_call'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tc.dispose();
    super.dispose();
  }

  /// Back from a call: upload it, then refresh (a long call has made a lead).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _afterCall();
  }

  Future<void> _afterCall() async {
    final s = context.read<SessionController>();
    final user = s.profile?.user;
    if (user != null) {
      try {
        await syncCallLog(s.repo, user, force: true);
      } catch (_) {}
    }
    if (mounted) _load(_tabs[_tc.index].$1);
  }

  Future<void> _load(String tab, {bool more = false}) async {
    final cursor = more ? _next[tab] : null;
    if (more && (cursor == null || _loadingMore.contains(tab))) return;
    if (more) setState(() => _loadingMore.add(tab));
    try {
      final d = await context
          .read<SessionController>()
          .repo
          .prospects(tab: tab, person: _person, place: _place, industry: _industry, cursor: cursor);
      if (!mounted) return;
      final page = ((d['items'] as List?) ?? const []).map((e) => Prospect(Map<String, dynamic>.from(e as Map))).toList();
      setState(() {
        _error = null;
        _items[tab] = more ? [...?_items[tab], ...page] : page;
        _next[tab] = d['next_cursor']?.toString();
        _counts = Map<String, dynamic>.from((d['counts'] as Map?) ?? const {});
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (more) {
        showSnack(e.message, error: true);
      } else {
        setState(() => _error = e);
      }
    } finally {
      if (more && mounted) setState(() => _loadingMore.remove(tab));
    }
  }

  /// Pick a place or industry to show only those numbers.
  Future<void> _pickFilter({required bool place}) async {
    final ({List<(String, int)> places, List<(String, int)> industries}) f;
    try {
      f = await context.read<SessionController>().repo.prospectFilters(person: _person);
    } on ApiException catch (e) {
      showSnack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final options = place ? f.places : f.industries;
    final current = place ? _place : _industry;
    final picked = await showModalBottomSheet<(bool, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(place ? 'Place' : 'Industry', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            ListTile(
              leading: const Icon(Icons.all_inclusive),
              title: Text(place ? 'All places' : 'All industries'),
              trailing: current == null ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, (true, null)),
            ),
            const Divider(),
            if (options.isEmpty)
              const Padding(padding: EdgeInsets.all(16), child: Text('Nothing to filter yet.')),
            for (final o in options)
              ListTile(
                title: Text(o.$1),
                subtitle: Text('${o.$2} number${o.$2 == 1 ? '' : 's'}'),
                trailing: current == o.$1 ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, (true, o.$1)),
              ),
          ]),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (place) {
        _place = picked.$2;
      } else {
        _industry = picked.$2;
      }
    });
    _reloadAll();
  }

  Widget _filterBar() {
    Widget chip(String label, String? value, bool place) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: InputChip(
            avatar: Icon(place ? Icons.place_outlined : Icons.category_outlined, size: 18),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(value ?? label, overflow: TextOverflow.ellipsis),
            ),
            selected: value != null,
            onPressed: () => _pickFilter(place: place),
            onDeleted: value == null
                ? null
                : () {
                    setState(() {
                      if (place) {
                        _place = null;
                      } else {
                        _industry = null;
                      }
                    });
                    _reloadAll();
                  },
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(children: [chip('All places', _place, true), chip('All industries', _industry, false)]),
    );
  }

  void _reloadAll() {
    _items.clear();
    _next.clear();
    _load(_tabs[_tc.index].$1);
  }

  /// Add one number from a Google Business link, or search Google Maps for many.
  Future<void> _addMenu() async {
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.add_link),
            title: const Text('Add a number'),
            subtitle: const Text('Paste a Google Business link, or type the number'),
            onTap: () => Navigator.pop(ctx, 'one'),
          ),
          ListTile(
            leading: const Icon(Icons.travel_explore),
            title: const Text('Find numbers'),
            subtitle: const Text('Search Google Maps for businesses in a place'),
            onTap: () => Navigator.pop(ctx, 'find'),
          ),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => pick == 'one' ? AddNumberScreen(manager: _manager) : const FindNumbersScreen()),
    );
    if (added == true) _reloadAll();
  }

  Future<void> _pickPerson() async {
    List<MeetingPerson> people;
    try {
      people = await context.read<SessionController>().repo.prospectCallers();
    } on ApiException catch (e) {
      showSnack(e.message, error: true);
      return;
    }
    if (!mounted) return;
    final picked = await showModalBottomSheet<(String?, String)>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(leading: const Icon(Icons.groups_2_outlined), title: const Text('Everyone'), onTap: () => Navigator.pop(ctx, ('all', 'Everyone'))),
          ListTile(leading: const Icon(Icons.person), title: const Text('Mine'), onTap: () => Navigator.pop(ctx, (null, 'Mine'))),
          const Divider(),
          for (final p in people)
            ListTile(leading: const Icon(Icons.person_outline), title: Text(p.name), onTap: () => Navigator.pop(ctx, (p.id, p.name))),
        ]),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _person = picked.$1;
        _personName = picked.$2;
      });
      _reloadAll();
    }
  }

  Future<void> _convert(Prospect p) async {
    final repo = context.read<SessionController>().repo;
    final party = await runWrite(context, () => repo.convertProspect(p.id), success: '${p.name} is now a lead');
    if (party == null || !mounted) return;
    bumpRefresh();
    _reloadAll();
    Navigator.push(context, MaterialPageRoute(builder: (_) => CustomerDetailScreen(doctype: party.doctype, name: party.id, title: party.name)));
  }

  Future<void> _notInterested(Prospect p) async {
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${p.name}: not interested?'),
        content: TextField(controller: c, decoration: const InputDecoration(labelText: 'Reason (optional)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Not interested')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final repo = context.read<SessionController>().repo;
    final done = await runWrite(context, () => repo.setProspectStatus(p.id, 'Not Interested', notes: c.text.trim().isEmpty ? null : c.text.trim()).then((_) => true),
        success: 'Moved to Not interested');
    if (done == true) _reloadAll();
  }

  Future<void> _backToList(Prospect p) async {
    final repo = context.read<SessionController>().repo;
    final done = await runWrite(context, () => repo.setProspectStatus(p.id, 'New').then((_) => true), success: 'Back in To call');
    if (done == true) _reloadAll();
  }

  Widget _row(Prospect p, String tab) {
    final info = [
      if (p.attempts == 0) 'Not called yet' else '${p.attempts} call${p.attempts == 1 ? '' : 's'}${p.lastDuration > 0 ? ' · last ${p.lastDuration}s' : ' · not connected'}',
      if (p.lastCalled != null) fmtDayTime(p.lastCalled),
      if (_person != null && p.assignedName != null) p.assignedName!,
    ].join(' · ');
    final tags = [if (_industry == null && p.search != null) p.search!, if (_place == null && p.place != null) p.place!].join(' · ');
    return Card(
      elevation: 0,
      color: p.status == 'Not Connected' ? HsColors.pending : HsColors.card,
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(p.phone, style: const TextStyle(fontSize: 13.5)),
                if (p.address != null)
                  Text(p.address!, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
                if (tags.isNotEmpty) Text(tags, style: const TextStyle(fontSize: 12, color: HsColors.accent)),
                const SizedBox(height: 2),
                Text(info, style: const TextStyle(fontSize: 12, color: HsColors.textSecondary)),
              ]),
            ),
            if (tab == 'to_call') ContactButtons(phone: p.phoneInfo),
          ]),
          Wrap(spacing: 4, children: [
            if (tab == 'to_call') ...[
              TextButton.icon(onPressed: () => _convert(p), icon: const Icon(Icons.person_add_alt_1, size: 18), label: const Text('Make lead')),
              TextButton.icon(onPressed: () => _notInterested(p), icon: const Icon(Icons.block, size: 18), label: const Text('Not interested')),
            ],
            if (tab == 'converted' && p.lead != null)
              TextButton.icon(
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => CustomerDetailScreen(doctype: 'CRM Lead', name: p.lead!, title: p.name))),
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Open lead'),
              ),
            if (tab == 'not_interested')
              TextButton.icon(onPressed: () => _backToList(p), icon: const Icon(Icons.undo, size: 18), label: const Text('Call again')),
            if (p.mapsUrl != null)
              TextButton.icon(
                onPressed: () => launchUrl(Uri.parse(p.mapsUrl!), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.map_outlined, size: 18),
                label: const Text('Map'),
              ),
          ]),
        ]),
      ),
    );
  }

  Widget _list(String tab) {
    final items = _items[tab];
    if (items == null) {
      return _error != null
          ? Center(child: EmptyState(icon: Icons.error_outline, title: 'Could not load', message: _error!.message))
          : const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: () => _load(tab),
      child: items.isEmpty
          ? ListView(children: [
              EmptyState(
                icon: Icons.phone_in_talk_outlined,
                title: tab == 'to_call' ? 'No new numbers to call' : 'Nothing here yet',
                message: tab == 'to_call'
                    ? (_canFind ? 'Tap Find numbers to search Google Maps.' : 'Your manager will add numbers for you.')
                    : null,
              ),
            ])
          : NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.extentAfter < 600) _load(tab, more: true); // near the end: next page
                return false;
              },
              child: ListView(padding: const EdgeInsets.only(top: 6, bottom: 90), children: [
                if (tab == 'to_call')
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Text('A call that connects for more than 5 seconds makes it a lead automatically.',
                        style: TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
                  ),
                for (final p in items) _row(p, tab),
                if (_next[tab] != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Center(
                      child: _loadingMore.contains(tab)
                          ? const CircularProgressIndicator()
                          : TextButton(onPressed: () => _load(tab, more: true), child: const Text('Show more')),
                    ),
                  ),
              ]),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    String label((String, String) t) {
      final n = _counts[t.$1];
      return n == null ? t.$2 : '${t.$2} ($n)';
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('New numbers', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (_manager)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                avatar: const Icon(Icons.filter_list, size: 18),
                label: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 110), child: Text(_personName, overflow: TextOverflow.ellipsis)),
                onPressed: _pickPerson,
              ),
            ),
        ],
        bottom: TabBar(controller: _tc, isScrollable: true, tabs: [for (final t in _tabs) Tab(text: label(t))]),
      ),
      body: Column(children: [
        _filterBar(),
        Expanded(child: TabBarView(controller: _tc, children: [for (final t in _tabs) _list(t.$1)])),
      ]),
      floatingActionButton: _canFind
          ? FloatingActionButton.extended(
              onPressed: _addMenu,
              icon: const Icon(Icons.add_call),
              label: const Text('Add numbers'),
            )
          : null,
    );
  }
}

/// Search Google Maps for a kind of business in a place. Managers give the new numbers to
/// callers; a cold caller gets them on their own list.
class FindNumbersScreen extends StatefulWidget {
  const FindNumbersScreen({super.key});

  @override
  State<FindNumbersScreen> createState() => _FindNumbersScreenState();
}

class _FindNumbersScreenState extends State<FindNumbersScreen> {
  final _business = TextEditingController();
  final _places = TextEditingController();
  final _count = TextEditingController(text: '70');
  List<MeetingPerson>? _callers;
  final Set<String> _picked = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final c = await context.read<SessionController>().repo.prospectCallers();
        if (mounted) {
          setState(() {
            _callers = c;
            if (c.length == 1) _picked.add(c.first.id); // a cold caller: numbers go to their own list
          });
        }
      } on ApiException catch (e) {
        showSnack(e.message, error: true);
        if (mounted) setState(() => _callers = const []);
      }
    });
  }

  @override
  void dispose() {
    _business.dispose();
    _places.dispose();
    _count.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    final business = _business.text.trim(), places = _places.text.trim();
    final count = int.tryParse(_count.text.trim()) ?? 70;
    if (business.isEmpty) return showMissing(context, 'Business type', 'Type what kind of businesses to find, e.g. solar companies.');
    if (places.isEmpty) return showMissing(context, 'Place', 'Type the place, e.g. Kochi.');
    if (_picked.isEmpty) return showMissing(context, 'Callers', 'Choose who will call these numbers.');
    setState(() => _busy = true);
    try {
      final r = await context.read<SessionController>().repo.findProspects(business, places, count, _picked.toList());
      if (!mounted) return;
      final found = (r['found'] as num?)?.toInt() ?? 0;
      final per = ((r['per_caller'] as List?) ?? const []).map((e) => '${(e as Map)['name']}: ${e['count']}').join('\n');
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(found == 0 ? 'No new numbers' : '$found new numbers added'),
          content: Text([
            if (found > 0) per,
            if ((r['skipped_known'] as num? ?? 0) > 0) '${r['skipped_known']} were already in ERP (skipped).',
            if (r['short'] == true && found > 0) 'Google had fewer new results than asked. Try another place or business type for more.',
            if (found == 0) 'Everything Google found is already in ERP. Try another place or business type.',
          ].join('\n\n')),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
      if (mounted && found > 0) Navigator.pop(context, true);
    } on ApiException catch (e) {
      showSnack(e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final callers = _callers;
    return Scaffold(
      appBar: AppBar(title: const Text('Find new numbers')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(
          controller: _business,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'What businesses', hintText: 'e.g. solar companies, builders'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _places,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Where', hintText: 'e.g. Kochi, Thrissur, Kakkanad'),
        ),
        const SizedBox(height: 4),
        const Text('Separate several with commas.', style: TextStyle(fontSize: 12, color: HsColors.textSecondary)),
        const SizedBox(height: 12),
        TextField(controller: _count, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'How many numbers')),
        const SizedBox(height: 16),
        if (callers != null && callers.length == 1)
          Text('The numbers go to your own list (${callers.first.name}).',
              style: const TextStyle(fontSize: 13, color: HsColors.textSecondary))
        else ...[
          const Text('Give them to', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('Shared out evenly.', style: TextStyle(fontSize: 12, color: HsColors.textSecondary)),
        ],
        if (callers == null)
          const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
        else if (callers.isEmpty)
          const Padding(padding: EdgeInsets.all(8), child: Text('No cold callers or sales people found. Give the role in ERP first.'))
        else if (callers.length > 1)
          for (final c in callers)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _picked.contains(c.id),
              title: Text(c.name),
              onChanged: (v) => setState(() => v == true ? _picked.add(c.id) : _picked.remove(c.id)),
            ),
        const SizedBox(height: 8),
        const Text('Numbers already in ERP (customers, leads, contacts, earlier searches) are skipped.',
            style: TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: _busy ? null : _find,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.travel_explore),
            label: Text(_busy ? 'Searching Google Maps…' : 'Find numbers'),
          ),
        ),
      ),
    );
  }
}


/// Add one number: paste a Google Business / Maps link (name, phone and address are fetched
/// from Google) or type it in. Managers can give it to someone else; everyone else gets it
/// on their own list.
class AddNumberScreen extends StatefulWidget {
  const AddNumberScreen({super.key, required this.manager});
  final bool manager;

  @override
  State<AddNumberScreen> createState() => _AddNumberScreenState();
}

class _AddNumberScreenState extends State<AddNumberScreen> {
  final _link = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  List<MeetingPerson>? _people; // managers: who can get the number
  String? _assignTo; // null = me
  String? _mapsUrl;
  String? _duplicate;
  bool _fetching = false, _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.manager) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          final p = await context.read<SessionController>().repo.prospectCallers();
          if (mounted) setState(() => _people = p);
        } on ApiException catch (e) {
          showSnack(e.message, error: true);
        }
      });
    }
  }

  @override
  void dispose() {
    for (final c in [_link, _name, _phone, _address]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text?.trim() ?? '';
    if (t.isEmpty) {
      showSnack('Nothing copied yet. Copy the Google link first.', error: true);
      return;
    }
    _link.text = t;
    await _fetch();
  }

  /// Google link -> fill name / phone / address (only empty boxes are filled).
  Future<void> _fetch() async {
    final link = _link.text.trim();
    if (link.isEmpty) {
      showSnack('Paste the Google Business link first.', error: true);
      return;
    }
    setState(() => _fetching = true);
    try {
      final r = await context.read<SessionController>().repo.addProspectNumber(link: link, preview: true);
      if (!mounted) return;
      final n = Map<String, dynamic>.from((r['number'] as Map?) ?? const {});
      void put(TextEditingController c, Object? v) {
        final s = v?.toString().trim() ?? '';
        if (s.isNotEmpty && c.text.trim().isEmpty) c.text = s;
      }

      put(_name, n['business_name']);
      put(_phone, n['phone']);
      put(_address, n['address']);
      setState(() {
        _mapsUrl = n['maps_url']?.toString();
        _duplicate = n['duplicate']?.toString();
      });
      if ((n['phone'] ?? '').toString().isEmpty) showSnack('Google has no phone number for this business. Type it in.', error: true);
    } on ApiException catch (e) {
      showSnack(e.message, error: true);
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<void> _save() async {
    final phone = _phone.text.trim(), name = _name.text.trim();
    if (phone.isEmpty) return showMissing(context, 'Phone number', 'Paste a Google link and tap Get details, or type the number.');
    if (name.isEmpty) return showMissing(context, 'Business name', 'Type the business name.');
    setState(() => _saving = true);
    try {
      await context.read<SessionController>().repo.addProspectNumber(
            link: _link.text.trim(),
            phone: phone,
            name: name,
            address: _address.text.trim(),
            assignTo: widget.manager ? _assignTo : null,
          );
      if (!mounted) return;
      final to = widget.manager ? _assignTo : null;
      final toName = to == null ? null : (_people ?? const <MeetingPerson>[]).where((p) => p.id == to).map((p) => p.name).firstOrNull ?? to;
      showSnack(toName == null ? 'Added to your list.' : "Added to $toName's list.");
      Navigator.pop(context, true);
    } on ApiException catch (e) {
      showSnack(e.message, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.read<SessionController>().profile;
    return Scaffold(
      appBar: AppBar(title: const Text('Add a number')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(
          controller: _link,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Google Business / Maps link',
            hintText: 'Paste the link shared from Google',
            prefixIcon: const Icon(Icons.storefront_outlined),
            suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste), onPressed: _fetching ? null : _paste),
          ),
          onSubmitted: (_) => _fetch(),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _fetching ? null : _fetch,
            icon: _fetching
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.auto_fix_high, size: 18),
            label: const Text('Get details'),
          ),
        ),
        if (_duplicate != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: HsColors.danger.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
            child: Text(_duplicate!, style: const TextStyle(color: HsColors.danger, fontWeight: FontWeight.w600)),
          ),
        TextField(controller: _name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Business name *')),
        const SizedBox(height: 12),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone number *'),
          onChanged: (_) => setState(() => _duplicate = null),
        ),
        const SizedBox(height: 12),
        TextField(controller: _address, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'Address')),
        if (_mapsUrl != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => launchUrl(Uri.parse(_mapsUrl!), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.map_outlined, size: 18),
              label: const Text('Open on Google Maps'),
            ),
          ),
        const SizedBox(height: 16),
        if (widget.manager) ...[
          const Text('Give to', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String?>(
            initialValue: _assignTo,
            isExpanded: true,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.person_outline)),
            items: [
              DropdownMenuItem<String?>(value: null, child: Text('Me${me != null ? ' (${me.fullName})' : ''}')),
              for (final p in _people ?? const <MeetingPerson>[])
                if (p.id != me?.user) DropdownMenuItem<String?>(value: p.id, child: Text(p.name)),
            ],
            onChanged: (v) => setState(() => _assignTo = v),
          ),
        ] else
          const Text('The number goes on your own list.', style: TextStyle(fontSize: 13, color: HsColors.textSecondary)),
        const SizedBox(height: 8),
        const Text('Numbers already in ERP or on someone\'s list are not added twice.',
            style: TextStyle(fontSize: 12.5, color: HsColors.textSecondary)),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: _saving || _fetching ? null : _save,
            icon: _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.add_call),
            label: Text(_saving ? 'Adding…' : 'Add number'),
          ),
        ),
      ),
    );
  }
}
