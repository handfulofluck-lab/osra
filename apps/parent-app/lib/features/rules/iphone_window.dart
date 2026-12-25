import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../providers/family_provider.dart';

/// Which phones the child has, by the platform the server knows. Never by an empty app list: an Android phone that
/// hasn't reported its apps yet must keep its page.
({bool iphone, bool android, bool none}) childPhones(WidgetRef ref, String childId) {
  final platforms = {
    for (final d in ref.watch(familyProvider).valueOrNull?.devicesFor(childId) ?? const <Device>[]) d.platform,
  };
  return (iphone: platforms.contains('ios'), android: platforms.contains('android'), none: platforms.isEmpty);
}

/// #1627: iOS refuses a window shorter than 15 minutes. An end before the start runs past midnight.
bool iphoneWindowTooShort(TimeOfDay start, TimeOfDay end) =>
    (end.hour * 60 + end.minute - start.hour * 60 - start.minute) % (24 * 60) < 15;

/// #1627: what a saved routine does on an iPhone. One saved before the parent was asked blocks everything there only
/// when it has always-allowed apps.
bool routineBlocksIphone(Routine routine) => routine.blocksIphone ?? routine.allowedApps.isNotEmpty;

/// #1627: the parent's yes for one window on an iPhone. It says what the iPhone does either way, because school hours
/// and routines saved before this switch never blocked it.
class IphoneWindowSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String onText;
  final String offText;
  final bool tooShort;

  const IphoneWindowSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    required this.onText,
    required this.offText,
    required this.tooShort,
  });

  @override
  Widget build(BuildContext context) {
    final error = value && tooShort;
    // The sentence stands below the row, at full width: beside the switch, large text broke its long words. A screen
    // reader still hears title and sentence together.
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.l10n.iphoneWindowTitle),
            value: value,
            onChanged: onChanged,
          ),
          // A tap on the sentence turns the switch too, as in any other row.
          InkWell(
            excludeFromSemantics: true,
            onTap: onChanged == null ? null : () => onChanged!(!value),
            child: Text(
              error ? context.l10n.iphoneWindowTooShort : (value ? onText : offText),
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: error ? Theme.of(context).colorScheme.error : null),
            ),
          ),
        ],
      ),
    );
  }
}
