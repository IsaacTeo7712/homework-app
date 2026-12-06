// Groups: share a calendar with classmates using a short code.
// Everyone marks the days they're busy (others see "busy", never why),
// so the group can see which days everyone is free and plan meetups.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'data.dart';
import 'models.dart';
import 'ui.dart';

String isoDay(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _errText(Object e) {
  if (e is PostgrestException && e.message.isNotEmpty && e.message.length < 80) return e.message;
  return 'Something went wrong. Check your connection and try again.';
}

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
}

String _defaultName() {
  final email = db.auth.currentUser?.email ?? '';
  final at = email.indexOf('@');
  return at > 0 ? email.substring(0, at) : '';
}

/// A small dialog with one text box per label. Returns the answers, or null if cancelled.
Future<List<String>?> askForm(
  BuildContext context,
  String title,
  List<String> labels,
  String action, {
  List<String> initial = const [],
  bool upperFirst = false,
}) {
  final ctrls = [
    for (var i = 0; i < labels.length; i++) TextEditingController(text: i < initial.length ? initial[i] : ''),
  ];
  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < labels.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                controller: ctrls[i],
                autofocus: i == 0,
                textCapitalization:
                    (upperFirst && i == 0) ? TextCapitalization.characters : TextCapitalization.sentences,
                decoration: InputDecoration(labelText: labels[i], border: const OutlineInputBorder()),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final v = ctrls.map((c) => c.text.trim()).toList();
            if (v.any((s) => s.isEmpty)) return;
            Navigator.pop(ctx, v);
          },
          child: Text(action),
        ),
      ],
    ),
  );
}

// ---------------------------------------------------------------- Groups list

class GroupsPage extends StatefulWidget {
  const GroupsPage({super.key, required this.data});
  final AppData data;

  @override
  State<GroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends State<GroupsPage> {
  List<Map<String, dynamic>> _groups = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await db.from('groups').select('id,name,code,group_members(count)').order('created_at');
      _groups = (rows as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
    } catch (_) {
      _error = "Couldn't load your groups.";
    }
    if (mounted) setState(() => _loading = false);
  }

  int _count(Map<String, dynamic> g) {
    final m = g['group_members'];
    if (m is List && m.isNotEmpty && m.first is Map) return ((m.first as Map)['count'] as num?)?.toInt() ?? 0;
    return 0;
  }

  Future<void> _create() async {
    final v = await askForm(
      context,
      'New group',
      ['Group name (e.g. History project)', 'Your name in the group'],
      'Create',
      initial: ['', _defaultName()],
    );
    if (v == null) return;
    try {
      final res = await db.rpc('create_group', params: {'p_name': v[0], 'p_display': v[1]});
      final code = (res as Map)['code'].toString();
      await _load();
      widget.data.sync();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Group created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Send this code to your group. They tap Join with code and type it in.'),
              const SizedBox(height: 14),
              SelectableText(code,
                  style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: 4, color: cAccent)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: code));
                Navigator.pop(ctx);
              },
              child: const Text('Copy code'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
    } catch (e) {
      if (mounted) _snack(context, _errText(e));
    }
  }

  Future<void> _join() async {
    final v = await askForm(
      context,
      'Join a group',
      ['Group code (6 letters)', 'Your name in the group'],
      'Join',
      initial: ['', _defaultName()],
      upperFirst: true,
    );
    if (v == null) return;
    try {
      await db.rpc('join_group', params: {'p_code': v[0], 'p_display': v[1]});
      await _load();
      widget.data.sync();
      if (mounted) _snack(context, 'You joined the group.');
    } catch (e) {
      if (mounted) _snack(context, _errText(e));
    }
  }

  Future<void> _open(Map<String, dynamic> g) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => GroupPage(
        data: widget.data,
        groupId: g['id'].toString(),
        name: g['name'].toString(),
        code: g['code'].toString(),
      ),
    ));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const PageHeader(
              title: 'Groups',
              subtitle:
                  'Share a calendar with classmates for group work. Mark days you\'re busy and see when everyone is free.',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46), backgroundColor: cAccent),
                      onPressed: _create,
                      icon: const Icon(Icons.add),
                      label: const Text('New group'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                      onPressed: _join,
                      icon: const Icon(Icons.vpn_key_outlined),
                      label: const Text('Join with code'),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null) ErrorNote(text: _error!, onRetry: _load),
            if (_loading && _groups.isEmpty)
              const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator()))
            else if (_groups.isEmpty && _error == null)
              const EmptyNote(
                text: 'No groups yet. Make one for your project and send the code to your groupmates.',
              ),
            ..._groups.map((g) {
              final n = _count(g);
              return CardShell(
                onTap: () => _open(g),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: cAccentSoft, borderRadius: BorderRadius.circular(12)),
                      child: const Icon(Icons.groups, color: cAccent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(g['name'].toString(),
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: cInk)),
                          const SizedBox(height: 2),
                          Text('$n ${n == 1 ? 'member' : 'members'} · Code ${g['code']}',
                              style: const TextStyle(fontSize: 13, color: cMuted)),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: cMuted),
                  ],
                ),
              );
            }),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- One group

