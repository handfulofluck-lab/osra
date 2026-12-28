import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/play_protect_update_card.dart' show showsFullChildHelp;
import 'iphone_web_filter.dart';

/// The optional web-filter categories a parent can choose here. Karim, 25 Dec: they belong to OSRA Kids Full,
/// so only a build that goes with Full (`--dart-define=OSRA_FULL_CHILD_HELP=true`) offers them, and a store
/// build stops with that switch on.
///
/// One that is already [stored] for this child is listed in every build: a parent can always see and switch off
/// what was turned on before.
List<String> offeredOptionalCategories(List<String> stored) => [
      for (final c in kOptionalWebCategories)
        if (showsFullChildHelp || stored.contains(c)) c,
    ];

/// OSRA Kids from Google Play leaves the optional categories out, and on an iPhone OSRA Kids can't block them.
/// A phone that never reported its edition may block them.
bool _neverBlocksOptional(Device d) => d.hasStoreEdition || d.platform == 'ios';

/// The child's phones where [category] has no effect although it is switched on. A phone whose edition we don't
/// know isn't named.
///
/// The adult category names an iPhone only for a child who has nothing but iPhones (#2288): beside another device the
/// banner above says which phone isn't blocking yet.
List<String> phonesNotBlocking(String category, List<Device> devices) => [
      for (final d in devices)
        if (kOptionalWebCategories.contains(category)
            ? _neverBlocksOptional(d)
            : category == kIphoneAdultCategory && hasOnlyIphones(devices) && !blocksAdultSitesOnIphone(d))
          d.effectiveName.trim(),
    ];

/// True when [category] is one that no iPhone can block and the child has nothing but iPhones. The optional ones
/// have their own line, [NotBlockedOnNote].
bool notOnIphone(String category, List<Device> devices) =>
    category != kIphoneAdultCategory && !kOptionalWebCategories.contains(category) && hasOnlyIphones(devices);

/// True when a row must not call [category] blocked: none of the child's devices blocks it, or, for the adult
/// category, one of a child's iPhones doesn't.
bool notCalledBlocked(String category, List<Device> devices) => kOptionalWebCategories.contains(category)
    ? devices.isNotEmpty && devices.every(_neverBlocksOptional)
    : notOnIphone(category, devices) || phonesNotBlocking(category, devices).isNotEmpty;

/// One line per phone in [phones], under a category that is switched on.
class NotBlockedOnNote extends StatelessWidget {
  final String category;
  final List<String> phones;

  NotBlockedOnNote({required this.category, required this.phones}) : super(key: ValueKey('not-blocked-on-$category'));

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final phone in phones)
            Text(
              context.l10n.webCategoryNotBlockedOn(isolateDeviceLabel(phone)),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.warn),
            ),
        ],
      );
}
