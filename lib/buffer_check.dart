import 'dart:async';
import 'dart:io' show Socket;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'smooth.dart';
import 'speedtest.dart';
import 'theme.dart';

/// "Why is it buffering?": a short check that tells the customer whose side the problem is on:
/// their own internet, or the channel's server. It never opens the stream a second time (a
/// one-connection account would drop the picture); it only times a plain connection to the
/// server's address.
class BufferReport {
  const BufferReport({this.ping, this.mbps, this.serverMs, required this.serverReached, this.stalls = 0});
  final int? ping; // ms to a public speed server; null = no answer
  final double? mbps; // download speed of the customer's internet
  final int? serverMs; // time to connect to the stream's server
  final bool serverReached;
  final int stalls; // how often this stream has stopped before (buffer score)

  bool get noInternet => ping == null;
  bool get slowInternet => !noInternet && (mbps ?? 0) < 6;
  bool get weakInternet => !noInternet && !slowInternet && ((ping ?? 0) > 180 || (mbps ?? 0) < 12);
  bool get slowServer => serverReached ? (serverMs ?? 0) > 900 : true;

  /// Headline and advice, in plain words.
  (String, String, Color) verdict() {
    if (noInternet) {
      return ('No internet', 'The device cannot reach the internet. Check the Wi-Fi or the cable and the router.', C.danger);
    }
    if (slowInternet) {
      return (
        'Your internet is slow',
        'Only ${mbps!.toStringAsFixed(1)} Mbps arrives. Move closer to the router, use the 5 GHz Wi-Fi or a cable, and pause other downloads. Live HD needs about 8 Mbps.',
        C.danger,
      );
    }
    if (!serverReached) {
      return (
        'The channel\'s server does not answer',
        'Your internet is fine (${mbps!.toStringAsFixed(0)} Mbps). The server of this playlist is not reachable now. Try another channel, or tell your provider.',
        C.danger,
      );
    }
    if (slowServer) {
      return (
        'The server is slow',
        'Your internet is fine (${mbps!.toStringAsFixed(0)} Mbps), but the server of this channel is slow to answer (${serverMs} ms). This is on the provider\'s side. Try another channel or come back later.',
        const Color(0xFFFFC94A),
      );
    }
    if (weakInternet) {
      return (
        'Your internet is only just enough',
        '${mbps!.toStringAsFixed(0)} Mbps and ${ping} ms to the internet. A cable or the 5 GHz Wi-Fi usually helps. Fix playback adds a bigger buffer.',
        const Color(0xFFFFC94A),
      );
    }
    return (
      stalls > 1 ? 'This channel keeps stopping' : 'Internet and server look fine',
      'Your internet (${mbps!.toStringAsFixed(0)} Mbps) and the server (${serverMs} ms) are fine. The source of this channel itself is probably struggling. Press Fix playback, or try another channel.',
      const Color(0xFF2ECC71),
    );
  }
}

Future<int?> _connectTime(String url) async {
  if (kIsWeb) return null;
  try {
    final u = Uri.parse(url);
    if (u.host.isEmpty) return null;
    final port = u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80);
    final sw = Stopwatch()..start();
    final s = await Socket.connect(u.host, port, timeout: const Duration(seconds: 6));
    sw.stop();
    s.destroy();
    return sw.elapsedMilliseconds;
  } catch (_) {
    return null;
  }
}

Future<BufferReport> runBufferCheck(String streamUrl) async {
  int? ping;
  try {
    ping = await SpeedTest.ping();
    if (ping == 0) ping = 1;
  } catch (_) {}
  if (ping == null) return const BufferReport(serverReached: false);
  final serverMs = await _connectTime(streamUrl);
  var mbps = 0.0;
  try {
    mbps = await SpeedTest.download((_) {}, seconds: 4);
  } catch (_) {}
  return BufferReport(
    ping: ping,
    mbps: mbps,
    serverMs: serverMs,
    serverReached: serverMs != null,
    stalls: streamUrl.isEmpty ? 0 : Smooth.score(streamUrl),
  );
}

Future<void> showBufferCheck(BuildContext context, String streamUrl) =>
    showDialog<void>(context: context, builder: (_) => _BufferDialog(url: streamUrl));

class _BufferDialog extends StatefulWidget {
  const _BufferDialog({required this.url});
  final String url;

  @override
  State<_BufferDialog> createState() => _BufferDialogState();
}

class _BufferDialogState extends State<_BufferDialog> {
  BufferReport? _r;

  @override
  void initState() {
    super.initState();
    runBufferCheck(widget.url).then((r) {
      if (mounted) setState(() => _r = r);
    });
  }

  Widget _stat(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: C.dim, fontSize: 13))),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final v = r?.verdict();
    return AlertDialog(
      backgroundColor: C.panel,
      title: const Text('Why is it buffering?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: r == null
            ? const Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(height: 6),
                LinearProgressIndicator(color: C.accent),
                SizedBox(height: 14),
                Text('Checking your internet and the channel\'s server… about 8 seconds.', style: TextStyle(color: C.dim, height: 1.4)),
              ])
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(v!.$1, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: v.$3)),
                  const SizedBox(height: 8),
                  Text(v.$2, style: const TextStyle(height: 1.45)),
                  const SizedBox(height: 10),
                  if (!r.noInternet) ...[
                    _stat('Your internet speed', '${r.mbps!.toStringAsFixed(1)} Mbps'),
                    _stat('Delay to the internet', '${r.ping} ms'),
                    _stat('Channel server', r.serverReached ? '${r.serverMs} ms' : 'no answer'),
                  ],
                ],
              ),
      ),
      actions: [TextButton(autofocus: true, onPressed: () => Navigator.of(context).pop(), child: const Text('Close'))],
    );
  }
}
