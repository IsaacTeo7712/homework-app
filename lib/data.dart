// All the app's data: your own items, Teams items, ticks, removed items,
// confirmed dates and reminder choices. Stored in your Supabase account
// (so phone and laptop stay in sync) and cached on the device for offline use.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'models.dart';
import 'reminders.dart';

const supabaseUrl = 'https://rpgsbsxfhsahouhfbgte.supabase.co';
// Publishable key: safe to ship in the app. Row-level security limits each account to its own rows.
const supabaseKey = 'sb_publishable_-lEimAgSkSjAS2FINMBtTw_2q_9BDvN';
const webAppUrl = 'https://isaacteo7712.github.io/homework-app/';

SupabaseClient get db => Supabase.instance.client;

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July',
  'August', 'September', 'October', 'November', 'December'
];
const _weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

String monthName(int m) => _months[m - 1];
String weekdayName(DateTime d) => _weekdays[d.weekday - 1];
String fmtDay(DateTime d) => '${weekdayName(d).substring(0, 3)} ${d.day} ${monthName(d.month).substring(0, 3)}';
String longDay(DateTime d) => '${weekdayName(d)}, ${d.day} ${monthName(d.month)}';

String fmtTime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'am' : 'pm'}';
}

String kindLabel(String k) => k == 'test' ? 'Test' : (k == 'event' ? 'Activity' : 'Homework');

/// The moment something is due. With no time given, the end of that day.
DateTime dueMoment(Item it) =>
    it.hasTime ? it.start : DateTime(it.start.year, it.start.month, it.start.day, 23, 59);

String whenText(Item it) {
  if (!it.isDue && dayDiff(it.end, it.start) > 0) return '${fmtDay(it.start)} – ${fmtDay(it.end)}';
  return it.hasTime ? '${fmtDay(it.start)}, ${fmtTime(it.start)}' : fmtDay(it.start);
}

String timeLeftLabel(Duration left) {
  if (left.isNegative) {
    final late = -left;
    if (late.inHours < 24) return '${late.inHours < 1 ? 1 : late.inHours} hr overdue';
    final days = late.inHours ~/ 24;
    return days == 1 ? '1 day overdue' : '$days days overdue';
  }
  if (left.inMinutes < 60) return '${left.inMinutes} min left';
  if (left.inHours < 24) return '${left.inHours} hr left';
  final days = left.inHours ~/ 24;
  final hrs = left.inHours - days * 24;
  return '$days ${days == 1 ? 'day' : 'days'}${hrs > 0 ? ' $hrs hr' : ''} left';
}

class ReminderSlot {
  const ReminderSlot(this.key, this.label, this.when);
  final String key;
  final String label;
  final DateTime when;
}

const defaultReminders = ['before', 'morning'];

List<ReminderSlot> reminderSlots(Item it) {
  final d = it.start;
  final due = it.isDue ? dueMoment(it) : it.start;
  final list = [
    ReminderSlot('start', 'Nudge to start', DateTime(d.year, d.month, d.day - 2, 16)),
    ReminderSlot('before', 'Day before', DateTime(d.year, d.month, d.day - 1, 19)),
    ReminderSlot('morning', 'Morning of', DateTime(d.year, d.month, d.day, 7)),
  ];
  return list.where((s) => s.when.isBefore(due)).toList();
}

class AppData extends ChangeNotifier {
  SharedPreferences? _p;
  List<Item> mine = [];
  List<Item> teams = [];
  List<Item> groupItems = []; // meetups from your groups
  Set<String> done = {};
  Set<String> hidden = {}; // Teams items you removed
  Set<String> confirmed = {}; // Teams items whose unclear date you said is right
  Map<String, List<String>> reminderChoices = {};
  DateTime? syncedAt;
  bool syncing = false;
  String? error;
  int _localStamp = 0; // when this device last changed your data (ms since epoch)

  String? get email => db.auth.currentUser?.email;

  List<Item> _decodeList(dynamic list, {bool fromTeams = false}) {
    if (list is! List) return [];
    return list
        .whereType<Map>()
        .map((m) => Item.fromJson(Map<String, dynamic>.from(m), fromTeams: fromTeams))
        .whereType<Item>()
        .toList();
  }

