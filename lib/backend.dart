import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:crypto/crypto.dart' show sha256;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'remote_brand.dart';
import 'store.dart' show Store;
import 'theme.dart' show log;
import 'tmdb.dart' show Tmdb;
import 'play_billing.dart';

/// Address of the B1G website backend (WordPress plugin "B1G App Platform").
/// Override at build time with --dart-define=B1G_API_BASE=https://yoursite.com/wp-json/b1g/v1
const String kDefaultApiBase = String.fromEnvironment(
  'B1G_API_BASE',
  defaultValue: '',
);

/// The address in use: the built-in one, or a newer one the website told the app to move to.
String get kApiBase => Backend.apiBase;

/// The website address itself (used for the QR / activation links).
String get kSiteBase {
  final i = kApiBase.indexOf('/wp-json/');
  return i > 0 ? kApiBase.substring(0, i) : kApiBase;
}

/// How long the app keeps working on the cached licence when the backend
/// cannot be reached. After that it still fails OPEN (never brick a TV just
/// because a server is down) but asks for a connection on the lock screen.
const Duration kLicenceGrace = Duration(hours: 72);

class BackendException implements Exception {
  BackendException(this.message, [this.statusCode = 0, this.code = '']);
  final String message;
  final int statusCode;

  /// The website's error code (e.g. b1g_pin_required), when it sent one.
  final String code;
  @override
  String toString() => message;
}

/// A playlist managed on the website (added by us for the client, or by the
/// client through the QR link).
class BPlaylist {
  BPlaylist({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    this.username = '',
    this.password = '',
    this.epgUrl = '',
    this.pinHash = '',
  });

  final int id;
  final String name;
  final String type; // "m3u" | "xtream"
  final String url;
  final String username;
  final String password;
  final String epgUrl;

  /// Set when the playlist is locked on the website with a 4-digit PIN (sha256 of "b1g-pin:" + PIN).
  final String pinHash;

  bool get locked => pinHash.isNotEmpty;

  bool get isXtream => type == 'xtream';

  static BPlaylist? fromJson(dynamic j) {
    if (j is! Map) return null;
    final url = (j['url'] ?? '').toString();
    if (url.isEmpty) return null;
    return BPlaylist(
      id: int.tryParse(j['id'].toString()) ?? 0,
      name: (j['name'] ?? 'Playlist').toString(),
      type: (j['type'] ?? 'm3u').toString() == 'xtream' ? 'xtream' : 'm3u',
      url: url,
      username: (j['username'] ?? '').toString(),
      password: (j['password'] ?? '').toString(),
      epgUrl: (j['epg_url'] ?? '').toString(),
      pinHash: (j['pin_hash'] ?? '').toString(),
    );
  }
}

/// A server address without "http://" and trailing slash, for comparing two spellings of one address.
String bareServer(String url) =>
    url.trim().toLowerCase().replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'/+$'), '');

/// True for a network card's own address. False for the "02:00:00:00:00:00" placeholder newer
/// Android versions hand out, for empty or broadcast addresses, and for the made-up privacy
/// addresses (locally administered) that differ from one Wi-Fi network to the next.
bool isRealMac(String mac) {
  final m = mac.trim().toUpperCase();
  if (!RegExp(r'^([0-9A-F]{2}:){5}[0-9A-F]{2}$').hasMatch(m)) return false;
  if (m == '02:00:00:00:00:00' || m == '00:00:00:00:00:00' || m == 'FF:FF:FF:FF:FF:FF') return false;
  return (int.parse(m.substring(0, 2), radix: 16) & 0x02) == 0;
}

/// The identifiers sent once with the registration, so the website recognises the same TV after
/// the app was removed and installed again (same device ID, pairing code and licence).
Map<String, String> registrationIds(dynamic fromDevice) {
  final out = <String, String>{};
  if (fromDevice is! Map) return out;
  final hwid = (fromDevice['hwid'] ?? '').toString().trim();
  if (hwid.isNotEmpty) out['hwid'] = hwid;
  final macs = fromDevice['macs'];
  if (macs is List) {
    for (final raw in macs) {
      final mac = raw.toString().trim().toUpperCase();
      if (isRealMac(mac)) {
        out['mac'] = mac;
        break;
      }
    }
  }
  return out;
}

