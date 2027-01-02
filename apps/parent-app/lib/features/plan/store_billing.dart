import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:url_launcher/url_launcher.dart';

import 'family_plan.dart';

/// The one plan, paid monthly or yearly. Both stores use the same two product ids; the price of each lives in
/// the store and is read at run time, never written here.
enum PlanPeriod {
  monthly('com.osratech.family.monthly'),
  yearly('com.osratech.family.yearly');

  const PlanPeriod(this.productId);
  final String productId;

  /// The day a plan bought on [day] renews for the first time: one month or one year later, and the last day of a
  /// shorter month. The store's own sheet is what counts.
  DateTime firstRenewal(DateTime day) {
    final months = this == PlanPeriod.monthly ? 1 : 12;
    final lastDay = DateTime(day.year, day.month + months + 1, 0);
    return lastDay.day < day.day ? lastDay : DateTime(day.year, day.month + months, day.day);
  }
}

@immutable
class PlanOffer {
  const PlanOffer({required this.period, required this.price, this.details});

  final PlanPeriod period;

  /// As the store formats it for this buyer, currency included.
  final String price;
  final ProductDetails? details;
}

enum StorePurchaseStatus { paid, restored, pending, cancelled, failed }

@immutable
class StorePurchase {
  const StorePurchase({required this.status, this.productId = '', this.proof = '', this.details});

  final StorePurchaseStatus status;
  final String productId;

  /// What the server checks: Play's purchase token, or Apple's signed transaction. Never logged.
  final String proof;
  final PurchaseDetails? details;
}

/// The store on this phone. Tests replace it, so no row can open a real purchase sheet.
abstract class StoreBilling {
  PlanStore get store;

  /// Everything the store reports: a purchase just made, one that cleared late, one restored.
  Stream<List<StorePurchase>> get purchases;

  /// Empty when the store cannot sell right now.
  Future<List<PlanOffer>> offers();

  /// Opens the store's own sheet. False when it did not open. The result arrives on [purchases].
  Future<bool> buy(PlanOffer offer, {required String accountId});

  /// Asks the store what this account already owns. Never opens a sheet and never charges.
  Future<void> restore();

  /// The server has recorded this purchase, so the store may stop offering it.
  Future<void> finish(StorePurchase purchase);

  /// The store's own page for changing a payment method or cancelling.
  Future<bool> manage();
}

/// The App Store takes the family's id as a UUID: the same 32 hex digits, with dashes.
String appAccountToken(String accountId) => [
      accountId.substring(0, 8),
      accountId.substring(8, 12),
      accountId.substring(12, 16),
      accountId.substring(16, 20),
      accountId.substring(20),
    ].join('-');

class DeviceStoreBilling implements StoreBilling {
  DeviceStoreBilling(this.store, {InAppPurchase? iap}) : _iap = iap ?? InAppPurchase.instance;

  final InAppPurchase _iap;

  @override
  final PlanStore store;

  @override
  Stream<List<StorePurchase>> get purchases =>
      _iap.purchaseStream.map((list) => [for (final purchase in list) _read(purchase)]);

  static StorePurchase _read(PurchaseDetails purchase) => StorePurchase(
        status: switch (purchase.status) {
          PurchaseStatus.purchased => StorePurchaseStatus.paid,
          PurchaseStatus.restored => StorePurchaseStatus.restored,
          PurchaseStatus.pending => StorePurchaseStatus.pending,
          PurchaseStatus.canceled => StorePurchaseStatus.cancelled,
          PurchaseStatus.error => StorePurchaseStatus.failed,
        },
        productId: purchase.productID,
        proof: purchase.verificationData.serverVerificationData,
        details: purchase,
      );

  @override
  Future<List<PlanOffer>> offers() async {
    if (!await _iap.isAvailable()) return const [];
    final found = await _iap.queryProductDetails({for (final period in PlanPeriod.values) period.productId});
    return [
      for (final period in PlanPeriod.values)
        for (final details in found.productDetails)
          if (details.id == period.productId && _isBasePlan(details))
            PlanOffer(period: period, price: details.price, details: details),
    ];
  }

  /// Play lists a product once per offer. Only the plain plan is sold here, so the price shown is the price
  /// charged; a trial or an introductory price needs its own terms on the screen first.
  static bool _isBasePlan(ProductDetails details) {
    if (details is! GooglePlayProductDetails) return true;
    final index = details.subscriptionIndex;
    if (index == null) return false;
    return details.productDetails.subscriptionOfferDetails?[index].offerId == null;
  }

  @override
  Future<bool> buy(PlanOffer offer, {required String accountId}) => _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(
          productDetails: offer.details!,
          applicationUserName: store == PlanStore.appStore ? appAccountToken(accountId) : accountId,
        ),
      );

  @override
  Future<void> restore() => _iap.restorePurchases();

  @override
  Future<void> finish(StorePurchase purchase) async {
    final details = purchase.details;
    // Play's purchase is acknowledged by the server, only once it has given the plan.
    if (store == PlanStore.appStore && details != null) await _iap.completePurchase(details);
  }

  @override
  Future<bool> manage() async {
    try {
      return await launchUrl(
        store == PlanStore.appStore
            ? Uri.https('apps.apple.com', '/account/subscriptions')
            : Uri.https(
                'play.google.com', '/store/account/subscriptions', {'package': 'com.osratech.osraparent'}),
        mode: LaunchMode.externalApplication,
      );
    } on PlatformException {
      return false;
    }
  }
}

final storeBillingProvider = Provider<StoreBilling>(
  (ref) => DeviceStoreBilling(Platform.isIOS ? PlanStore.appStore : PlanStore.googlePlay),
);

/// What the store sells to this buyer, at the store's own prices.
final planOffersProvider = FutureProvider.autoDispose<List<PlanOffer>>(
  (ref) => ref.watch(storeBillingProvider).offers(),
);