  Map<String, dynamic> _stateJson() => {
        'mine': mine.map((e) => e.toJson()).toList(),
        'done': done.toList(),
        'hidden': hidden.toList(),
        'confirmed': confirmed.toList(),
        'reminders': reminderChoices,
        'stamp': _localStamp,
      };

  void _applyState(Map<String, dynamic> s) {
    mine = _decodeList(s['mine']);
    done = ((s['done'] as List?) ?? []).map((e) => e.toString()).toSet();
    hidden = ((s['hidden'] as List?) ?? []).map((e) => e.toString()).toSet();
    confirmed = ((s['confirmed'] as List?) ?? []).map((e) => e.toString()).toSet();
    final r = s['reminders'];
    reminderChoices = r is Map
        ? r.map((k, v) => MapEntry(k.toString(), ((v as List?) ?? []).map((e) => e.toString()).toList()))
        : {};
    _localStamp = (s['stamp'] is int) ? s['stamp'] as int : 0;
  }

  Future<void> load() async {
    await Reminders.init();
    final p = await SharedPreferences.getInstance();
    _p = p;
    try {
      final raw = p.getString('state');
      if (raw != null) _applyState(jsonDecode(raw) as Map<String, dynamic>);
      final t = p.getString('teamsCache');
      if (t != null) teams = _decodeList(jsonDecode(t), fromTeams: true);
    } catch (_) {}
    final at = p.getInt('syncedAt');
    if (at != null) syncedAt = DateTime.fromMillisecondsSinceEpoch(at);
    _changed(push: false);
    await sync();
  }

  /// Gets Teams deadlines and your saved data from your account.
  Future<void> sync() async {
    final user = db.auth.currentUser;
    if (user == null || syncing) return;
    syncing = true;
    error = null;
    notifyListeners();
    try {
      final rows = await db.from('teams_items').select('data');
      final list = (rows as List).map((r) => (r as Map)['data']).toList();
      teams = _decodeList(list, fromTeams: true);
      await _p?.setString('teamsCache', jsonEncode(list));

      try {
        final g = await db.from('group_events').select('id,title,day,time,groups(name)');
        groupItems = _decodeList((g as List).map((r) {
          final m = Map<String, dynamic>.from(r as Map);
          final grp = m['groups'];
          return {
            'id': 'grp-${m['id']}',
            'kind': 'event',
            'title': m['title'],
            'subject': grp is Map ? (grp['name'] ?? 'Group') : 'Group',
            'start': m['day'],
            'time': m['time'] ?? '',
            'note': 'Group meetup',
          };
        }).toList());
      } catch (_) {}

      final row = await db.from('user_state').select('state').maybeSingle();
      final server = row == null ? null : Map<String, dynamic>.from(row['state'] as Map);
      final serverStamp = (server?['stamp'] is int) ? server!['stamp'] as int : 0;
      if (server != null && serverStamp > _localStamp) {
        _applyState(server); // another device changed something more recently
        await _p?.setString('state', jsonEncode(_stateJson()));
      } else if (_localStamp > serverStamp) {
        await _push();
      }
      syncedAt = DateTime.now();
      await _p?.setInt('syncedAt', syncedAt!.millisecondsSinceEpoch);
    } catch (_) {
      error = "Couldn't reach your account. Showing what's saved on this device.";
    }
    syncing = false;
    _changed(push: false);
  }

