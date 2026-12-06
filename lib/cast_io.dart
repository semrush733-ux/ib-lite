import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A TV or speaker on the home network that can play a stream sent to it (DLNA / UPnP: most
/// Samsung, LG, Sony, Philips and Android TVs, Fire TV with a DLNA receiver, Kodi, VLC...).
class CastDevice {
  const CastDevice(this.name, this.control, this.host);
  final String name;

  /// The address that takes the play commands (AVTransport control URL).
  final String control;
  final String host;
}

/// "Cast to TV": finds receivers with SSDP and tells one to play a stream address. The TV loads
/// the stream itself, so the phone is free afterwards and the stream must be a plain address the
/// TV can reach (the home network, not through a VPN on the phone).
class Cast {
  static bool get available => true;

  /// The receiver this app last sent a stream to (for "Stop casting").
  static CastDevice? current;

  static const _service = 'urn:schemas-upnp-org:service:AVTransport:1';

  /// Looks for receivers for [wait]; each is listed once.
  static Future<List<CastDevice>> scan({Duration wait = const Duration(seconds: 4)}) async {
    final found = <String, String>{}; // location -> host
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      final message = utf8.encode('M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: $_service\r\n\r\n');
      final target = InternetAddress('239.255.255.250');
      socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final packet = socket!.receive();
        if (packet == null) return;
        final text = utf8.decode(packet.data, allowMalformed: true);
        final m = RegExp(r'^location:\s*(\S+)', caseSensitive: false, multiLine: true).firstMatch(text);
        if (m != null) found[m.group(1)!] = packet.address.address;
      });
      // Sent a few times: one datagram on Wi-Fi is easily lost.
      for (var i = 0; i < 3; i++) {
        socket.send(message, target, 1900);
        await Future<void>.delayed(Duration(milliseconds: wait.inMilliseconds ~/ 3));
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    } catch (_) {
    } finally {
      socket?.close();
    }
    final out = <CastDevice>[];
    final seen = <String>{};
    await Future.wait(found.entries.map((e) async {
      final d = await _describe(e.key, e.value);
      if (d != null && seen.add(d.control)) out.add(d);
    }));
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  static Future<CastDevice?> _describe(String location, String host) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final request = await client.getUrl(Uri.parse(location)).timeout(const Duration(seconds: 5));
      final response = await request.close().timeout(const Duration(seconds: 5));
      final xml = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 5));
      final name = _tag(xml, 'friendlyName');
      // The AVTransport service block holds the address that takes the commands.
      for (final block in RegExp(r'<service>(.*?)</service>', dotAll: true).allMatches(xml)) {
        final b = block.group(1)!;
        if (!b.contains('AVTransport')) continue;
        final control = _tag(b, 'controlURL');
        if (control.isEmpty) continue;
        final base = _tag(xml, 'URLBase');
        final resolved = Uri.parse(base.isNotEmpty ? base : location).resolve(control).toString();
        return CastDevice(name.isEmpty ? host : name, resolved, host);
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return null;
  }

  static String _tag(String xml, String tag) {
    final m = RegExp('<$tag>(.*?)</$tag>', dotAll: true).firstMatch(xml);
    return m == null ? '' : _unescape(m.group(1)!.trim());
  }

  static String _escape(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
  static String _unescape(String s) =>
      s.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&amp;', '&');

  static String _mime(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    if (path.endsWith('.m3u8')) return 'application/vnd.apple.mpegurl';
    if (path.endsWith('.mkv')) return 'video/x-matroska';
    if (path.endsWith('.mp4') || path.endsWith('.m4v')) return 'video/mp4';
    if (path.endsWith('.avi')) return 'video/x-msvideo';
    return 'video/mp2t';
  }

  static Future<String?> _soap(CastDevice d, String action, String args) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.postUrl(Uri.parse(d.control)).timeout(const Duration(seconds: 6));
      request.headers
        ..set('Content-Type', 'text/xml; charset="utf-8"')
        ..set('SOAPACTION', '"$_service#$action"');
      request.add(utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
          '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
          's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
          '<u:$action xmlns:u="$_service"><InstanceID>0</InstanceID>$args</u:$action>'
          '</s:Body></s:Envelope>'));
      final response = await request.close().timeout(const Duration(seconds: 8));
      final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
      return response.statusCode >= 200 && response.statusCode < 300 ? body : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Tells [device] to play [url]. True when the TV accepted it.
  static Future<bool> play(CastDevice device, String url, String title) async {
    final didl = '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1"><dc:title>${_escape(title)}</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:${_mime(url)}:*">${_escape(url)}</res></item></DIDL-Lite>';
    final set = await _soap(device, 'SetAVTransportURI',
        '<CurrentURI>${_escape(url)}</CurrentURI><CurrentURIMetaData>${_escape(didl)}</CurrentURIMetaData>');
    if (set == null) return false;
    final play = await _soap(device, 'Play', '<Speed>1</Speed>');
    if (play == null) return false;
    current = device;
    return true;
  }

  /// Stops what this app sent to the TV.
  static Future<void> stop() async {
    final d = current;
    if (d == null) return;
    await _soap(d, 'Stop', '');
    current = null;
  }
}
