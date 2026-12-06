import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

import 'backend.dart';
import 'store.dart';
import 'theme.dart';

/// Keeps the customer's favourites and hidden channels the same on all their devices that use the
/// same playlist account. The website only sees a hash of the account (no name, no password).
///
/// A change on this device is sent a few seconds later. The website's copy is read when the app
/// opens, when it comes back to the front and every 15 minutes. When both sides changed, nothing
/// is lost: the two lists are joined.
class CloudSync with WidgetsBindingObserver {
  CloudSync._();
  static final CloudSync _instance = CloudSync._();
  static bool _started = false;
  static bool _busy = false;
  static Timer? _debounce;
  static Timer? _poll;

  /// A line for Settings: when it last worked, or what went wrong.
  static String note = '';
  static DateTime? lastOk;

  static bool get active =>
      Store.cloudSync &&
      (Backend.features['sync'] == true) &&
      Backend.configured &&
      Store.loggedIn &&
      Store.profileId == 'main' &&
      Store.syncIdentity.isNotEmpty;

  static String get _key => sha256.convert(utf8.encode('lite-sync|${Store.syncIdentity}')).toString();

  static void start() {
    if (_started) {
      pull(); // the home screen opened again (another account, a new login)
      return;
    }
    _started = true;
    Store.onSyncChange = _changed;
    WidgetsBinding.instance.addObserver(_instance);
    _poll = Timer.periodic(const Duration(minutes: 15), (_) => pull());
    pull();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) pull();
  }

  static void _changed() {
    if (!active) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), push);
  }

  /// Reads the website's copy and joins it with this device. [now]: from "Sync now" in Settings.
  static Future<void> pull({bool now = false}) async {
    if (!active || _busy) return;
    _busy = true;
    try {
      final d = await Backend.liteGet('/lite/sync?k=$_key');
      final found = d['found'] == true;
      final rev = int.tryParse('${d['rev']}') ?? 0;
      if (!found) {
        if (Store.syncHasData) await _send();
      } else if (rev != Store.syncRev) {
        final data = jsonDecode('${d['data']}');
        if (data is Map<String, dynamic>) {
          final merge = Store.syncDirty || (Store.syncRev == 0 && Store.syncHasData);
          Store.syncApply(data, merge: merge);
          Store.setSyncRev(rev);
          if (merge) await _send();
        }
      } else if (Store.syncDirty) {
        await _send();
      }
      lastOk = DateTime.now();
      note = '';
      log('sync ok');
    } catch (e) {
      note = 'Could not reach the website.';
      log('sync failed: ${e.runtimeType}');
    } finally {
      _busy = false;
    }
  }

  /// Sends this device's lists to the website.
  static Future<void> push() async {
    if (!active) return;
    if (_busy) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 3), push);
      return;
    }
    _busy = true;
    try {
      await _send();
      lastOk = DateTime.now();
      note = '';
    } catch (e) {
      note = 'Could not reach the website.';
      log('sync push failed: ${e.runtimeType}');
    } finally {
      _busy = false;
    }
  }

  static Future<void> _send() async {
    final d = await Backend.litePost('/lite/sync', {
      'k': _key,
      'data': jsonEncode(Store.syncSnapshot()),
    });
    final rev = int.tryParse('${d['rev']}') ?? 0;
    if (rev > 0) Store.setSyncRev(rev);
    Store.setSyncDirty(false);
  }
}
