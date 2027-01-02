import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'i18n.dart';

import 'api.dart';
import 'main.dart' show toast;
import 'more.dart' show Panel, TvDevice, confirm;
import 'users.dart' show UsersApi;

const _card = Color(0xFF1B1113);
const _line = Color(0xFF3A2A2D);
const _muted = Color(0xFFB9A9AC);
const _green = Color(0xFF22C55E);
const _amber = Color(0xFFF5B400);
const _red = Color(0xFFE3262F);

/// Today's work: licences ending today or tomorrow, and the ones that ended in the last 3 days.
class TodayPage extends StatefulWidget {
  const TodayPage({super.key});
  @override
  State<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends State<TodayPage> {
  List<TvDevice>? _soon, _ended;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await Panel.devices(filter: 'expiring', days: 3);
      final e = await Panel.devices(filter: 'expired');
      if (!mounted) return;
      setState(() {
        _soon = s.where((d) => d.plan != 'lifetime').toList()..sort((a, b) => a.daysLeft.compareTo(b.daysLeft));
        _ended = e.where((d) => d.daysLeft >= -3 && d.plan != 'lifetime').toList();
        _error = null;
      });
    } catch (x) {
      if (mounted) setState(() => _error = '$x');
    }
  }

  Future<void> _remind(List<TvDevice> l) async {
    final ids = [for (final d in l) if (d.wa.isNotEmpty) d.id];
    if (ids.isEmpty) {
      toast(context, 'None of these clients linked a WhatsApp number.', error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      toast(context, await Panel.command('wa_remind', ids));
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _row(TvDevice d) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.title, style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(d.mac + (d.owners.isNotEmpty ? ' · ${d.owners}' : ''), style: const TextStyle(color: _muted, fontSize: 12)),
            ]),
          ),
          Text(d.daysLeft > 0 ? '${d.daysLeft} d' : (d.daysLeft == 0 ? 'today' : '${-d.daysLeft} d ago'),
              style: TextStyle(color: d.daysLeft > 0 ? _amber : _red, fontWeight: FontWeight.w800)),
          if (d.wa.isNotEmpty)
            IconButton(
              tooltip: 'Send reminder',
              onPressed: _busy ? null : () => _remind([d]),
              icon: const Icon(Icons.notifications_active_outlined, color: _green),
            ),
        ]),
      );

  Widget _section(String title, List<TvDevice> l) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('$title (${l.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
          if (l.any((d) => d.wa.isNotEmpty))
            TextButton.icon(
              onPressed: _busy ? null : () => _remind(l),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Remind all'),
            ),
        ]),
        const SizedBox(height: 6),
        if (l.isEmpty) const Padding(padding: EdgeInsets.only(bottom: 12), child: Text('Nobody.', style: TextStyle(color: _muted))),
        for (final d in l) _row(d),
        const SizedBox(height: 14),
      ]);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Today's work")),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: const TextStyle(color: Color(0xFFFF8A90)))))
          : _soon == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(padding: const EdgeInsets.all(16), children: [
                    const Text('Reminders go to clients who linked a WhatsApp number (green bell).', style: TextStyle(color: _muted, fontSize: 12.5)),
                    const SizedBox(height: 12),
                    _section('Ending in the next 3 days', _soon!),
                    _section('Ended in the last 3 days', _ended!),
                  ]),
                ),
    );
  }
}

/// How each reseller is doing: activations, credits spent, clients, last activity.
class ResellerStatsPage extends StatefulWidget {
  const ResellerStatsPage({super.key});
  @override
  State<ResellerStatsPage> createState() => _ResellerStatsPageState();
}

class _ResellerStatsPageState extends State<ResellerStatsPage> {
  List<PanelUser>? _l;
  String? _error;