  Future<void> _push() async {
    final user = db.auth.currentUser;
    if (user == null) return;
    try {
      await db.from('user_state').upsert({
        'user_id': user.id,
        'state': _stateJson(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (_) {
      error = "Couldn't save to your account. It's saved on this device and will sync later.";
      notifyListeners();
    }
  }

  /// Wipes this device's copy when you sign out, so the next person doesn't see your homework.
  Future<void> clearLocal() async {
    mine = [];
    teams = [];
    groupItems = [];
    done = {};
    hidden = {};
    confirmed = {};
    reminderChoices = {};
    syncedAt = null;
    _localStamp = 0;
    await _p?.remove('state');
    await _p?.remove('teamsCache');
    await _p?.remove('syncedAt');
    _changed(push: false);
  }

  /// Called every minute so the time-left bars stay current.
  void tick() => notifyListeners();

  List<Item> get all {
    final list = [
      ...teams.where((t) => !hidden.contains(t.id)),
      ...groupItems.where((t) => !hidden.contains(t.id)),
      ...mine,
    ];
    list.sort((a, b) => a.start.compareTo(b.start));
    return list;
  }

  bool isDone(Item it) => done.contains(it.id);
  bool needsCheck(Item it) => it.fromTeams && it.unsure && !confirmed.contains(it.id);

  bool isPast(Item it) {
    final today = DateTime.now();
    return it.isDue ? false : dayDiff(it.end, today) < 0;
  }

  List<Item> get removedTeams {
    final today = DateTime.now();
    return teams
        .where((t) => hidden.contains(t.id) && dayDiff(t.end, today) >= 0)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
  }

  List<Item> get foundTeams {
    final today = DateTime.now();
    final list = teams.where((t) => !hidden.contains(t.id) && dayDiff(t.end, today) >= 0).toList();
    list.sort((a, b) {
      final ca = needsCheck(a) ? 0 : 1;
      final cb = needsCheck(b) ? 0 : 1;
      if (ca != cb) return ca - cb;
      return a.start.compareTo(b.start);
    });
    return list;
  }

  int get checkCount => foundTeams.where(needsCheck).length;

  Future<void> toggleDone(Item it) async {
    if (!done.remove(it.id)) done.add(it.id);
    _changed();
  }

  Future<void> remove(Item it) async {
    if (it.fromTeams || it.id.startsWith('grp-')) {
      hidden.add(it.id);
    } else {
      mine.removeWhere((m) => m.id == it.id);
    }
    done.remove(it.id);
    _changed();
  }

  Future<void> restore(Item it) async {
    hidden.remove(it.id);
    _changed();
  }

  Future<void> confirm(Item it) async {
    confirmed.add(it.id);
    _changed();
  }

  /// Saves the editor's result. Editing a Teams item keeps your version and hides the original.
  Future<void> upsert(Item? existing, Item result) async {
    if (existing != null && (existing.fromTeams || existing.id.startsWith('grp-'))) {
      hidden.add(existing.id);
      if (done.remove(existing.id)) done.add(result.id);
      final r = reminderChoices.remove(existing.id);
      if (r != null) reminderChoices[result.id] = r;
    }
    mine.removeWhere((m) => m.id == result.id);
    mine.add(result);
    _changed();
  }

  List<String> remindersFor(Item it) => reminderChoices[it.id] ?? defaultReminders;

  Future<void> setReminder(Item it, String key, bool on) async {
    final list = [...remindersFor(it)];
    list.remove(key);
    if (on) list.add(key);
    reminderChoices[it.id] = list;
    _changed();
  }

  /// Saves on this device and to your account (unless [push] is false), then reschedules alerts.
  void _changed({bool push = true}) {
    if (push) {
      _localStamp = DateTime.now().millisecondsSinceEpoch;
      _p?.setString('state', jsonEncode(_stateJson()));
      _push();
    }
    notifyListeners();
    _scheduleReminders();
  }

  void _scheduleReminders() {
    if (!Reminders.supported) return;
    final now = DateTime.now();
    final out = <PlannedReminder>[];
    var id = 1;
    for (final it in all) {
      if (done.contains(it.id)) continue;
      final on = remindersFor(it);
      for (final s in reminderSlots(it)) {
        if (!on.contains(s.key) || s.when.isBefore(now)) continue;
        final subject = it.subject.isNotEmpty ? '${it.subject} · ' : '';
        final body = it.isDue ? '${subject}Due ${whenText(it)}' : '$subject${whenText(it)}';
        out.add((id: id++, title: it.title, body: body, when: s.when));
      }
    }
    out.sort((a, b) => a.when.compareTo(b.when));
    Reminders.replaceAll(out);
  }
}
