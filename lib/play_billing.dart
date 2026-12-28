import 'package:flutter/foundation.dart';

/// One thing the customer can buy through Google Play (price text comes from Google Play).
class PlayOffer {
  const PlayOffer(this.id, this.price);
  final String id;
  final String price;
  bool get lifetime => id == PlayBilling.lifetimeId;
}

/// Google Play Billing. In every build except the Google Play one this is an empty stub, so those
/// builds (APK, Fire TV, Windows, iPhone ...) carry no billing code at all. The Play workflow
/// replaces this file with play_extra/play_billing.dart and adds the in_app_purchase package.
class PlayBilling {
  static const yearId = 'licence_1year';
  static const lifetimeId = 'licence_lifetime';

  /// Offers with Google's own prices; empty until Google Play answered.
  static final ValueNotifier<List<PlayOffer>> offers = ValueNotifier<List<PlayOffer>>(const []);

  /// What happened last, for the screen ('' = nothing to say).
  static final ValueNotifier<String> message = ValueNotifier<String>('');

  static bool get supported => false;

  static Future<void> start() async {}

  static Future<void> buy(String id) async {}
}
