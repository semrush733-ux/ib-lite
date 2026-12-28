import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

import 'backend.dart';

/// One thing the customer can buy through Google Play (price text comes from Google Play).
class PlayOffer {
  const PlayOffer(this.id, this.price);
  final String id;
  final String price;
  bool get lifetime => id == PlayBilling.lifetimeId;
}

/// Google Play Billing, used only in the Google Play build (the Play workflow copies this file to
/// lib/play_billing.dart). A purchase is never trusted by the app: the website checks the purchase
/// token with Google, switches the licence on, and only then is the purchase closed. If the
/// website does not answer, the purchase stays open and is delivered again at the next start
/// (Google refunds a purchase that is not closed within 3 days).
class PlayBilling {
  static const yearId = 'licence_1year';
  static const lifetimeId = 'licence_lifetime';

  static final ValueNotifier<List<PlayOffer>> offers = ValueNotifier<List<PlayOffer>>(const []);
  static final ValueNotifier<String> message = ValueNotifier<String>('');

  static bool _started = false;
  static bool _ok = false;
  static bool _checking = false;
  static final Map<String, ProductDetails> _details = {};
  static StreamSubscription<List<PurchaseDetails>>? _sub;

  static bool get supported => _ok;

  static Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      final iap = InAppPurchase.instance;
      _ok = await iap.isAvailable();
      if (!_ok) return;
      _sub = iap.purchaseStream.listen(_onPurchases, onError: (_) {});
      final r = await iap.queryProductDetails({yearId, lifetimeId});
      for (final d in r.productDetails) {
        _details[d.id] = d;
      }
      offers.value = [
        for (final id in const [yearId, lifetimeId])
          if (_details[id] != null) PlayOffer(id, _details[id]!.price),
      ];
    } catch (_) {
      _ok = false;
    }
  }

  static Future<void> buy(String id) async {
    final d = _details[id];
    if (d == null) {
      message.value = 'This is not available right now. Please try again later.';
      return;
    }
    message.value = '';
    try {
      final p = PurchaseParam(productDetails: d);
      if (id == yearId) {
        await InAppPurchase.instance.buyConsumable(purchaseParam: p, autoConsume: false);
      } else {
        await InAppPurchase.instance.buyNonConsumable(purchaseParam: p);
      }
    } catch (_) {
      message.value = 'The payment could not be started. Please try again.';
    }
  }

  static Future<void> _onPurchases(List<PurchaseDetails> list) async {
    if (_checking) return;
    _checking = true;
    try {
      for (final p in list) {
        if (p.productID != yearId && p.productID != lifetimeId) continue;
        switch (p.status) {
          case PurchaseStatus.pending:
            message.value = 'Waiting for the payment ...';
          case PurchaseStatus.canceled:
            message.value = '';
          case PurchaseStatus.error:
            message.value = 'The payment did not complete.';
            if (p.pendingCompletePurchase) await InAppPurchase.instance.completePurchase(p);
          case PurchaseStatus.purchased:
          case PurchaseStatus.restored:
            message.value = 'Checking your payment ...';
            final err = await Backend.playVerify(p.productID, p.verificationData.serverVerificationData);
            if (err != null) {
              message.value = err;
              break;
            }
            try {
              if (p.productID == yearId) {
                await InAppPurchase.instance
                    .getPlatformAddition<InAppPurchaseAndroidPlatformAddition>()
                    .consumePurchase(p);
              } else if (p.pendingCompletePurchase) {
                await InAppPurchase.instance.completePurchase(p);
              }
            } catch (_) {}
            message.value = 'Activated. Thank you!';
        }
      }
    } finally {
      _checking = false;
    }
  }
}
