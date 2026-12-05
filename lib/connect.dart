// "Connect Teams": shows your personal forwarding address and how to set up
// Power Automate so your Teams class posts reach the app.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data.dart';
import 'ui.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  String? _address;
  String? _setupNote;
  Map<String, dynamic>? _last;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final cfg = await db.from('app_config').select('value').eq('key', 'inbound_base').maybeSingle();
      final base = cfg?['value'] as String?;
      if (base == null || !base.contains('@')) {
        _setupNote = 'Teams connection is still being set up. Check back soon.';
      } else {
        final code = await db.rpc('get_my_inbox') as String;
        final parts = base.split('@');
        _address = '${parts[0]}+$code@${parts[1]}';
      }
      final rows = await db
          .from('inbound_log')
          .select('received_at, status, found')
          .order('received_at', ascending: false)
          .limit(1);
      _last = (rows as List).isEmpty ? null : Map<String, dynamic>.from(rows.first as Map);
    } catch (_) {
      _setupNote ??= "Couldn't load your address. Check your internet and try again.";
    }
    if (mounted) setState(() => _loading = false);
  }

  String _lastText() {
    if (_last == null) return 'Nothing received yet.';
    final at = DateTime.tryParse(_last!['received_at'].toString())?.toLocal();
    final when = at == null ? '' : '${fmtDay(at)}, ${fmtTime(at)}';
    final found = _last!['found'] as int? ?? 0;
    return 'Last Teams message received $when · ${found == 0 ? 'no deadlines in it' : '$found deadline${found == 1 ? '' : 's'} found'}';
  }

  @override
  Widget build(BuildContext context) {
    final address = _address;
    return Scaffold(
      appBar: AppBar(backgroundColor: cBg, surfaceTintColor: cBg, title: const Text('Connect Teams')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
                children: [
                  const Text(
                    'Forward your Teams class posts to your own private address. The app reads them in the cloud and adds the deadlines for you. Your computer doesn\'t need to stay on.',
                    style: TextStyle(fontSize: 15, height: 1.45, color: cBody),
                  ),
                  const SizedBox(height: 16),
                  if (_setupNote != null) EmptyNote(text: _setupNote!),
                  if (address != null) ...[
                    const Text('YOUR PRIVATE ADDRESS',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: cMuted)),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                      child: Row(
                        children: [
                          Expanded(
                            child: SelectableText(address,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: cInk)),
                          ),
                          IconButton(
                            tooltip: 'Copy address',
                            icon: const Icon(Icons.copy),
                            onPressed: () async {
                              await Clipboard.setData(ClipboardData(text: address));
                              if (context.mounted) {
                                ScaffoldMessenger.of(context)
                                    .showSnackBar(const SnackBar(content: Text('Address copied')));
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text('Keep it private: anything sent to it lands in your homework list.',
                        style: TextStyle(fontSize: 13, color: cMuted)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Dot(color: _last == null ? cActivity : cGood, size: 8),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_lastText(), style: const TextStyle(fontSize: 13, color: cInk))),
                      ],
                    ),
                  ],
                  const SizedBox(height: 24),
                  const Text('SET UP FORWARDING (ABOUT 15 MINUTES, ONCE)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: 0.6, color: cMuted)),
                  const SizedBox(height: 8),
                  ..._steps.asMap().entries.map((e) => _StepCard(n: e.key + 1, title: e.value.$1, body: e.value.$2)),
                  const SizedBox(height: 12),
                  const EmptyNote(
                    text:
                        'Only do this if your school allows forwarding your Teams messages. Your messages are stored in your account only, and are used just to find your deadlines.',
                  ),
                ],
              ),
            ),
    );
  }
}

const _steps = <(String, String)>[
  (
    'Open Power Automate',
    'On a computer, go to make.powerautomate.com and sign in with your school account.'
  ),
  (
    'Make a scheduled flow',
    'Click Create → Scheduled cloud flow. Name it "Homework app forwarding", set it to repeat every 1 hour, then click Create.'
  ),
  (
    'List your teams',
    'Click + under Recurrence, search "List joined teams" (Microsoft Teams) and add it.'
  ),
  (
    'Go through each team\'s channels',
    'Add "List channels" and set Team to the Team ID from the previous step. Power Automate wraps it in a "For each" automatically.'
  ),
  (
    'Get each channel\'s messages',
    'Inside that, add "Get messages in a channel" with the same Team and the Channel ID. Power Automate adds a second "For each".'
  ),
  (
    'Keep only the last hour',
    'Add "Filter array". From: the message list. Condition: createdDateTime is greater than the expression addHours(utcNow(), -1).'
  ),
  (
    'Email each new message to the app',
    'Add "Send an email (V2)" (Office 365 Outlook) on the filtered messages.\nTo: your private address above.\nSubject: [Teams] team name / channel name.\nBody: From: sender name, then the message content, then "Posted at (UTC):" and createdDateTime, then "Card data:" and the expression string(item()?[\'attachments\']).'
  ),
  (
    'Save and test',
    'Click Save, then Test → Manually. Post a test message in a class channel (or wait for a teacher\'s post), then pull down on this page to see "Last Teams message received".'
  ),
];

class _StepCard extends StatelessWidget {
  const _StepCard({required this.n, required this.title, required this.body});
  final int n;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: cAccentSoft, shape: BoxShape.circle),
            child: Text('$n', style: const TextStyle(fontWeight: FontWeight.w700, color: cAccentDark)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: cInk)),
                const SizedBox(height: 4),
                Text(body, style: const TextStyle(fontSize: 14, height: 1.45, color: cBody)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