/// A message from the website ("Maintenance tonight", "Renew before 1 Jan"). Shown once per [id].
class BNotice {
  const BNotice({required this.id, required this.title, required this.message, this.buttonLabel = '', this.buttonUrl = ''});
  final String id;
  final String title;
  final String message;
  final String buttonLabel;
  final String buttonUrl;

  static BNotice? fromJson(dynamic j) {
    if (j is! Map) return null;
    final id = (j['id'] ?? '').toString().trim();
    final message = (j['message'] ?? '').toString().trim();
    if (id.isEmpty || message.isEmpty) return null;
    final until = int.tryParse((j['until'] ?? '').toString()) ?? 0;   // unix seconds, 0 = no end
    if (until > 0 && DateTime.now().millisecondsSinceEpoch ~/ 1000 > until) return null;
    final url = (j['button_url'] ?? '').toString().trim();
    return BNotice(
      id: id,
      title: (j['title'] ?? '').toString().trim(),
      message: message,
      buttonLabel: (j['button_label'] ?? '').toString().trim(),
      buttonUrl: (url.startsWith('https://') || url.startsWith('http://')) ? url : '',
    );
  }
}

/// A newer version of the app, announced by the website.
class BUpdate {
  BUpdate({
    required this.versionCode,
    required this.versionName,
    required this.apkUrl,
    this.notes = '',
    this.force = false,
    this.sourceUrl = '',
  });

  /// iPhone: the AltStore / SideStore source that keeps the app updated.
  final String sourceUrl;

  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String notes;

  /// The app cannot be used until it is updated.
  final bool force;

  static BUpdate? fromJson(dynamic j) {
    if (j is! Map) return null;
    final code = int.tryParse((j['version_code'] ?? '').toString()) ?? 0;
    final url = (j['apk_url'] ?? '').toString().trim();
    if (code <= 0 || !url.startsWith('http')) return null;
    final force = j['force'];
    return BUpdate(
      versionCode: code,
      versionName: (j['version_name'] ?? '').toString().trim(),
      apkUrl: url,
      notes: (j['notes'] ?? '').toString().trim(),
      force: force == true || force == 1 || force == '1' || force == 'true',
    );
  }
}

/// Talks to the B1G website: device registration, licence status,
/// activation codes, remote playlists, the default server and app updates.
/// A message from the provider, shown on the TV screen.
class InboxMessage {
  const InboxMessage(this.title, this.body);
  final String title;
  final String body;
}

class Backend {
  /// Browser version only: IPTV servers are plain http and send no CORS headers, so a browser
  /// on the https website cannot call them. The website fetches them instead (b1g/v1/relay).
  /// Android / TV builds talk to the server directly and get the address back unchanged.
  static String webUrl(String url) {
    if (!kIsWeb || kTizen || deviceId.isEmpty) return url;
    if (!(url.startsWith('http://') || url.startsWith('https://'))) return url;
    if (url.startsWith(kApiBase)) return url;
    return '$kApiBase/relay?d=${Uri.encodeQueryComponent(deviceId)}&u=${Uri.encodeQueryComponent(url)}';
  }

  static Uri webUri(Uri uri) => kIsWeb ? Uri.parse(webUrl(uri.toString())) : uri;

  /// Stream addresses as the player should try them. On Android / TV: unchanged.
  /// In a browser an endless MPEG-TS live stream cannot play, so live channels use their HLS
  /// (.m3u8) address instead, and everything goes through the website relay (the IPTV server
  /// is plain http without CORS, which an https page may not load).
  static List<String> playable(List<String> urls) {
    if (!kIsWeb) return urls;
    final out = <String>[];
    void add(String u) {
      if (!out.contains(u)) out.add(u);
    }

    for (final u in urls) {
      final path = (Uri.tryParse(u)?.path ?? '').toLowerCase();
      if (path.endsWith('.m3u8')) add(u);
    }
    for (final u in urls) {
      final uri = Uri.tryParse(u);
      final path = (uri?.path ?? '').toLowerCase();
      if (path.endsWith('.m3u8')) continue;
      if (path.endsWith('.ts') && (path.contains('/live/') || !path.contains('/'))) {
        // Xtream serves every live channel as HLS too: same address, other ending.
        add(u.replaceFirst(RegExp(r'\.ts(?=$|\?)', caseSensitive: false), '.m3u8'));
      } else {
        add(u);
      }
    }
    return [for (final u in out) webUrl(u)];
  }

