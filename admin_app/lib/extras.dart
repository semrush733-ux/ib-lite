import 'package:flutter/material.dart' hide Text;
import 'i18n.dart';

import 'api.dart';
import 'main.dart' show toast;
import 'more.dart' show Panel, TvDevice;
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