  @override
  void initState() {
    super.initState();
    UsersApi.list().then((l) {
      if (mounted) setState(() => _l = (l..sort((a, b) => b.activations.compareTo(a.activations))));
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
  }

  String _ago(String s) {
    final t = DateTime.tryParse(s.replaceFirst(' ', 'T'));
    if (t == null) return 'never';
    final d = DateTime.now().difference(t).inDays;
    return d <= 0 ? 'today' : '$d d ago';
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return Scaffold(
      appBar: AppBar(title: const Text('Reseller performance')),
      body: _error != null
          ? Center(child: Text(_error!, style: const TextStyle(color: Color(0xFFFF8A90))))
          : l == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: const EdgeInsets.all(16), children: [
                  Row(children: [
                    _stat('Activations', '${l.fold<int>(0, (a, u) => a + u.activations)}'),
                    _stat('Credits spent', '${l.fold<int>(0, (a, u) => a + u.creditsUsed)}'),
                    _stat('Clients', '${l.fold<int>(0, (a, u) => a + u.clients)}'),
                  ]),
                  const SizedBox(height: 14),
                  for (final u in l)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(child: Text(u.username, style: const TextStyle(fontWeight: FontWeight.w800))),
                          Text(u.disabled ? 'blocked' : levelName(u.level), style: TextStyle(color: u.disabled ? _red : _muted, fontSize: 12)),
                        ]),
                        const SizedBox(height: 6),
                        Text('${u.activations} activations · ${u.creditsUsed} credits spent · ${u.credits} left', style: const TextStyle(fontSize: 13)),
                        Text('${u.clients} clients · last activation ${_ago(u.lastActivation)}', style: const TextStyle(color: _muted, fontSize: 12.5)),
                        if (u.credits == 0 && !u.disabled) const Padding(padding: EdgeInsets.only(top: 4), child: Text('Out of credits', style: TextStyle(color: _amber, fontSize: 12.5))),
                      ]),
                    ),
                ]),
    );
  }

  Widget _stat(String label, String v) => Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(14), border: Border.all(color: _line)),
          child: Column(children: [
            Text(v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            Text(label, style: const TextStyle(color: _muted, fontSize: 12)),
          ]),
        ),
      );
}

/// Super admin: choose a reseller and move this client's playlists to them.
Future<bool> moveClientDialog(BuildContext context, TvDevice d) async {
  List<PanelUser> users;
  try {
    users = (await UsersApi.list()).where((u) => !u.disabled).toList();
  } catch (e) {
    toast(context, '$e', error: true);
    return false;
  }
  if (!context.mounted) return false;
  final pick = await showModalBottomSheet<PanelUser>(
    context: context,
    backgroundColor: const Color(0xFF170E10),
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.7),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(16), children: [
          const Text('Move this client to', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          for (final u in users)
            ListTile(
              title: Text(u.username),
              subtitle: Text('${levelName(u.level)} · ${u.clients} clients'),
              onTap: () => Navigator.pop(c, u),
            ),
        ]),
      ),
    ),
  );
  if (pick == null || !context.mounted) return false;
  try {
    final j = await Api.call('/panel/clients/move', body: {'device_ids': [d.id], 'reseller': pick.id});
    if (context.mounted) toast(context, '${j['message']}');
    return true;
  } catch (e) {
    if (context.mounted) toast(context, '$e', error: true);
    return false;
  }
}


// ------------------------------------------------------------------------------ applications

/// Applications from the "Apply for access" form on the website (super admin only).
/// Approve = the account is created with the username and password the person chose, then
/// WhatsApp opens with the download link.
class ApplicationsPage extends StatefulWidget {
  const ApplicationsPage({super.key});
  @override
  State<ApplicationsPage> createState() => _ApplicationsPageState();
}