  static SharedPreferences? _p;

  /// Website API address; starts as the built-in one and follows a website move.
  static String apiBase = kDefaultApiBase;

  static bool _validBase(String v) =>
      v.startsWith('https://') && v.contains('/wp-json/') && Uri.tryParse(v)?.host.isNotEmpty == true;
  static Future<bool>? _registering;
  static const _device = MethodChannel('b1g/device');

  /// Counts up whenever something from the website changed (licence, default server, update),
  /// so screens can listen and redraw.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// The IPTV server set on the website. With it the sign-in screen only asks for
  /// username and password. Kept on the device so it also works without the website.
  static String serverUrl = '';
  static String serverName = '';

  /// The newest app version the website knows about (null: none announced).
  static BUpdate? update;

  /// Switches from the website (Settings › Cloud Notices): a feature is on unless the website says
  /// `false`. Kept on the device so a switch also holds without the website.
  static Map<String, bool> features = {};
  static bool feature(String name) => features[name] ?? true;

  /// The message to show now: set by the website, not shown on this device before.
  static BNotice? notice;
  static BNotice? get noticeToShow {
    final n = notice;
    if (n == null) return null;
    return (_p?.getString('b1g_notice_seen') ?? '') == n.id ? null : n;
  }

  static Future<void> noticeSeen(BNotice n) async => _p?.setString('b1g_notice_seen', n.id);

  /// This installation (from Android): versionCode and versionName.
  static int appVersionCode = 0;
  static String appVersionName = '';

  static bool get updateAvailable =>
      update != null && appVersionCode > 0 && update!.versionCode > appVersionCode;

  static String deviceId = '';
  static String pairingCode = '';

  // Cached licence (so the app also works offline).
  static String licStatus = ''; // trial | active | expired | suspended | ''
  static String licType = '';
  static int licDaysLeft = 0;
  static DateTime? licChecked;

  /// Prices set in the Admin Panel, shown when the trial ends (not in the Google Play build,
  /// where Google shows its own prices).
  static String priceYear = '';
  static String priceLife = '';
  static String priceCurrency = '';
  static bool get hasPrices => priceYear.isNotEmpty && priceLife.isNotEmpty;

  /// Switched on by the website (Admin side) once it can check Google Play purchases. Until then
  /// the Google Play build offers no purchase at all.
  static bool playBilling = false;

  static Future<void> init() async {
    _p = await SharedPreferences.getInstance();
    // A moved website is only followed for a build made for the same default address.
    final moved = _p!.getString('b1g_api_base') ?? '';
    final movedFrom = _p!.getString('b1g_api_base_from') ?? '';
    if (_validBase(moved) && movedFrom == kDefaultApiBase) apiBase = moved;
    deviceId = _p!.getString('b1g_device_id') ?? '';
    pairingCode = _p!.getString('b1g_pairing') ?? '';
    // Device IDs are "CLT-..." now; the website renamed the old "B1G-..." ones too.
    if (deviceId.startsWith('B1G-')) {
      deviceId = 'CLT-${deviceId.substring(4)}';
      await _p!.setString('b1g_device_id', deviceId);
    }
    licStatus = _p!.getString('b1g_lic_status') ?? '';
    licType = _p!.getString('b1g_lic_type') ?? '';
    licDaysLeft = _p!.getInt('b1g_lic_days') ?? 0;
    final ms = _p!.getInt('b1g_lic_checked') ?? 0;
    licChecked = ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
    serverUrl = _p!.getString('b1g_server_url') ?? '';
    serverName = _p!.getString('b1g_server_name') ?? '';
    priceYear = _p!.getString('b1g_price_year') ?? '';
    priceLife = _p!.getString('b1g_price_life') ?? '';
    priceCurrency = _p!.getString('b1g_price_cur') ?? '';
    try {
      final f = jsonDecode(_p!.getString('b1g_features') ?? '{}');
      if (f is Map) features = {for (final e in f.entries) e.key.toString(): e.value == true};
    } catch (_) {}
    try {
      final v = await _device.invokeMethod<dynamic>('appVersion');
      if (v is Map) {
        appVersionCode = int.tryParse((v['code'] ?? 0).toString()) ?? 0;
        appVersionName = (v['name'] ?? '').toString();
      }
    } catch (_) {
      // Not on Android (tests): no update check.
    }
    if ((_ios || _windows) && kIosBuild > 0) {
      appVersionCode = kIosBuild;
      appVersionName = '1.0.$kIosBuild';
    }
  }

