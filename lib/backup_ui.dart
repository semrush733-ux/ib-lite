import 'package:flutter/material.dart';

import 'backend.dart';
import 'i18n.dart';
import 'store.dart';
import 'theme.dart';

/// Optional "Backup and reminders": the customer links a WhatsApp number (the website's bot sends
/// a code), the playlists stay on the website, a new device gets them back with number + code, and
/// the website reminds the customer before the licence ends. Everything is off until the customer
/// turns it on.
Future<void> showBackupDialog(BuildContext context) {
  return showDialog<void>(context: context, builder: (_) => const _BackupDialog());
}

class _BackupDialog extends StatefulWidget {
  const _BackupDialog();
  @override
  State<_BackupDialog> createState() => _BackupDialogState();
}

enum _Mode { home, link, restore }

class _BackupDialogState extends State<_BackupDialog> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _available = false;
  bool _linked = false;
  bool _remind = true;
  bool _consent = false;
  bool _codeSent = false;
  String _masked = '';
  String _msg = '';
  _Mode _mode = _Mode.home;

  Map<String, dynamic> get _ids => {'device_id': Backend.deviceId, 'pairing_code': Backend.pairingCode};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      if (!Backend.registered && !await Backend.ensureRegistered()) throw BackendException('No connection to the server.');
      final d = await Backend.litePost('/backup/status', _ids);
      if (!mounted) return;
      setState(() {
        _available = d['available'] == true;
        _linked = d['linked'] == true;
        _remind = d['remind'] == true;
        _masked = (d['phone'] ?? '').toString();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _available = false;
        _msg = e is BackendException ? e.message : t('No connection to the server.');
      });
    }
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() {
      _busy = true;
      _msg = '';
    });
    try {
      await job();
    } on BackendException catch (e) {
      if (mounted) setState(() => _msg = e.message);
    } catch (_) {
      if (mounted) setState(() => _msg = t('No connection to the server.'));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Puts the playlist this app is signed in with (typed by hand) on the website too.
  Future<void> _pushLogin() async {
    if (!Store.loggedIn || Store.playlistId != 0) return; // website playlists are already there
    final m3u = Store.isM3u;
    await Backend.litePost('/backup/save', {
      ..._ids,
      'playlist': {
        'name': m3u ? 'My playlist' : (Store.username.isNotEmpty ? Store.username : 'My playlist'),
        'type': m3u ? 'm3u' : 'xtream',
        'url': m3u ? Store.m3uUrl : Store.server,
        'username': m3u ? '' : Store.username,
        'password': m3u ? '' : Store.password,
        'epg_url': Store.m3uEpgUrl,
      },
    });
  }

  Future<void> _sendCode(String path) => _run(() async {
        final d = await Backend.litePost(path, {..._ids, 'phone': _phone.text.trim()});
        if (!mounted) return;
        setState(() {
          _codeSent = true;
          _msg = (d['message'] ?? '').toString();
        });
      });

  Future<void> _verify() => _run(() async {
        final d = await Backend.litePost('/backup/verify', {
          ..._ids,
          'phone': _phone.text.trim(),
          'code': _code.text.trim(),
          'consent': _consent,
          'remind': _remind,
        });
        try {
          await _pushLogin();
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _linked = true;
          _masked = (d['phone'] ?? '').toString();
          _mode = _Mode.home;
          _codeSent = false;
          _code.clear();
          _msg = t('Backup is on.');
        });
      });

  Future<void> _restore() => _run(() async {
        final d = await Backend.litePost('/backup/restore', {..._ids, 'phone': _phone.text.trim(), 'code': _code.text.trim()});
        if (!mounted) return;
        setState(() {
          _mode = _Mode.home;
          _codeSent = false;
          _code.clear();
          _linked = true;
          _msg = (d['message'] ?? '').toString();
        });
        await _load();
      });

  Future<void> _setRemind(bool v) async {
    setState(() => _remind = v);
    try {
      await Backend.litePost('/backup/remind', {..._ids, 'remind': v});
    } catch (_) {}
  }

  Future<void> _remove() => _run(() async {
        final d = await Backend.litePost('/backup/delete', _ids);
        if (!mounted) return;
        setState(() {
          _linked = false;
          _masked = '';
          _msg = (d['message'] ?? '').toString();
        });
      });

  Widget _field(TextEditingController c, String label, {TextInputType? type, bool autofocus = false}) => TextField(
        controller: c,
        autofocus: autofocus,
        keyboardType: type,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      );

  Widget _btn(String label, VoidCallback? onTap, {bool primary = true}) => primary
      ? FilledButton(onPressed: _busy ? null : onTap, child: Text(label))
      : OutlinedButton(onPressed: _busy ? null : onTap, child: Text(label));

  List<Widget> _body() {
    if (_loading) return [const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))];
    if (!_available && !_linked && _mode == _Mode.home) {
      return [Text(t('Backup is not available right now.'), style: const TextStyle(color: C.dim))];
    }
    if (_mode == _Mode.link) {
      return [
        Text(t('Enter your WhatsApp number with the country code. We send you a code on WhatsApp.'),
            style: const TextStyle(color: C.dim, height: 1.4)),
        const SizedBox(height: 12),
        _field(_phone, t('WhatsApp number (e.g. +44 7700 900123)'), type: TextInputType.phone, autofocus: true),
        const SizedBox(height: 10),
        if (_codeSent) ...[
          _field(_code, t('Code from WhatsApp'), type: TextInputType.number),
          const SizedBox(height: 6),
        ],
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: _consent,
          onChanged: (v) => setState(() => _consent = v ?? false),
          title: Text(
              t('I agree that my playlists and WhatsApp number are stored on the website to back them up and restore them. I can remove them at any time.'),
              style: const TextStyle(fontSize: 13)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: _remind,
          onChanged: (v) => setState(() => _remind = v),
          title: Text(t('Remind me on WhatsApp before my licence ends'), style: const TextStyle(fontSize: 13)),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 10, runSpacing: 8, children: [
          if (!_codeSent) _btn(t('Send code'), () => _sendCode('/backup/otp')),
          if (_codeSent) _btn(t('Verify'), _consent && _code.text.trim().length >= 4 ? _verify : null),
          if (_codeSent) _btn(t('Send again'), () => _sendCode('/backup/otp'), primary: false),
          _btn(t('Back'), () => setState(() {
                _mode = _Mode.home;
                _codeSent = false;
                _msg = '';
              }), primary: false),
        ]),
      ];
    }
    if (_mode == _Mode.restore) {
      return [
        Text(t('Enter the WhatsApp number you used for the backup. We send you a code on WhatsApp.'),
            style: const TextStyle(color: C.dim, height: 1.4)),
        const SizedBox(height: 12),
        _field(_phone, t('WhatsApp number (e.g. +44 7700 900123)'), type: TextInputType.phone, autofocus: true),
        const SizedBox(height: 10),
        if (_codeSent) _field(_code, t('Code from WhatsApp'), type: TextInputType.number),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 8, children: [
          if (!_codeSent) _btn(t('Send code'), () => _sendCode('/backup/restore-otp')),
          if (_codeSent) _btn(t('Restore my playlists'), _code.text.trim().length >= 4 ? _restore : null),
          if (_codeSent) _btn(t('Send again'), () => _sendCode('/backup/restore-otp'), primary: false),
          _btn(t('Back'), () => setState(() {
                _mode = _Mode.home;
                _codeSent = false;
                _msg = '';
              }), primary: false),
        ]),
      ];
    }
    return [
      if (_linked) ...[
        Row(children: [
          const Icon(Icons.check_circle_rounded, color: Color(0xFF3DDC84)),
          const SizedBox(width: 10),
          Expanded(child: Text('${t('Backup is on for')} $_masked', style: const TextStyle(fontWeight: FontWeight.w800))),
        ]),
        const SizedBox(height: 6),
        Text(t('Your playlists are kept on the website. On a new device, choose "Restore from backup" and enter this number.'),
            style: const TextStyle(color: C.dim, height: 1.4, fontSize: 13)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _remind,
          onChanged: _setRemind,
          title: Text(t('Remind me on WhatsApp before my licence ends'), style: const TextStyle(fontSize: 14)),
        ),
        Wrap(spacing: 10, runSpacing: 8, children: [
          _btn(t('Back up this playlist now'), () => _run(() async {
                await _pushLogin();
                if (mounted) setState(() => _msg = t('Saved.'));
              }), primary: false),
          _btn(t('Remove my number'), _remove, primary: false),
        ]),
      ] else ...[
        Text(t('Keep your playlists safe. Optional: link your WhatsApp number to back them up, get them back on a new device and get a reminder before your licence ends.'),
            style: const TextStyle(color: C.dim, height: 1.4)),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 8, children: [
          _btn(t('Turn on backup'), () => setState(() {
                _mode = _Mode.link;
                _msg = '';
              })),
          _btn(t('Restore from backup'), () => setState(() {
                _mode = _Mode.restore;
                _msg = '';
              }), primary: false),
        ]),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: C.panel,
      title: Text(t('Backup and reminders')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ..._body(),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
              if (_msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_msg, style: const TextStyle(color: C.accent))),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(t('Close')))],
    );
  }
}

/// Asks once (when the website has backup switched on and this device has no backup yet) whether
/// the customer wants to back up the playlists. "Not now" is final: it is never asked again; the
/// option stays in Settings.
Future<void> maybeOfferBackup(BuildContext context) async {
  if (Store.backupOffered || !Backend.configured) return;
  try {
    if (!Backend.registered && !await Backend.ensureRegistered()) return;
    final d = await Backend.litePost('/backup/status', {'device_id': Backend.deviceId, 'pairing_code': Backend.pairingCode});
    if (d['available'] != true || d['linked'] == true) return;
  } catch (_) {
    return; // try again next time
  }
  if (!context.mounted) return;
  await Store.setBackupOffered();
  final yes = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: C.panel,
      title: Text(t('Back up your playlists?')),
      content: Text(
          t('Optional: link your WhatsApp number and your playlists are kept safe. Install the app again or use a new device and get them back with a code. We can also remind you before your licence ends.'),
          style: const TextStyle(height: 1.4)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('Not now'))),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: Text(t('Turn on backup'))),
      ],
    ),
  );
  if (yes == true && context.mounted) await showBackupDialog(context);
}