class GroupPage extends StatefulWidget {
  const GroupPage({
    super.key,
    required this.data,
    required this.groupId,
    required this.name,
    required this.code,
  });
  final AppData data;
  final String groupId;
  final String name;
  final String code;

  @override
  State<GroupPage> createState() => _GroupPageState();
}

class _GroupPageState extends State<GroupPage> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _selected = dayOnly(DateTime.now());
  List<Map<String, dynamic>> _members = [];
  final Map<String, Set<String>> _busy = {}; // 'yyyy-mm-dd' -> user ids busy that day
  List<Map<String, dynamic>> _events = [];
  bool _loading = true;
  String? _error;

  String get _me => db.auth.currentUser?.id ?? '';
  List<String> get _ids => _members.map((m) => m['user_id'].toString()).toList();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final m = await db
          .from('group_members')
          .select('user_id,display_name')
          .eq('group_id', widget.groupId)
          .order('joined_at');
      _members = (m as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
      final from = isoDay(DateTime.now().subtract(const Duration(days: 62)));
      final to = isoDay(DateTime.now().add(const Duration(days: 400)));
      _busy.clear();
      if (_ids.isNotEmpty) {
        final b = await db.from('user_busy').select('user_id,day').inFilter('user_id', _ids).gte('day', from).lte('day', to);
        for (final r in (b as List)) {
          final row = r as Map;
          (_busy[row['day'].toString()] ??= <String>{}).add(row['user_id'].toString());
        }
      }
      final ev = await db
          .from('group_events')
          .select('id,title,day,time,created_by')
          .eq('group_id', widget.groupId)
          .gte('day', from)
          .order('day');
      _events = (ev as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
    } catch (_) {
      _error = "Couldn't load this group.";
    }
    if (mounted) setState(() => _loading = false);
  }

  String _nameOf(String id) {
    for (final m in _members) {
      if (m['user_id'].toString() == id) return id == _me ? 'You' : m['display_name'].toString();
    }
    return 'Someone';
  }

  List<String> _busyOn(DateTime day) {
    final set = _busy[isoDay(day)] ?? <String>{};
    return _ids.where(set.contains).toList();
  }

  List<Map<String, dynamic>> _eventsOn(DateTime day) =>
      _events.where((e) => e['day'].toString() == isoDay(day)).toList();

  Future<void> _toggleBusy(DateTime day) async {
    final k = isoDay(day);
    final set = _busy[k] ??= <String>{};
    final was = set.contains(_me);
    setState(() {
      if (was) {
        set.remove(_me);
      } else {
        set.add(_me);
      }
    });
    try {
      if (was) {
        await db.from('user_busy').delete().eq('user_id', _me).eq('day', k);
      } else {
        await db.from('user_busy').insert({'user_id': _me, 'day': k});
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (was) {
          set.add(_me);
        } else {
          set.remove(_me);
        }
      });
      _snack(context, _errText(e));
    }
  }

  Future<void> _addMeetup() async {
    final day = _selected;
    final v = await askForm(context, 'Meetup on ${fmtDay(day)}', ['What (e.g. Work on slides)'], 'Next');
    if (v == null || !mounted) return;
    final t = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 15, minute: 0),
      helpText: 'Pick a time (Cancel for no time)',
    );
    final time = t == null ? null : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    try {
      await db.from('group_events').insert({
        'group_id': widget.groupId,
        'title': v[0],
        'day': isoDay(day),
        'time': time,
        'created_by': _me,
      });
      await _load();
      widget.data.sync();
    } catch (e) {
      if (mounted) _snack(context, _errText(e));
    }
  }

  Future<void> _deleteMeetup(Map<String, dynamic> e) async {
    try {
      await db.from('group_events').delete().eq('id', e['id'].toString());
      await _load();
      widget.data.sync();
    } catch (err) {
      if (mounted) _snack(context, _errText(err));
    }
  }

  Future<void> _leave() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Leave ${widget.name}?'),
        content: const Text('You can rejoin later with the code.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await db.from('group_members').delete().eq('group_id', widget.groupId).eq('user_id', _me);
      widget.data.sync();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) _snack(context, _errText(e));
    }
  }

  void _pick(DateTime d) {
    setState(() {
      _selected = d;
      _month = DateTime(d.year, d.month);
    });
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final n = _members.length;
    final first = DateTime(_month.year, _month.month, 1);
    final daysIn = DateTime(_month.year, _month.month + 1, 0).day;
    final lead = first.weekday % 7; // Sunday first
    final cells = <Widget>[];
    for (var i = 0; i < lead; i++) {
      cells.add(const SizedBox.shrink());
    }
    for (var d = 1; d <= daysIn; d++) {
      final day = DateTime(_month.year, _month.month, d);
      final past = dayDiff(day, now) < 0;
      final busy = _busyOn(day).length;
      final free = n - busy;
      final sel = dayDiff(day, _selected) == 0;
      final hasEvent = _eventsOn(day).isNotEmpty;
      Color? bg;
      Color fg = cInk;
      if (!past && n > 0) {
        if (busy == 0) {
          bg = cGoodSoft;
          fg = cGood;
        } else if (free > 0) {
          bg = cWarnSoft;
          fg = cWarnInk;
        } else {
          bg = cTrack;
          fg = cMuted;
        }
      }
      if (past) fg = cDoneGrey;
      if (sel) {
        bg = cAccent;
        fg = Colors.white;
      }
      cells.add(Semantics(
        button: true,
        selected: sel,
        label: '${longDay(day)}, $free of $n free${hasEvent ? ', meetup planned' : ''}',
        child: ExcludeSemantics(
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _pick(day),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                  child: Text('$d', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
                ),
                const SizedBox(height: 3),
                SizedBox(height: 6, child: hasEvent ? const Dot(color: cActivity, square: true) : null),
              ],
            ),
          ),
        ),
      ));
    }

    // Next free days for everyone.
    final best = <DateTime>[];
    if (n > 0) {
      for (var i = 0; i < 30 && best.length < 5; i++) {
        final day = dayOnly(now).add(Duration(days: i));
        if (_busyOn(day).isEmpty) best.add(day);
      }
    }

    final busyIds = _busyOn(_selected);
    final iAmBusy = busyIds.contains(_me);
    final selPast = dayDiff(_selected, now) < 0;
    final selEvents = _eventsOn(_selected);
    final isThisYear = _month.year == now.year;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: cBg,
        surfaceTintColor: cBg,
        title: Text(widget.name),
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'copy') {
                Clipboard.setData(ClipboardData(text: widget.code));
                _snack(context, 'Code ${widget.code} copied');
              } else if (v == 'leave') {
                _leave();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'copy', child: Text('Copy group code')),
              PopupMenuItem(value: 'leave', child: Text('Leave group')),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Row(
                children: [
                  const Icon(Icons.vpn_key_outlined, size: 16, color: cMuted),
                  const SizedBox(width: 6),
                  Text('Code ', style: const TextStyle(fontSize: 14, color: cMuted)),
                  SelectableText(widget.code,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 2, color: cAccent)),
                  const Spacer(),
                  if (_loading) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ),
            ),
            if (_error != null) ErrorNote(text: _error!, onRetry: _load),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _members
                    .map((m) => Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text(m['user_id'].toString() == _me
                              ? '${m['display_name']} (you)'
                              : m['display_name'].toString()),
                        ))
                    .toList(),
              ),
            ),
            if (best.isNotEmpty) ...[
              const SectionLabel(text: 'Everyone free'),
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: best
                      .map((d) => Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ActionChip(
                              backgroundColor: cGoodSoft,
                              side: BorderSide.none,
                              label: Text(dayDiff(d, now) == 0 ? 'Today' : fmtDay(d),
                                  style: const TextStyle(color: cGood, fontWeight: FontWeight.w600)),
                              onPressed: () => _pick(d),
                            ),
                          ))
                      .toList(),
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      isThisYear ? monthName(_month.month) : '${monthName(_month.month)} ${_month.year}',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: cInk),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Previous month',
                    onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1)),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  IconButton(
                    tooltip: 'Next month',
                    onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1)),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.fromLTRB(8, 12, 8, 10),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
              child: Column(
                children: [
                  Row(
                    children: const ['S', 'M', 'T', 'W', 'T', 'F', 'S']
                        .map((d) => Expanded(
                              child: Center(
                                child: Text(d,
                                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: cMuted)),
                              ),
                            ))
                        .toList(),
                  ),
                  const SizedBox(height: 4),
                  GridView.count(
                    crossAxisCount: 7,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    childAspectRatio: 0.92,
                    children: cells,
                  ),
                  const SizedBox(height: 6),
                  const Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 14,
                    runSpacing: 4,
                    children: [
                      _Key(color: cGoodSoft, text: 'All free'),
                      _Key(color: cWarnSoft, text: 'Some busy'),
                      _Key(color: cTrack, text: 'All busy'),
                      _Key(color: cActivity, text: 'Meetup', small: true),
                    ],
                  ),
                ],
              ),
            ),
            SectionLabel(text: '${longDay(_selected)}${dayDiff(_selected, now) == 0 ? ' · Today' : ''}'),
            Container(
              margin: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    n == 0
                        ? 'No members yet.'
                        : busyIds.isEmpty
                            ? 'Everyone is free'
                            : busyIds.length == n
                                ? 'Everyone is busy'
                                : 'Busy: ${busyIds.map(_nameOf).join(', ')}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: busyIds.isEmpty ? cGood : cWarnInk,
                    ),
                  ),
                  if (busyIds.isNotEmpty && busyIds.length < n) ...[
                    const SizedBox(height: 2),
                    Text('${n - busyIds.length} of $n free', style: const TextStyle(fontSize: 13, color: cMuted)),
                  ],
                  if (!selPast) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: iAmBusy
                              ? FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                      minimumSize: const Size.fromHeight(44), backgroundColor: cUrgent),
                                  onPressed: () => _toggleBusy(_selected),
                                  icon: const Icon(Icons.event_busy, size: 18),
                                  label: const Text("Busy · undo"),
                                )
                              : OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                                  onPressed: () => _toggleBusy(_selected),
                                  icon: const Icon(Icons.event_available, size: 18),
                                  label: const Text('Mark me busy'),
                                ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(44), backgroundColor: cAccent),
                            onPressed: _addMeetup,
                            icon: const Icon(Icons.add, size: 18),
                            label: const Text('Meetup'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Your busy days are shared with all your groups. Others see that you\'re busy, never why.',
                      style: TextStyle(fontSize: 12, height: 1.35, color: cMuted),
                    ),
                  ],
                ],
              ),
            ),
            if (selEvents.isNotEmpty) ...[
              const SectionLabel(text: 'Meetups'),
              ...selEvents.map((e) {
                final time = (e['time'] ?? '').toString();
                return CardShell(
                  child: Row(
                    children: [
                      const Dot(color: cActivity, size: 10, square: true),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(e['title'].toString(),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: cInk)),
                            const SizedBox(height: 2),
                            Text(
                              '${time.isEmpty ? 'Any time' : time} · added by ${_nameOf(e['created_by'].toString())}',
                              style: const TextStyle(fontSize: 13, color: cMuted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Delete meetup',
                        onPressed: () => _deleteMeetup(e),
                        icon: const Icon(Icons.delete_outline, color: cMuted),
                      ),
                    ],
                  ),
                );
              }),
            ],
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.color, required this.text, this.small = false});
  final Color color;
  final String text;
  final bool small;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        small ? Dot(color: color, size: 8, square: true) : Dot(color: color, size: 12),
        const SizedBox(width: 5),
        Text(text, style: const TextStyle(fontSize: 12, color: cMuted)),
      ],
    );
  }
}