  static bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
  static bool get _windows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// iPhone and Windows: newer builds come from their own release (ios-update.json /
  /// windows-update.json), not from the website (those are Android build numbers).
  static Future<void> _checkFeedUpdate(String feed) async {
    if (feed.isEmpty) return;
    try {
      final r = await http.get(Uri.parse(feed)).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return;
      final j = jsonDecode(r.body);
      if (j is! Map) return;
      final code = int.tryParse('${j['version_code'] ?? ''}') ?? 0;
      final file = '${j['exe_url'] ?? j['ipa_url'] ?? ''}'.trim();
      if (code <= 0 || !file.startsWith('http')) return;
      update = BUpdate(
        versionCode: code,
        versionName: '${j['version_name'] ?? ''}'.trim(),
        apkUrl: file,
        notes: '${j['notes'] ?? ''}'.trim(),
        sourceUrl: '${j['source_url'] ?? ''}'.trim(),
      );
      log('${_windows ? 'windows' : 'ios'} update feed=$code app=$appVersionCode');
      changes.value++;
    } catch (e) {
      log('update feed: ${e.runtimeType}');
    }
  }

  /// Folder for the downloaded update (inside the app's own cache).
  static Future<String> cacheDir() async => (await _device.invokeMethod<String>('cacheDir')) ?? '';

