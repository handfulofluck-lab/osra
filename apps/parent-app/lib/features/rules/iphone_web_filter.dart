import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// What an iPhone's web filter can do (#2288, ADR-0042 D8): Apple's own adult filter for one category, the sites a
/// parent adds, and no other category. The phone reports the adult filter itself; an older OSRA Kids doesn't.
const kIphoneAdultCategory = 'pornography';

bool _isIphone(Device d) => d.platform == 'ios';

bool blocksAdultSitesOnIphone(Device d) => _isIphone(d) && d.setup?.iphoneWebFilter != null;

bool hasOnlyIphones(List<Device> devices) => devices.isNotEmpty && devices.every(_isIphone);

/// One line for each iPhone that reports the adult filter, above the list of categories.
class IphoneWebFilterLines extends StatelessWidget {
  final List<Device> devices;

  const IphoneWebFilterLines({super.key, required this.devices});

  @override
  Widget build(BuildContext context) => _Lines(
        color: context.tokens.onSurface,
        lines: [
          for (final d in devices)
            if (blocksAdultSitesOnIphone(d)) context.l10n.webFilterIphoneCan(isolateDeviceLabel(d.effectiveName.trim())),
        ],
      );
}

/// Under a list of [count] sites: each iPhone that is too small for it. The rest of the list has no effect there.
class IphoneSiteLimitLines extends StatelessWidget {
  final List<Device> devices;
  final int count;
  final bool allowed;

  const IphoneSiteLimitLines({super.key, required this.devices, required this.count, required this.allowed});

  @override
  Widget build(BuildContext context) => _Lines(
        color: context.tokens.warn,
        lines: [
          for (final d in devices)
            if (d.setup?.iphoneWebFilter case final filter?)
              if (allowed ? filter.maxAllowedSites : filter.maxBlockedSites case final max when count > max)
                context.l10n.webSitesFirstOnly(max, isolateDeviceLabel(d.effectiveName.trim())),
        ],
      );
}

class _Lines extends StatelessWidget {
  final List<String> lines;
  final Color color;

  const _Lines({required this.lines, required this.color});

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: AppSpace.xs),
              child: Text(line, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color)),
            ),
        ],
      );
}
