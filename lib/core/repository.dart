import 'dart:convert';
import 'dart:io';

import 'package:intl/intl.dart';

import '../shared/models/calls.dart';
import '../shared/models/development.dart';
import '../shared/models/sales.dart';
import '../shared/models/team.dart';
import '../shared/models/models.dart';
import '../shared/models/whatsapp.dart';
import 'api/api_client.dart';
import 'cache/cache_store.dart';

String ymd(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// Result of a cached read: [data] may come from cache while [error] says why
/// the network refresh failed (offline banner, last-synced time).
class Loaded<T> {
  Loaded(this.data, this.syncedAt, {this.error, this.fromCache = false});
  final T data;
  final DateTime? syncedAt;
  final ApiException? error;
  final bool fromCache;
}

class CalendarData {
  CalendarData({required this.items, required this.overdue, required this.unscheduled, this.tasks = const [], this.tasksOverdue = const []});
  final List<Activity> items;
  final List<Activity> overdue;
  final List<Activity> unscheduled;
  final List<DevTask> tasks; // team tasks / development work due in the range (by deadline)
  final List<DevTask> tasksOverdue; // still open, deadline passed

  factory CalendarData.fromJson(Map<String, dynamic> j) {
    List<Activity> list(String k) =>
        ((j[k] as List?) ?? const []).map((e) => Activity.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    List<DevTask> tasks(String k) =>
        ((j[k] as List?) ?? const []).map((e) => DevTask.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    return CalendarData(
      items: list('items'),
      overdue: list('overdue'),
      unscheduled: list('unscheduled'),
      tasks: tasks('tasks'),
      tasksOverdue: tasks('tasks_overdue'),
    );
  }
}

/// All server calls used by the screens, with read-through caching.
class Repository {
  Repository(this.api, this.cache);

  final ApiClient api;
  final CacheStore cache;

  /// Cached value for [key], or null.
  CachedEntry? cached(String key) => cache.read(key);

  /// Fetch from the server and cache the raw JSON on success.
  Future<dynamic> fetch(String key, String method, Map<String, dynamic> params) async {
    final data = await api.get(method, params);
    await cache.write(key, data);
    return data;
  }

  // ------------------------------------------------------------ calendar

  static String calendarKey(DateTime start, DateTime end) => 'cal:${ymd(start)}:${ymd(end)}';

  Future<CalendarData> calendar(DateTime start, DateTime end) async {
    final data = await fetch(calendarKey(start, end), 'calendar.get_my_day', {'start_date': ymd(start), 'end_date': ymd(end)});
    return CalendarData.fromJson(Map<String, dynamic>.from(data as Map));
  }

  CalendarData? cachedCalendar(DateTime start, DateTime end) {
    final c = cached(calendarKey(start, end));
    return c == null ? null : CalendarData.fromJson(Map<String, dynamic>.from(c.data as Map));
  }

  Future<Map<String, Map<String, int>>> monthMarkers(DateTime month) async {
    final key = 'month:${DateFormat('yyyy-MM').format(month)}';
    final data = await fetch(key, 'calendar.get_month_markers', {'month': DateFormat('yyyy-MM').format(month)});
    return _markers(data);
  }

  Map<String, Map<String, int>>? cachedMonthMarkers(DateTime month) {
    final c = cached('month:${DateFormat('yyyy-MM').format(month)}');
    return c == null ? null : _markers(c.data);
  }

  Map<String, Map<String, int>> _markers(dynamic data) {
    final days = Map<String, dynamic>.from(((data as Map)['days'] as Map?) ?? const {});
    return days.map((k, v) => MapEntry(k, Map<String, dynamic>.from(v as Map).map((s, n) => MapEntry(s, (n as num).toInt()))));
  }

  // ------------------------------------------------------------ activities

  PageResult<Activity> _activityPage(dynamic data) {
    final m = Map<String, dynamic>.from(data as Map);
    return PageResult(
      ((m['items'] as List?) ?? const []).map((e) => Activity.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      m['next_cursor']?.toString(),
    );
  }

  /// person: null = mine; managers: 'all' (everyone) or a user id.
  Future<PageResult<Activity>> activities({required bool meetings, required String status, String? cursor, String? person}) async {
    final method = meetings ? 'activities.get_meetings' : 'activities.get_followups';
    final key = '${meetings ? 'meet' : 'fu'}:$status${person == null ? '' : ':$person'}';
    final args = {'status': status, 'page_size': 30, if (person != null) 'person': person};
    final data = cursor == null ? await fetch(key, method, args) : await api.get(method, {...args, 'cursor': cursor});
    return _activityPage(data);
  }

  PageResult<Activity>? cachedActivities({required bool meetings, required String status, String? person}) {
    final c = cached('${meetings ? 'meet' : 'fu'}:$status${person == null ? '' : ':$person'}');
    return c == null ? null : _activityPage(c.data);
  }

  Future<Activity> activity(String id) async {
    final data = await fetch('act:$id', 'activities.get_detail', {'activity_id': id});
    return Activity.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Activity? cachedActivity(String id) {
    final c = cached('act:$id');
    return c == null ? null : Activity.fromJson(Map<String, dynamic>.from(c.data as Map));
  }

  Future<Activity> createActivity(Map<String, dynamic> payload) async {
    final data = await api.post('activities.create_activity', payload);
    return Activity.fromJson(Map<String, dynamic>.from((data as Map)['activity'] as Map));
  }

  Future<void> deleteActivity(String id, {String? reason}) =>
      api.post('activities.delete_activity', {'activity_id': id, 'reason': reason});

  /// Edit an open follow-up / meeting. Only the keys given are changed.
  /// Returns null when you took yourself out of the meeting.
  Future<Activity?> updateActivity(String id, Map<String, dynamic> values) async {
    final data = await api.post('activities.update_activity', {'activity_id': id, ...values});
    final a = (data as Map)['activity'];
    return a is Map ? Activity.fromJson(Map<String, dynamic>.from(a)) : null;
  }

  /// Everyone who can be added to a meeting.
  Future<List<MeetingPerson>> meetingPeople() async {
    final data = await fetch('meeting_people', 'activities.people', const {});
    return (((data as Map)['items'] as List?) ?? const [])
        .map((e) => MeetingPerson((e as Map)['id'].toString(), e['name']?.toString() ?? e['id'].toString()))
        .toList();
  }

  Future<Activity> updateStatus(String id, String status, {String? outcome, String? notes}) async {
    final data = await api.post('activities.update_status', {'activity_id': id, 'status': status, 'outcome': outcome, 'notes': notes});
    return Activity.fromJson(Map<String, dynamic>.from((data as Map)['activity'] as Map));
  }

  Future<Activity> reschedule(String id, DateTime start, DateTime? end, String? reason) async {
    final data = await api.post('activities.reschedule_activity', {
      'activity_id': id,
      'new_start_datetime': _iso(start),
      'new_end_datetime': end == null ? null : _iso(end),
      'reason': reason,
    });
    return Activity.fromJson(Map<String, dynamic>.from((data as Map)['activity'] as Map));
  }

  Future<void> addNote(String id, String note) => api.post('activities.add_note', {'activity_id': id, 'note': note});

  Future<void> logContact(String id, String channel) =>
      api.post('activities.log_contact', {'activity_id': id, 'channel': channel});

  // ------------------------------------------------------------ customers

  PageResult<Party> _partyPage(dynamic data) {
    final m = Map<String, dynamic>.from(data as Map);
    return PageResult(
      ((m['items'] as List?) ?? const []).map((e) => Party.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      m['next_cursor']?.toString(),
    );
  }

  Future<PageResult<Party>> searchParties(String query, String kind, {String? cursor}) async {
    final params = {'query': query, 'kind': kind, 'cursor': cursor, 'page_size': 30};
    // Only the default (empty search) first page is cached, to keep customer data on the phone minimal.
    final data = (query.isEmpty && cursor == null)
        ? await fetch('cust:$kind', 'customers.search', params)
        : await api.get('customers.search', params);
    return _partyPage(data);
  }

  PageResult<Party>? cachedParties(String kind) {
    final c = cached('cust:$kind');
    return c == null ? null : _partyPage(c.data);
  }

  Future<Map<String, dynamic>> partyDetail(String doctype, String name) async {
    final data = await api.get('customers.get_detail', {'doctype': doctype, 'name': name});
    return Map<String, dynamic>.from(data as Map);
  }

  // ------------------------------------------------------------ quotations

  Future<(List<QuoteCompany>, String?)> quoteOptions({bool invoice = false}) async {
    final d = Map<String, dynamic>.from(await api.get(invoice ? 'invoices.options' : 'quotations.options') as Map);
    final companies = ((d['companies'] as List?) ?? const []).map((e) {
      final c = Map<String, dynamic>.from(e as Map);
      return QuoteCompany(
        name: c['name'].toString(),
        currency: c['currency']?.toString() ?? '',
        taxes: ((c['taxes'] as List?) ?? const []).map((t) => t.toString()).toList(),
        defaultTax: str(c['default_tax']),
        modes: PayMode.listFrom(c['modes']),
      );
    }).toList();
    return (companies, str(d['default_company']));
  }

  Future<List<QuoteLine>> quoteItems(String query, String? company) async {
    final d = Map<String, dynamic>.from(await api.get('quotations.items', {'query': query, 'company': company}) as Map);
    return ((d['items'] as List?) ?? const []).map((e) => QuoteLine.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<Quote> createQuote(Map<String, dynamic> values) async =>
      Quote.fromJson(Map<String, dynamic>.from(await api.post('quotations.create', values) as Map));

  Future<Quote> quote(String id) async =>
      Quote.fromJson(Map<String, dynamic>.from(await api.get('quotations.get_quotation', {'quotation_id': id}) as Map));

  Future<Quote> submitQuote(String id) async =>
      Quote.fromJson(Map<String, dynamic>.from(await api.post('quotations.submit', {'quotation_id': id}) as Map));

  Future<void> sendQuoteWhatsApp(String id, String phone) => api.post('quotations.send_whatsapp', {'quotation_id': id, 'phone': phone});

  Future<String> quotePdf(String id) async {
    final path = '${Directory.systemTemp.path}/$id-${DateTime.now().millisecondsSinceEpoch}.pdf';
    await api.downloadTo('quotations.pdf', {'quotation_id': id}, path, what: 'quotation');
    return path;
  }

  // ------------------------------------------------------------ invoices & payments

  Invoice _inv(dynamic d) => Invoice.fromJson(Map<String, dynamic>.from(d as Map));

  Future<Invoice> createInvoice(Map<String, dynamic> values) async => _inv(await api.post('invoices.create', values));

  Future<Invoice> invoice(String id) async => _inv(await api.get('invoices.get_invoice', {'invoice_id': id}));

  Future<Invoice> submitInvoice(String id) async => _inv(await api.post('invoices.submit', {'invoice_id': id}));

  Future<Invoice> recordPayment(String id, double amount, String mode, String? reference) async => _inv(await api.post(
      'invoices.record_payment', {'invoice_id': id, 'amount': amount, 'mode_of_payment': mode, 'reference_no': reference}));

  Future<void> sendInvoiceWhatsApp(String id, String phone) => api.post('invoices.send_whatsapp', {'invoice_id': id, 'phone': phone});

  Future<String> invoicePdf(String id) async {
    final path = '${Directory.systemTemp.path}/$id-${DateTime.now().millisecondsSinceEpoch}.pdf';
    await api.downloadTo('invoices.pdf', {'invoice_id': id}, path, what: 'invoice');
    return path;
  }

  // ------------------------------------------------------------ trials

  Future<List<Booking>> bookings(String status) async {
    final data = await fetch('trials:$status', 'trials.list_bookings', {'status': status, 'page_size': 50});
    return _bookings(data);
  }

  List<Booking>? cachedBookings(String status) {
    final c = cached('trials:$status');
    return c == null ? null : _bookings(c.data);
  }

  List<Booking> _bookings(dynamic data) => (((data as Map)['items'] as List?) ?? const [])
      .map((e) => Booking.fromJson(Map<String, dynamic>.from(e as Map)))
      .toList();

  Future<Booking> booking(String id) async {
    final data = await api.get('trials.get_booking_detail', {'booking_id': id});
    return Booking.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<List<Map<String, String>>> trainers() async {
    final data = await api.get('trials.get_trainers');
    return (((data as Map)['items'] as List?) ?? const [])
        .map((e) => {'id': (e as Map)['id'].toString(), 'name': e['name'].toString()})
        .toList();
  }

  /// Checks an exact time typed by hand (e.g. 10:15 - 11:30) and returns it as a bookable slot.
  Future<TrainerSlot> checkTrainerTime(String trainer, DateTime start, DateTime end) async {
    final data = await api.get('trials.check_time', {'trainer': trainer, 'start': iso(start), 'end': iso(end)});
    return TrainerSlot.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<List<TrainerSlot>> slots(DateTime from, DateTime to, {String? trainer, String? bookingType}) async {
    final data = await api.get('trials.get_available_slots', {
      'start_date': ymd(from),
      'end_date': ymd(to),
      'trainer': trainer,
      'booking_type': bookingType,
    });
    return (((data as Map)['items'] as List?) ?? const [])
        .map((e) => TrainerSlot.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Books the trial: the chosen session, plus (for a multi-day trial) the same time on each
  /// following day the trainer works. Returns the booking and the days that couldn't be booked.
  Future<(Booking, List<Map<String, dynamic>>)> book({
    required String slotId,
    String? customer,
    String? lead,
    String? deal,
    required String bookingType,
    String? notes,
    required String idempotencyKey,
    int trialDays = 1,
  }) async {
    final data = Map<String, dynamic>.from(await api.post('trials.book_trial', {
      'trainer_slot': slotId,
      'customer': customer,
      'lead': lead,
      'deal': deal,
      'booking_type': bookingType,
      'notes': notes,
      'idempotency_key': idempotencyKey,
      'trial_days': trialDays,
    }) as Map);
    final skipped = ((data['skipped'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    return (Booking.fromJson(Map<String, dynamic>.from(data['booking'] as Map)), skipped);
  }

  Future<Booking> addTrialSession(String bookingId, String slotId, String idempotencyKey) async {
    final data = await api.post('trials.add_trial_session', {
      'booking_id': bookingId,
      'trainer_slot': slotId,
      'idempotency_key': idempotencyKey,
    });
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  Future<Booking> setTrialDays(String bookingId, int days) async {
    final data = await api.post('trials.set_trial_days', {'booking_id': bookingId, 'days': days});
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  Future<Booking> rescheduleBooking(String id, String newSlot, String? reason) async {
    final data = await api.post('trials.reschedule_booking', {'booking_id': id, 'new_slot_id': newSlot, 'reason': reason});
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  Future<Booking> cancelBooking(String id, String? reason) async {
    final data = await api.post('trials.cancel_booking', {'booking_id': id, 'reason': reason});
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  // ------------------------------------------------------------ new numbers (Google Maps)

  Future<Map<String, dynamic>> prospects(
          {String tab = 'to_call', String? person, String? place, String? industry, String? cursor}) async =>
      Map<String, dynamic>.from(await api.get('prospects.get_list', {
        'tab': tab,
        if (person != null) 'person': person,
        if (place != null) 'place': place,
        if (industry != null) 'industry': industry,
        if (cursor != null) 'cursor': cursor,
        'page_size': 50,
      }) as Map);

  /// Places and industries (the business searched) among the numbers, with counts.
  Future<({List<(String, int)> places, List<(String, int)> industries})> prospectFilters({String? person}) async {
    final d = Map<String, dynamic>.from(await api.get('prospects.filters', {if (person != null) 'person': person}) as Map);
    List<(String, int)> of(String k) => ((d[k] as List?) ?? const [])
        .map((e) => ((e as Map)['value'].toString(), (e['count'] as num?)?.toInt() ?? 0))
        .toList();
    return (places: of('places'), industries: of('industries'));
  }

  Future<List<MeetingPerson>> prospectCallers() async {
    final d = await api.get('prospects.callers');
    return (((d as Map)['items'] as List?) ?? const [])
        .map((e) => MeetingPerson((e as Map)['id'].toString(), e['name']?.toString() ?? e['id'].toString()))
        .toList();
  }

  Future<Map<String, dynamic>> findProspects(String business, String places, int count, List<String> callers) async =>
      Map<String, dynamic>.from(await api.post('prospects.find', {
        'business': business,
        'places': places,
        'count': count,
        'callers': jsonEncode(callers),
      }) as Map);

  /// One new number from a Google Business / Maps link and/or typed in. preview: only fetch +
  /// check (name, phone, address, duplicate), nothing saved. Non-managers always get it themselves.
  Future<Map<String, dynamic>> addProspectNumber({
    String? link,
    String? phone,
    String? name,
    String? address,
    String? assignTo,
    bool preview = false,
  }) async =>
      Map<String, dynamic>.from(await api.post('prospects.add_number', {
        if (link != null && link.isNotEmpty) 'link': link,
        if (phone != null && phone.isNotEmpty) 'phone': phone,
        if (name != null && name.isNotEmpty) 'name': name,
        if (address != null && address.isNotEmpty) 'address': address,
        if (assignTo != null && assignTo.isNotEmpty) 'assign_to': assignTo,
        if (preview) 'preview': 1,
      }) as Map);

  Future<Party> convertProspect(String id) async {
    final d = Map<String, dynamic>.from(await api.post('prospects.convert', {'prospect_id': id}) as Map);
    return Party.fromJson(Map<String, dynamic>.from(d['party'] as Map));
  }

  Future<void> setProspectStatus(String id, String status, {String? notes}) =>
      api.post('prospects.set_status', {'prospect_id': id, 'status': status, if (notes != null) 'notes': notes});

  /// New lead / deal / customer. Returns (party, created) - created is false when the number
  /// was already in ERP and that record came back.
  Future<(Party, bool)> createParty(String kind, {String? company, String? person, String? phone, String? email}) async {
    final d = Map<String, dynamic>.from(await api.post('customers.create_party', {
      'kind': kind,
      if ((company ?? '').isNotEmpty) 'company': company,
      if ((person ?? '').isNotEmpty) 'person': person,
      if ((phone ?? '').isNotEmpty) 'phone': phone,
      if ((email ?? '').isNotEmpty) 'email': email,
    }) as Map);
    return (Party.fromJson(Map<String, dynamic>.from(d['party'] as Map)), d['created'] == true);
  }

  /// Lead -> Deal. Returns the deal.
  Future<Party> convertToDeal(String lead) async {
    final d = Map<String, dynamic>.from(await api.post('customers.convert_to_deal', {'name': lead}) as Map);
    return Party.fromJson(Map<String, dynamic>.from(d['party'] as Map));
  }

  /// The people (and numbers) of a customer / lead / deal.
  Future<List<ContactPerson>> partyContacts(String doctype, String name) async {
    final d = await api.get('customers.contacts', {'doctype': doctype, 'name': name});
    return (((d as Map)['items'] as List?) ?? const [])
        .map((e) => ContactPerson.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<ContactPerson> addContactPerson(String doctype, String name,
      {required String fullName, String? phone, String? designation, String? email}) async {
    final d = await api.post('customers.add_contact', {
      'doctype': doctype,
      'name': name,
      'full_name': fullName,
      'phone': phone,
      'designation': designation,
      'email': email,
    });
    return ContactPerson.fromJson(Map<String, dynamic>.from(d as Map));
  }

  Future<Booking> addTrialNote(String id, String text) async {
    final data = await api.post('trials.add_note', {'booking_id': id, 'text': text});
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  Future<Booking> completeBooking(String id, String? notes) async {
    final data = await api.post('trials.complete_booking', {'booking_id': id, 'completion_notes': notes});
    return Booking.fromJson(Map<String, dynamic>.from((data as Map)['booking'] as Map));
  }

  /// ERP customer/lead for this number, else the Google Maps business (server-side lookup).
  Future<NumberLookup> lookupNumber(String phone) async =>
      NumberLookup.fromJson(Map<String, dynamic>.from(await api.get('customers.lookup_number', {'phone': phone}) as Map));

  /// How many leads this session created (the caller-ID numbers are refreshed after a new one).
  int leadsCreated = 0;

  /// Creates a CRM Lead for an unknown number (or returns the existing one - never duplicates).
  Future<Party> createLead({required String phone, required String name, GooglePlace? google}) async {
    leadsCreated++;
    final data = Map<String, dynamic>.from(await api.post('customers.create_lead', {
      'phone': phone,
      'name': name,
      'address': google?.address,
      'maps_url': google?.mapsUrl,
      'place_id': google?.placeId,
    }) as Map);
    return Party.fromJson(Map<String, dynamic>.from(data['party'] as Map));
  }

  /// A business shared from Google Search / Maps -> phone number, name, ERP party.
  Future<SharedPlace> resolveShared(String text) async =>
      SharedPlace.fromJson(Map<String, dynamic>.from(await api.post('customers.resolve_shared', {'text': text}) as Map));

  /// Phone numbers of visible customers / leads / deals, for the caller pop-up.
  Future<List<Map<String, dynamic>>> phoneDirectory() async {
    final data = Map<String, dynamic>.from(await api.get('customers.phone_directory') as Map);
    return ((data['items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// Work calls from the phone's call history -> ERPNext call log (Calling Activity report).
  /// Editable fields of a customer / lead / deal (decided by the server).
  Future<List<EditField>> editForm(String doctype, String name) async {
    final data = Map<String, dynamic>.from(await api.get('customers.edit_form', {'doctype': doctype, 'name': name}) as Map);
    return ((data['fields'] as List?) ?? const []).map((e) => EditField.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  /// A Google Business / Maps link -> {name, phone, address, address_parts, maps_url, place_id}.
  Future<Map<String, dynamic>> googleLink(String url) async =>
      Map<String, dynamic>.from(await api.post('customers.google_link', {'url': url}) as Map);

  Future<void> updateParty(String doctype, String name, Map<String, dynamic> values) =>
      api.post('customers.update_party', {'doctype': doctype, 'name': name, 'values': jsonEncode(values)});

  Future<Map<String, dynamic>> syncCalls(List<Map<String, dynamic>> calls) async =>
      Map<String, dynamic>.from(await api.post('calls.sync', {'calls': calls}) as Map);

  /// Automatic WhatsApp messages for this party since [since]: {enabled, items: [{status, title, error}]}.
  Future<Map<String, dynamic>> whatsappStatus(String doctype, String name, DateTime since) async =>
      Map<String, dynamic>.from(await api.get('calls.whatsapp_status', {
        'doctype': doctype,
        'name': name,
        'since': since.toUtc().toIso8601String(),
      }) as Map);

  // ------------------------------------------------------------ notes

  Future<List<Note>> partyNotes(String doctype, String name) async {
    final data = Map<String, dynamic>.from(await api.get('notes.get_list', {'doctype': doctype, 'name': name}) as Map);
    return ((data['items'] as List?) ?? const [])
        .map((e) => Note.fromJson(Map<String, dynamic>.from(e as Map), partyDoctype: doctype))
        .toList();
  }

  Future<Note> addPartyNote(String doctype, String name, String text) async => Note.fromJson(
      Map<String, dynamic>.from(await api.post('notes.add', {'doctype': doctype, 'name': name, 'text': text}) as Map));

  Future<Note> updatePartyNote(String id, String text) async =>
      Note.fromJson(Map<String, dynamic>.from(await api.post('notes.update', {'id': id, 'text': text}) as Map));

  Future<void> deletePartyNote(String id) => api.post('notes.delete', {'id': id});

  // ------------------------------------------------------------ call recordings

  Future<PageResult<CallRecording>> recordings({String? partyDoctype, String? party, String? cursor}) async {
    final data = Map<String, dynamic>.from(await api.get('recordings.get_list', {
      'party_doctype': partyDoctype,
      'party': party,
      'cursor': cursor,
      'page_size': 30,
    }) as Map);
    return PageResult(
      ((data['items'] as List?) ?? const []).map((e) => CallRecording.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      data['next_cursor']?.toString(),
    );
  }

  Future<CallRecording> uploadRecording(Map<String, dynamic> fields, String filePath) async {
    final data = await api.upload('recordings.upload', fields, filePath);
    return CallRecording.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<void> deleteRecording(String id) => api.post('recordings.delete', {'name': id});

  /// Downloads (once) to the cache and returns the local file path for playback.
  Future<String> recordingFile(CallRecording r) async {
    final path = '${Directory.systemTemp.path}/hm-rec-${r.id}.${r.ext ?? 'm4a'}';
    final f = File(path);
    if (await f.exists() && await f.length() > 0) return path;
    await api.downloadTo('recordings.download', {'name': r.id}, path);
    return path;
  }

  // ------------------------------------------------------------ notifications

  Future<List<AppNotice>> notifications() async {
    final data = await fetch('notices', 'devices.get_notification_history', {'page_size': 50});
    return (((data as Map)['items'] as List?) ?? const [])
        .map((e) => AppNotice.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> preferences() async =>
      Map<String, dynamic>.from(await api.get('devices.get_notification_preferences') as Map);

  Future<void> savePreferences(Map<String, dynamic> prefs) => api.post('devices.update_notification_preferences', prefs);

  /// Local time with offset, e.g. 2026-10-13T10:30:00+05:30 (never ambiguous for the server).
  static String _iso(DateTime d) {
    final local = d.toLocal();
    final off = local.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final h = off.inHours.abs().toString().padLeft(2, '0');
    final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '${DateFormat("yyyy-MM-dd'T'HH:mm:ss").format(local)}$sign$h:$m';
  }

  static String iso(DateTime d) => _iso(d);

  // ------------------------------------------------------------ WhatsApp chats

  Future<PageResult<WaChat>> waChats({String? query, bool unreadOnly = false, String? cursor}) async {
    final data = Map<String, dynamic>.from(await api.get('whatsapp.chats', {
      'query': query,
      'unread': unreadOnly ? 1 : null,
      'cursor': cursor,
      'page_size': 30,
    }) as Map);
    final items = ((data['items'] as List?) ?? const []).map((e) => WaChat.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    if (query == null && !unreadOnly && cursor == null) await cache.write('wa:chats', data);
    return PageResult(items, str(data['next_cursor']));
  }

  List<WaChat>? cachedWaChats() {
    final c = cache.read('wa:chats');
    if (c == null) return null;
    final items = ((c.data as Map?)?['items'] as List?) ?? const [];
    return items.map((e) => WaChat.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<int> waUnreadChats() async {
    final data = Map<String, dynamic>.from(await api.get('whatsapp.unread_count') as Map);
    return (data['chats'] as num?)?.toInt() ?? 0;
  }

  Future<WaThread> waMessages(String phone, {DateTime? before}) async {
    final data = await api.get('whatsapp.messages', {
      'phone': phone,
      'before': before?.toUtc().toIso8601String(),
    });
    return WaThread.fromJson(Map<String, dynamic>.from(data as Map));
  }

  Future<void> waMarkRead(String phone) => api.post('whatsapp.mark_read', {'phone': phone});

  (WaMessage, WaChat) _sent(dynamic data) {
    final m = Map<String, dynamic>.from(data as Map);
    return (
      WaMessage.fromJson(Map<String, dynamic>.from(m['message'] as Map)),
      WaChat.fromJson(Map<String, dynamic>.from(m['chat'] as Map)),
    );
  }

  Future<(WaMessage, WaChat)> waSendText(String phone, String text, {String? replyTo}) async =>
      _sent(await api.post('whatsapp.send_text', {'phone': phone, 'text': text, 'reply_to': replyTo}));

  Future<(WaMessage, WaChat)> waSendMedia(String phone, String path, {String? caption, String? replyTo}) async =>
      _sent(await api.upload('whatsapp.send_media', {'phone': phone, 'caption': caption, 'reply_to': replyTo}, path));

  Future<List<WaTemplate>> waTemplates(String? phone) async {
    final data = Map<String, dynamic>.from(await api.get('whatsapp.templates', {'phone': phone}) as Map);
    return ((data['items'] as List?) ?? const []).map((e) => WaTemplate.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<(WaMessage, WaChat)> waSendTemplate(String phone, String template, List<String> params, {String? picturePath}) async {
    final fields = {'phone': phone, 'template': template, 'params': jsonEncode(params)};
    if (picturePath != null) return _sent(await api.upload('whatsapp.send_template', fields, picturePath));
    return _sent(await api.post('whatsapp.send_template', fields));
  }

  /// Downloads (once) a message's photo / voice / file and returns the local path.
  Future<String> waMediaFile(WaMessage m) async {
    final ext = (m.media?.ext ?? 'bin').replaceAll(RegExp(r'[^a-z0-9]'), '');
    final path = '${Directory.systemTemp.path}/hm-wa-${m.id}.$ext';
    final f = File(path);
    if (await f.exists() && await f.length() > 0) return path;
    await api.downloadTo('whatsapp.media', {'message': m.id}, path, what: 'file');
    return path;
  }

  // ------------------------------------------------------------ calls list

  Future<CallsPage> calls({String scope = 'mine', String filter = 'all', String? query, String? cursor, String? person}) async {
    final key = 'calls:$scope:$filter${person == null ? '' : ':$person'}';
    final params = {'scope': scope, 'filter': filter, 'query': query, 'cursor': cursor, 'page_size': 40, 'person': person};
    final plain = (query == null || query.isEmpty) && cursor == null;
    final data = plain ? await fetch(key, 'calls.list_calls', params) : await api.get('calls.list_calls', params);
    return CallsPage.fromJson(Map<String, dynamic>.from(data as Map));
  }

  CallsPage? cachedCalls(String scope, String filter, [String? person]) {
    final c = cache.read('calls:$scope:$filter${person == null ? '' : ':$person'}');
    return c == null ? null : CallsPage.fromJson(Map<String, dynamic>.from(c.data as Map));
  }

  /// Managers: the people whose calls can be looked at one by one, with calls made today.
  Future<List<({String id, String name, int today})>> teamCallers() async {
    final d = await api.get('calls.team_callers');
    return (((d as Map)['items'] as List?) ?? const [])
        .map((e) => (
              id: (e as Map)['id'].toString(),
              name: e['name']?.toString() ?? e['id'].toString(),
              today: (e['calls_today'] as num?)?.toInt() ?? 0,
            ))
        .toList();
  }

  Future<String> callRecordingFile(String id, String? ext) async {
    final path = '${Directory.systemTemp.path}/hm-rec-$id.${ext ?? 'm4a'}';
    final f = File(path);
    if (await f.exists() && await f.length() > 0) return path;
    await api.downloadTo('recordings.download', {'name': id}, path);
    return path;
  }

  // ------------------------------------------------------------ development tasks

  Future<DevPage> devTasks({String scope = 'mine', String filter = 'open', String? cursor, String kind = 'dev', String? team}) async {
    final params = {'scope': scope, 'filter': filter, 'cursor': cursor, 'page_size': 30, 'kind': kind, 'team': team};
    final key = 'dev:$kind:$scope:$filter:${team ?? ''}';
    final data = Map<String, dynamic>.from(
        (cursor == null ? await fetch(key, 'development.list_tasks', params) : await api.get('development.list_tasks', params)) as Map);
    final counts = Map<String, dynamic>.from((data['counts'] as Map?) ?? const {});
    return DevPage(
      ((data['items'] as List?) ?? const []).map((e) => DevTask.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      data['next_cursor']?.toString(),
      (counts['open'] as num?)?.toInt() ?? 0,
      (counts['late'] as num?)?.toInt() ?? 0,
      teams: ((data['teams'] as List?) ?? const []).map((e) => e.toString()).toList(),
    );
  }

  Future<DevTask> devTask(String id, {String kind = 'dev'}) async =>
      DevTask.fromJson(Map<String, dynamic>.from(await api.get('development.get_task', {'task_id': id, 'kind': kind}) as Map));

  /// People who can get this kind of work, and (team tasks) the teams.
  Future<(List<Map<String, String>>, List<String>)> developers({String kind = 'dev'}) async {
    final data = Map<String, dynamic>.from(await api.get('development.developers', {'kind': kind}) as Map);
    final people = ((data['items'] as List?) ?? const [])
        .map((e) => {'id': (e as Map)['id'].toString(), 'name': e['name'].toString()})
        .toList();
    return (people, ((data['teams'] as List?) ?? const []).map((e) => e.toString()).toList());
  }

  Future<DevTask> devCreate(Map<String, dynamic> values, {String kind = 'dev'}) async =>
      DevTask.fromJson(Map<String, dynamic>.from(await api.post('development.create_task', {...values, 'kind': kind}) as Map));

  Future<DevTask> devUpdate(String id, Map<String, dynamic> values, {String kind = 'dev'}) async => DevTask.fromJson(
      Map<String, dynamic>.from(await api.post('development.update_task', {'task_id': id, ...values, 'kind': kind}) as Map));

  // ------------------------------------------------------------ files & voice notes

  Future<List<Attachment>> attachments(String doctype, String name) async =>
      attachmentsFrom((await api.get('attachments.list_files', {'doctype': doctype, 'name': name}) as Map)['items']);

  Future<Attachment> uploadAttachment(String doctype, String name, String path, {bool voice = false}) async =>
      Attachment.fromJson(Map<String, dynamic>.from(
          await api.upload('attachments.upload', {'doctype': doctype, 'name': name, if (voice) 'voice': 1}, path) as Map));

  Future<void> deleteAttachment(String id) => api.post('attachments.delete_file', {'file_id': id});

  Future<String> attachmentFile(Attachment a) async {
    final path = '${Directory.systemTemp.path}/hm-att-${a.id}.${a.ext.replaceAll(RegExp(r'[^a-z0-9]'), '')}';
    final f = File(path);
    if (await f.exists() && await f.length() > 0) return path;
    await api.downloadTo(
        'attachments.file',
        {'file_id': a.id, if (a.viaDoctype != null) 'party_doctype': a.viaDoctype, if (a.viaName != null) 'party_name': a.viaName},
        path,
        what: 'file');
    return path;
  }

  /// Every voice note / file about a customer, section by section (Customer, Meetings, ...).
  Future<List<(String, List<Attachment>)>> customerFiles(String doctype, String name) async {
    final d = Map<String, dynamic>.from(await api.get('attachments.customer_files', {'doctype': doctype, 'name': name}) as Map);
    return [
      for (final s in (d['sections'] as List? ?? const []).cast<Map>())
        (s['title'].toString(), attachmentsFrom(s['items']).map((a) => a.via(doctype, name)).toList()),
    ];
  }

  // ------------------------------------------------------------ app suggestions

  Future<PageResult<Suggestion>> suggestions({String filter = 'open', String sort = 'top', String? cursor}) async {
    final data = Map<String, dynamic>.from(await api.get('feedback.list_feedback', {'filter': filter, 'sort': sort, 'cursor': cursor, 'page_size': 30}) as Map);
    return PageResult(
      ((data['items'] as List?) ?? const []).map((e) => Suggestion.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      data['next_cursor']?.toString(),
    );
  }

  Future<Suggestion> suggestion(String id) async =>
      Suggestion.fromJson(Map<String, dynamic>.from(await api.get('feedback.get_feedback', {'feedback_id': id}) as Map));

  Future<Suggestion> createSuggestion(Map<String, dynamic> values) async =>
      Suggestion.fromJson(Map<String, dynamic>.from(await api.post('feedback.create_feedback', values) as Map));

  Future<Suggestion> voteSuggestion(String id) async =>
      Suggestion.fromJson(Map<String, dynamic>.from(await api.post('feedback.vote', {'feedback_id': id}) as Map));

  Future<Suggestion> updateSuggestion(String id, Map<String, dynamic> values) async =>
      Suggestion.fromJson(Map<String, dynamic>.from(await api.post('feedback.update_feedback', {'feedback_id': id, ...values}) as Map));

  // ------------------------------------------------------------ concerns

  Future<Map<String, dynamic>> concernOptions() async => Map<String, dynamic>.from(await api.get('concerns.options') as Map);

  Future<PageResult<Concern>> concerns({String scope = 'mine', String? cursor}) async {
    final data = Map<String, dynamic>.from(await api.get('concerns.list_concerns', {'scope': scope, 'cursor': cursor, 'page_size': 30}) as Map);
    return PageResult(
      ((data['items'] as List?) ?? const []).map((e) => Concern.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      data['next_cursor']?.toString(),
    );
  }

  Future<Concern> concern(String id) async =>
      Concern.fromJson(Map<String, dynamic>.from(await api.get('concerns.get_concern', {'concern_id': id}) as Map));

  Future<Concern> createConcern(Map<String, dynamic> values) async =>
      Concern.fromJson(Map<String, dynamic>.from(await api.post('concerns.create_concern', values) as Map));

  Future<Concern> respondConcern(String id, {String? response, String? status}) async => Concern.fromJson(
      Map<String, dynamic>.from(await api.post('concerns.respond', {'concern_id': id, 'response': response, 'status': status}) as Map));

  Future<Concern> addToConcern(String id, String text) async =>
      Concern.fromJson(Map<String, dynamic>.from(await api.post('concerns.add_detail', {'concern_id': id, 'text': text}) as Map));

  // ------------------------------------------------------------ call targets

  Future<TargetProgress?> myTarget() async {
    final data = Map<String, dynamic>.from(await fetch('target:mine', 'targets.my_target', const {}) as Map);
    return TargetProgress.fromJson(data['target']);
  }

  TargetProgress? cachedTarget() {
    final c = cache.read('target:mine');
    return c == null ? null : TargetProgress.fromJson((c.data as Map)['target']);
  }

  Future<List<CallerTarget>> callerTargets() async {
    final data = Map<String, dynamic>.from(await api.get('targets.list_targets') as Map);
    return ((data['items'] as List?) ?? const []).map((e) => CallerTarget.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  Future<void> saveCallerTarget(Map<String, dynamic> values) => api.post('targets.save_target', values);

  // ------------------------------------------------------------ daily report

  Future<DailyReport> dailyReport(DateTime day, {String? user}) async => DailyReport.fromJson(
      Map<String, dynamic>.from(await api.get('reports.get_report', {'date': ymd(day), 'user': user}) as Map));

  /// Save (or submit) my written report for the day.
  Future<WorkReport> saveWorkReport(DateTime day, {required String workDone, required List<WorkSite> sites, bool submit = false}) async =>
      WorkReport.fromJson(Map<String, dynamic>.from(await api.post('reports.save_work_report', {
        'date': ymd(day),
        'work_done': workDone,
        'sites': jsonEncode(sites.map((s) => s.toJson()).toList()),
        'submit': submit ? 1 : 0,
      }) as Map));

  /// Site names used before, for suggestions.
  Future<List<String>> reportSiteNames() async {
    final d = await api.get('reports.site_names');
    return (((d as Map)['items'] as List?) ?? const []).map((e) => e.toString()).toList();
  }

  Future<List<DailyReport>> teamReport(DateTime day) async {
    final data = Map<String, dynamic>.from(await api.get('reports.team_report', {'date': ymd(day)}) as Map);
    return ((data['items'] as List?) ?? const []).map((e) => DailyReport.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }
}
