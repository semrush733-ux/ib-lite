import 'package:flutter/material.dart';

import '../cast.dart';
import '../i18n.dart';
import '../theme.dart';
import '../widgets.dart';

/// "Cast to TV": lists the TVs on the same Wi-Fi, the customer picks one and the stream plays there.
/// [url] must be a plain address the TV can open.
///
/// An IPTV account usually allows one connection, so [beforeSend] runs right before the TV is
/// told to play: the caller lets go of its own stream there. Returns true when the TV took it.
Future<bool> castToTv(BuildContext context,
    {required String title, required String url, Future<void> Function()? beforeSend}) async {
  if (!Cast.available) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => _CastDialog(title: title, url: url, beforeSend: beforeSend),
  );
  return ok == true;
}

class _CastDialog extends StatefulWidget {
  const _CastDialog({required this.title, required this.url, this.beforeSend});
  final String title;
  final String url;
  final Future<void> Function()? beforeSend;

  @override
  State<_CastDialog> createState() => _CastDialogState();
}

class _CastDialogState extends State<_CastDialog> {
  List<CastDevice>? _devices;
  String _status = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _devices = null;
      _status = '';
    });
    final list = await Cast.scan();
    if (mounted) setState(() => _devices = list);
  }

  Future<void> _send(CastDevice d) async {
    setState(() {
      _busy = true;
      _status = '${t('Sending to')} ${d.name}...';
    });
    final before = widget.beforeSend;
    if (before != null) await before();
    final ok = await Cast.play(d, widget.url, widget.title);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          width: 380,
          content: Text('${t('Playing on')} ${d.name}', textAlign: TextAlign.center),
        ));
    } else {
      setState(() {
        _busy = false;
        _status = '${d.name} ${t('did not accept the stream. Check that the TV is on and on the same Wi-Fi.')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    return AlertDialog(
      backgroundColor: C.panel,
      title: Row(
        children: [
          const Icon(Icons.cast_rounded, color: C.accent),
          const SizedBox(width: 10),
          Expanded(child: Text(t('Cast to TV'))),
        ],
      ),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.dim)),
              const SizedBox(height: 12),
              if (devices == null)
                Row(children: [
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 12),
                  Text(t('Looking for TVs on this Wi-Fi...')),
                ])
              else if (devices.isEmpty)
                Text(t('No TV found. Switch the TV on, join the same Wi-Fi, and turn on its screen sharing / DLNA.'),
                    style: const TextStyle(color: C.dim, height: 1.4))
              else
                for (var i = 0; i < devices.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: TvFocus(
                      autofocus: i == 0,
                      radius: 10,
                      color: C.card,
                      onTap: _busy ? () {} : () => _send(devices[i]),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: Row(children: [
                          const Icon(Icons.tv_rounded, color: C.accent, size: 22),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(devices[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                          ),
                        ]),
                      ),
                    ),
                  ),
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_status, style: const TextStyle(color: C.dim, height: 1.4)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (Cast.current != null)
          TextButton(
            onPressed: () async {
              await Cast.stop();
              if (mounted) Navigator.of(context).pop(false);
            },
            child: Text('${t('Stop casting')} (${Cast.current?.name ?? ''})'),
          ),
        TextButton(onPressed: _busy ? null : _scan, child: Text(t('Search again'))),
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(t('Close'))),
      ],
    );
  }
}