class _ApplicationsPageState extends State<ApplicationsPage> {
  List<Map<String, dynamic>>? _rows;
  String? _error;
  String _busyId = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await Api.call('/panel/applications');
      final l = (j['applications'] as List?) ?? const [];
      if (!mounted) return;
      setState(() {
        _rows = [for (final x in l) if (x is Map) Map<String, dynamic>.from(x)];
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _openWhatsApp(String url) async {
    final u = Uri.tryParse(url);
    if (u == null || !await launchUrl(u, mode: LaunchMode.externalApplication)) {
      if (mounted) toast(context, 'Could not open WhatsApp', error: true);
    }
  }

  Future<void> _approve(Map<String, dynamic> a) async {
    var level = 'subreseller';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text('Approve ${a['name']}?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('The account "${a['username']}" is created with the password they chose. WhatsApp opens with the download link.'),
              const SizedBox(height: 10),
              Wrap(spacing: 8, children: [
                ChoiceChip(label: const Text('Sub-reseller'), selected: level == 'subreseller', onSelected: (_) => setD(() => level = 'subreseller')),
                ChoiceChip(label: const Text('Reseller'), selected: level == 'reseller', onSelected: (_) => setD(() => level = 'reseller')),
              ]),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Approve')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _run(a, 'approve', {'id': '${a['id']}', 'level': level});
  }

  Future<void> _reject(Map<String, dynamic> a) async {
    if (await confirm(context, 'Reject the application of ${a['name']}? Nothing is sent to them.') != true) return;
    await _run(a, 'reject', {'id': '${a['id']}'});
  }

  Future<void> _resend(Map<String, dynamic> a) => _run(a, 'approve', {'id': '${a['id']}'});

  Future<void> _run(Map<String, dynamic> a, String what, Map<String, dynamic> body) async {
    setState(() => _busyId = '${a['id']}');
    try {
      final j = await Api.call('/panel/applications/$what', body: body);
      if (!mounted) return;
      toast(context, '${j['message'] ?? 'Done'}');
      await _load();
      final wa = '${j['whatsapp_url'] ?? ''}';
      if (what == 'approve' && wa.isNotEmpty) await _openWhatsApp(wa);
    } catch (e) {
      if (mounted) toast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = '');
    }
  }

  String _when(dynamic t) {
    final s = (t as num?)?.toInt() ?? 0;
    if (s <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(s * 1000);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _line(IconData icon, String text, {VoidCallback? onTap}) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 16, color: _muted),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: onTap != null ? const Color(0xFF7CC4FF) : null))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(title: const Text('Applications')),
      body: rows == null
          ? Center(child: _error != null ? Padding(padding: const EdgeInsets.all(24), child: Text(_error!)) : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: rows.isEmpty
                  ? ListView(children: const [
                      Padding(padding: EdgeInsets.all(40), child: Center(child: Text('No applications yet.', style: TextStyle(color: _muted)))),
                    ])
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                      itemCount: rows.length,
                      itemBuilder: (_, i) {
                        final a = rows[i];
                        final st = '${a['status']}';
                        final isNew = st == 'new';
                        final busy = _busyId == '${a['id']}';
                        final color = isNew ? _amber : (st == 'approved' ? _green : _muted);
                        final label = isNew ? 'New' : (st == 'approved' ? 'Approved' : 'Rejected');
                        final wa = '${a['whatsapp'] ?? ''}';
                        return Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: _card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: color.withValues(alpha: 0.5)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(child: Text('${a['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                  decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
                                  child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12.5)),
                                ),
                              ]),
                              const SizedBox(height: 6),
                              _line(Icons.chat_rounded, wa.isEmpty ? '' : '+$wa (tap: open WhatsApp)',
                                  onTap: wa.isEmpty ? null : () => _openWhatsApp('https://wa.me/$wa')),
                              _line(Icons.mail_outline_rounded, '${a['email'] ?? ''}',
                                  onTap: () async {
                                    await Clipboard.setData(ClipboardData(text: '${a['email']}'));
                                    if (context.mounted) toast(context, 'Email copied');
                                  }),
                              _line(Icons.person_outline_rounded, 'Username: ${a['username']}'),
                              _line(Icons.business_rounded, [a['company'], a['country']].where((x) => '${x ?? ''}'.isNotEmpty).join(' · ')),
                              _line(Icons.language_rounded, '${a['website'] ?? ''}'),
                              _line(Icons.notes_rounded, '${a['notes'] ?? ''}'),
                              _line(Icons.schedule_rounded, _when(a['time'])),
                              const SizedBox(height: 8),
                              if (busy)
                                const Center(child: Padding(padding: EdgeInsets.all(6), child: CircularProgressIndicator()))
                              else if (isNew)
                                Row(children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: () => _approve(a),
                                      icon: const Icon(Icons.check_rounded),
                                      label: const Text('Approve'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  OutlinedButton(onPressed: () => _reject(a), child: const Text('Reject')),
                                ])
                              else if (st == 'approved')
                                OutlinedButton.icon(
                                  onPressed: () => _resend(a),
                                  icon: const Icon(Icons.send_rounded),
                                  label: const Text('Send the WhatsApp message again'),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}

/// Box at the bottom of Home (super admin): how many applications wait, tap to open them.
class ApplicationsCard extends StatefulWidget {
  const ApplicationsCard({super.key});
  @override
  State<ApplicationsCard> createState() => _ApplicationsCardState();
}

class _ApplicationsCardState extends State<ApplicationsCard> {
  int _new = -1;
  List<Map<String, dynamic>> _latest = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await Api.call('/panel/applications');
      final l = (j['applications'] as List?) ?? const [];
      final rows = [for (final x in l) if (x is Map) Map<String, dynamic>.from(x)];
      if (!mounted) return;
      setState(() {
        _new = (j['new'] as num?)?.toInt() ?? 0;
        _latest = rows.where((r) => r['status'] == 'new').take(3).toList();
      });
    } catch (_) {
      if (mounted) setState(() => _new = -1);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_new < 0) return const SizedBox.shrink();
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ApplicationsPage()));
        _load();
      },
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: (_new > 0 ? _amber : _line).withValues(alpha: 0.6)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.how_to_reg_rounded, color: _new > 0 ? _amber : _muted),
              const SizedBox(width: 10),
              const Expanded(child: Text('Applications', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
              Text(_new > 0 ? '$_new new' : 'none waiting', style: TextStyle(color: _new > 0 ? _amber : _muted, fontWeight: FontWeight.w700)),
              const Icon(Icons.chevron_right_rounded, color: _muted),
            ]),
            for (final a in _latest)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 34),
                child: Text('${a['name']} · +${a['whatsapp']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _muted)),
              ),
          ],
        ),
      ),
    );
  }
}
