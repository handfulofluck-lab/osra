import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/play_protect_update_card.dart' show showsFullChildHelp;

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
List<String> phonesNotBlocking(String category, List<Device> devices) => [
      if (kOptionalWebCategories.contains(category))
        for (final d in devices)
          if (_neverBlocksOptional(d)) d.effectiveName.trim(),
    ];

/// True when none of the child's devices blocks [category], so a row must not call it blocked.
bool blockedNowhere(String category, List<Device> devices) =>
    kOptionalWebCategories.contains(category) && devices.isNotEmpty && devices.every(_neverBlocksOptional);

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
              context.l10n.webCategoryNotBlockedOn(ltrIsolate(phone)),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.tokens.warn),
            ),
        ],
      );
}