  /// May this app start an installation? (Android asks the customer once to allow it.)
  static Future<bool> canInstall() async {
    try {
      return (await _device.invokeMethod<bool>('canInstall')) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Hands the downloaded APK to Android's installer.
  static Future<bool> installApk(String path) async {
    try {
      return (await _device.invokeMethod<bool>('installApk', path)) ?? false;
    } catch (_) {
      return false;
    }
  }

  static bool get registered => deviceId.isNotEmpty && pairingCode.isNotEmpty;

  /// The link the QR code encodes: opens the website with this device already
  /// connected, so the playlist can be added from a phone.
  static String get uploadUrl =>
      '$kSiteBase/upload-playlist/?device_id=$deviceId&pairing_code=$pairingCode';

  static String get activationUrl => '$kSiteBase/activation/?device_id=$deviceId';

  /// May the app run? The free trial and an activation keep it open; an ended trial or licence
  /// and a suspended device lock it. No answer from the website yet keeps it open too.
  static bool get allowed => licStatus != 'expired' && licStatus != 'suspended';

  /// The website address is set in the build (brand/brand.txt → WEBSITE).
  static bool get configured => kApiBase.isNotEmpty;

  /// When the app's trial or licence ends (null: lifetime or not known yet).
  static DateTime? get licExpiry {
    if (licType == 'lifetime' || licType == 'free') return null;
    if (licStatus != 'trial' && licStatus != 'active') return null;
    return (licChecked ?? DateTime.now()).add(Duration(days: licDaysLeft < 0 ? 0 : licDaysLeft));
  }

  static String get statusLine {
    switch (licStatus) {
      case 'trial':
        return licDaysLeft > 0 ? 'Free trial · $licDaysLeft days left' : 'Free trial';
      case 'active':
        if (licType == 'lifetime') return 'Activated · Lifetime';
        if (licType == 'free') return 'Free';
        return licDaysLeft > 0 ? 'Activated · $licDaysLeft days left' : 'Activated';
      case 'expired':
        return 'Trial ended';
      case 'suspended':
        return 'Device suspended';
      default:
        return '';
    }
  }

  // ---- HTTP helpers ----

  static Map<String, String> get _headers =>
      {'Content-Type': 'application/json', 'User-Agent': kUserAgent};

  static dynamic _decode(http.Response r) {
    dynamic data;
    try {
      data = jsonDecode(r.body);
    } catch (_) {
      throw BackendException('Unexpected answer from the server.', r.statusCode);
    }
    if (data is Map && data['success'] == true) return data;
    final message = (data is Map && data['message'] != null)
        ? data['message'].toString()
        : 'Request failed (${r.statusCode}).';
    throw BackendException(message, r.statusCode, data is Map ? (data['code'] ?? '').toString() : '');
  }

  static Future<dynamic> _get(String path) async {
    if (!configured) throw BackendException('The website address is not set in this build.');
    final r = await http
        .get(Uri.parse('$kApiBase$path'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    return _decode(r);
  }

  static Future<dynamic> _post(String path, Map<String, dynamic> body) async {
    if (!configured) throw BackendException('The website address is not set in this build.');
    final r = await http
        .post(Uri.parse('$kApiBase$path'), headers: _headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));
    return _decode(r);
  }

  /// Calls of other parts of the app that talk to the website (cloud sync).
  static Future<dynamic> liteGet(String path) => _get(path);
  static Future<dynamic> litePost(String path, Map<String, dynamic> body) => _post(path, body);

  static Future<void> _storeStatus(dynamic d) async {
    if (d is! Map) return;
    final before = '$licStatus/$licType/$licDaysLeft';
    licStatus = (d['status'] ?? '').toString();
    licType = (d['licence_type'] ?? '').toString();
    licDaysLeft = int.tryParse((d['days_left'] ?? 0).toString()) ?? 0;
    licChecked = DateTime.now();
    await _p?.setString('b1g_lic_status', licStatus);
    await _p?.setString('b1g_lic_type', licType);
    await _p?.setInt('b1g_lic_days', licDaysLeft);
    await _p?.setInt('b1g_lic_checked', licChecked!.millisecondsSinceEpoch);
    if (before != '$licStatus/$licType/$licDaysLeft') changes.value++;
  }

  /// Reads the app settings from the website: the default IPTV server and the newest app version.
  /// A website without this route (older plugin) or without a connection changes nothing.
  static Future<void> loadConfig() async {
    try {
      final data = await _get('/app/config?platform=android-tv&version_code=$appVersionCode'
          '&device_id=${Uri.encodeQueryComponent(deviceId)}');
      final c = data['config'];
      if (c is Map) {
        final url = (c['server_url'] ?? '').toString().trim();
        final name = (c['server_name'] ?? '').toString().trim();
        if (url != serverUrl || name != serverName) {
          serverUrl = url;
          serverName = name;
          await _p?.setString('b1g_server_url', url);
          await _p?.setString('b1g_server_name', name);
        }
      }
      final moveTo = (c is Map ? c['api_base'] : null)?.toString().trim() ?? '';
      if (_validBase(moveTo) && moveTo != apiBase) {
        log('backend moved to a new website address');
        apiBase = moveTo;
        await _p?.setString('b1g_api_base', moveTo);
        await _p?.setString('b1g_api_base_from', kDefaultApiBase);
      }
      final epoch = int.tryParse((c is Map ? c['cache_epoch'] : null)?.toString() ?? '') ?? 0;
      if (epoch > 0 && epoch != (_p?.getInt('b1g_cache_epoch') ?? 0)) {
        await clearAppCache();
        await _p?.setInt('b1g_cache_epoch', epoch);
      }
      // Logo and start screen set on the website (downloaded in the background).
      if (c is Map) unawaited(RemoteBrand.apply(c['brand']));
      // Prices from the Admin Panel (an older website without them changes nothing).
      final pr = c is Map ? c['pricing'] : null;
      if (pr is Map) {
        priceYear = (pr['price_year'] ?? '').toString().trim();
        priceLife = (pr['price_lifetime'] ?? '').toString().trim();
        priceCurrency = (pr['currency'] ?? '').toString().trim();
        await _p?.setString('b1g_price_year', priceYear);
        await _p?.setString('b1g_price_life', priceLife);
        await _p?.setString('b1g_price_cur', priceCurrency);
        final pb = '${pr['play_billing'] ?? ''}'.toLowerCase();
        playBilling = pb == '1' || pb == 'true';
        if (kPlay && playBilling) unawaited(PlayBilling.start());
      }
      if (kPlay) {
        update = null; // Google Play updates the app itself
      } else if (_ios) {
        unawaited(_checkFeedUpdate(kIosFeed));
      } else if (_windows) {
        unawaited(_checkFeedUpdate(kWinFeed));
      } else {
        update = BUpdate.fromJson(data['update']);
      }
      // Notice and feature switches from the website.
      final f = data['features'];
      final next = <String, bool>{};
      if (f is Map) {
        for (final e in f.entries) {
          final v = e.value;
          next[e.key.toString()] = !(v == false || v == 0 || v == '0' || v == 'false');
        }
      }
      features = next;
      await _p?.setString('b1g_features', jsonEncode(next));
      notice = BNotice.fromJson(data['notice']);
      log('backend config server=${serverUrl.isEmpty ? 'none' : 'set'} '
          'update=${update?.versionCode ?? 0} app=$appVersionCode');
      changes.value++;
    } on BackendException catch (e) {
      log('backend config: ${e.statusCode}');
    } catch (e) {
      log('backend config failed: ${e.runtimeType}');
    }
  }

  /// "Clear app cache" from the website: pictures, channel logos, film details
  /// and downloaded files go; login, playlists, favourites and licence stay.
  static Future<void> clearAppCache() async {
    final images = PaintingBinding.instance.imageCache;
    images.clear();
    images.clearLiveImages();
    Tmdb.clearCache();
    try {
      await _device.invokeMethod<dynamic>('clearCache');
    } catch (_) {
      // Web / tests: there is no app cache folder.
    }
    log('cache cleared (website)');
  }

  // ---- API ----

  /// Registers the device once; later calls return at once.
  static Future<bool> ensureRegistered() {
    if (registered) return Future.value(true);
    return _registering ??= _register().whenComplete(() => _registering = null);
  }

  static Future<bool> _register() async {
    try {
      var ids = const <String, String>{};
      try {
        ids = registrationIds(await _device.invokeMethod<dynamic>('deviceIds'));
      } catch (_) {
        // Not available: register without them, as before.
      }
      // Windows gives its machine id: only a hash of it leaves the computer (it stays the same
      // after a reinstall, so the website finds this computer and its licence again).
      final raw = ids['hwid'];
      if (_windows && raw != null) {
        ids = {...ids, 'hwid': 'win-${sha256.convert(utf8.encode(raw)).toString().substring(0, 40)}'};
      }
      log('backend register hwid=${ids.containsKey('hwid') ? 'yes' : 'no'} mac=${ids.containsKey('mac') ? 'yes' : 'no'}');
      final data = await _post('/device/register', {
        'platform': kTizen
            ? kTvPlatform
            : kIsWeb
            ? 'web'
            : (defaultTargetPlatform == TargetPlatform.android ? 'android-tv' : defaultTargetPlatform.name),
        ...ids,
      });
      final d = data['device'];
      if (d is! Map) return false;
      deviceId = (d['device_id'] ?? '').toString();
      pairingCode = (d['pairing_code'] ?? '').toString();
      if (!registered) return false;
      await _p?.setString('b1g_device_id', deviceId);
      await _p?.setString('b1g_pairing', pairingCode);
      await _storeStatus(d);
      log('backend registered');
      return true;
    } catch (e) {
      log('backend register failed: ${e.runtimeType}');
      return false;
    }
  }

  /// "Report a problem" (report.dart): the report goes to the website, where the admin reads it.
  /// Returns the website's answer (with report_id).
  static Future<Map<String, dynamic>> sendReport(Map<String, dynamic> report) async {
    if (!await ensureRegistered()) {
      throw BackendException('This TV is not connected to the website yet. Check the internet and try again.');
    }
    final data = await _post('/device/report', {'device_id': deviceId, 'pairing_code': pairingCode, ...report});
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// "Reload" sent from the Admin Panel: the home screen listens and reloads the playlist.
  static final ValueNotifier<int> refreshSignal = ValueNotifier<int>(0);

  /// Messages and commands from the Admin Panel waiting for this TV (and its licence status).
  /// Returns the messages to show; commands (reload) are carried out here. Everything that
  /// arrives is marked as seen, so nothing shows twice.
  static Future<List<InboxMessage>> pollInbox() async {
    if (!registered || !configured) return const [];
    try {
      final data = await _get('/device/inbox?device_id=$deviceId&pairing_code=$pairingCode');
      await _storeStatus(data['device']);
      syncCountry();
      final items = data['items'];
      if (items is! List || items.isEmpty) return const [];
      final shown = <InboxMessage>[];
      final ids = <int>[];
      for (final i in items) {
        if (i is! Map) continue;
        final id = int.tryParse('${i['id']}') ?? 0;
        if (id <= 0) continue;
        ids.add(id);
        switch ('${i['kind']}') {
          case 'refresh':
            refreshSignal.value++;
          case 'message':
            shown.add(InboxMessage('${i['title'] ?? ''}', '${i['body'] ?? ''}'));
        }
      }
      if (ids.isNotEmpty) {
        await _post('/device/inbox/seen', {'device_id': deviceId, 'pairing_code': pairingCode, 'ids': ids});
      }
      return shown;
    } catch (e) {
      log('inbox: ${e.runtimeType}');
      return const [];
    }
  }

  static bool _countryBusy = false;

  /// The provider can give this TV a country in the Admin Panel (by its MAC). When what the website
  /// says changes, it becomes this TV's "My Country"; the customer can still change it later in
  /// Settings (until the provider sets another one). Nothing is asked when the website has no
  /// such route (older plugin) or no connection.
  static Future<void> syncCountry() async {
    if (_countryBusy || !registered || !configured) return;
    _countryBusy = true;
    try {
      final d = await _get('/lite/country?device_id=${Uri.encodeQueryComponent(deviceId)}');
      if (d is! Map) return;
      final code = '${d['country'] ?? ''}'.toUpperCase();
      final seen = _p?.getString('b1g_admin_country') ?? '';
      if (code == seen) return;
      await _p?.setString('b1g_admin_country', code);
      if (code.isEmpty && seen.isEmpty) return;
      Store.setCountry(code);
      changes.value++;
      log('country set by the provider: ${code.isEmpty ? 'all' : code}');
    } catch (_) {
    } finally {
      _countryBusy = false;
    }
  }

  /// Refreshes the licence; on network trouble the cached status stays.
  static Future<void> refreshStatus() async {
    if (!registered && !await ensureRegistered()) return;
    try {
      final data =
          await _get('/device/status?device_id=$deviceId&pairing_code=$pairingCode');
      await _storeStatus(data['device']);
      syncCountry();
    } on BackendException catch (e) {
      // A definite server answer (e.g. device deleted) is respected; keep cache otherwise.
      log('backend status: ${e.message}');
    } catch (e) {
      log('backend status failed: ${e.runtimeType}');
    }
  }

  /// Sends a Google Play purchase to the website, which checks it with Google and switches the
  /// licence on. Returns null on success, or an error message (the purchase then stays open).
  static Future<String?> playVerify(String productId, String token) async {
    if (!registered && !await ensureRegistered()) {
      return 'No connection to the activation server. Please check the internet and try again.';
    }
    try {
      final data = await _post('/device/play-purchase', {
        'device_id': deviceId,
        'pairing_code': pairingCode,
        'product_id': productId,
        'purchase_token': token,
      });
      await _storeStatus(data['device']);
      return null;
    } on BackendException catch (e) {
      return e.message;
    } catch (_) {
      return 'No connection. Please check the internet and try again.';
    }
  }

  /// Redeems an activation code. Returns null on success, or an error message.
  static Future<String?> activate(String code) async {
    if (!registered && !await ensureRegistered()) {
      return 'No connection to the activation server. Please check the internet and try again.';
    }
    try {
      final data =
          await _post('/device/activate', {'device_id': deviceId, 'code': code.trim()});
      await _storeStatus(data['device']);
      return null;
    } on BackendException catch (e) {
      return e.message;
    } catch (_) {
      return 'No connection. Please check the internet and try again.';
    }
  }

  /// Playlists managed on the website for this device.
  /// Throws [BackendException] with a readable message (403 = licence needed).
  /// The VPN configuration saved for this TV on the website (Upload page › VPN), or null.
  static Future<Map<String, String>?> vpnFromSite() async {
    if (!registered && !await ensureRegistered()) {
      throw BackendException('No connection to the server.');
    }
    final data = await _get('/device/playlists?device_id=$deviceId&pairing_code=$pairingCode');
    final v = data is Map ? data['vpn'] : null;
    if (v is! Map) return null;
    final config = (v['config'] ?? '').toString();
    if (config.trim().isEmpty) return null;
    return {'name': (v['name'] ?? 'My VPN').toString(), 'config': config};
  }

  /// Removes one of this device's playlists. From the TV itself no PIN is needed (it proves it is
  /// this TV with its hardware id); where there is no hardware id (browser, iPhone, Samsung / LG)
  /// a locked playlist needs its PIN: then a BackendException with code b1g_pin_required comes.
  static Future<String> deletePlaylist(int id, {String pin = ''}) async {
    if (!registered && !await ensureRegistered()) {
      throw BackendException('No connection to the server.');
    }
    var hwid = '';
    try {
      hwid = registrationIds(await _device.invokeMethod<dynamic>('deviceIds'))['hwid'] ?? '';
    } catch (_) {}
    final body = {
      'device_id': deviceId,
      'pairing_code': pairingCode,
      'playlist_id': id,
      if (hwid.isNotEmpty) 'hwid': hwid,
      if (pin.isNotEmpty) 'current_pin': pin,
    };
    dynamic data;
    try {
      data = await _post('/device/playlist-delete', body);
    } on BackendException catch (e) {
      // An older website without this address: the website's own delete (PIN for locked ones).
      if (e.statusCode != 404 || e.code == 'b1g_no_device' || e.code == 'b1g_bad_pair') rethrow;
      data = await _post('/public/playlist-delete', body);
    }
    final m = data is Map ? (data['message'] ?? '').toString() : '';
    return m.isEmpty ? 'Playlist removed.' : m;
  }

  /// The website's daily lists of the streaming services' titles (for the Netflix / Prime / HBO…
  /// boxes): {service id: {movie: [[title, year], …], tv: […]}}. Empty when the website has none
  /// (no TMDB key set there, or an older plugin).
  static Future<Map<String, dynamic>> streamingLists() async {
    try {
      final data = await _get('/app/streaming');
      final s = data is Map ? data['services'] : null;
      return s is Map<String, dynamic> ? s : <String, dynamic>{};
    } on BackendException catch (e) {
      if (e.statusCode == 404) return <String, dynamic>{};
      rethrow;
    }
  }

  /// The website's demo playlist (Lite Player › Demo playlist), known after [playlists].
  static BPlaylist? demo;

  static Future<List<BPlaylist>> playlists() async {
    if (!registered && !await ensureRegistered()) {
      throw BackendException('No connection to the server.');
    }
    final data =
        await _get('/device/playlists?device_id=$deviceId&pairing_code=$pairingCode');
    await _storeStatus(data['device']);
    // The demo set on the website ("Watch the demo" on the first screen), null when none.
    demo = BPlaylist.fromJson(data['demo']);
    final out = <BPlaylist>[];
    final raw = data['playlists'];
    if (raw is List) {
      for (final j in raw) {
        final pl = BPlaylist.fromJson(j);
        if (pl != null) out.add(pl);
      }
    }
    return out;
  }
}
