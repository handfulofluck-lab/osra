import 'package:flutter/material.dart';

import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import 'timezone_catalog.dart';

/// The city/offset picker used wherever a parent chooses a time zone. Lifted
/// out of the digest preferences screen unchanged (same labels, same search
/// rules) so P-22's family time zone and the digest's send zone cannot drift
/// apart.
class TimezonePickerSheet extends StatefulWidget {
  final String title;
  final String searchHint;
  final String emptyText;
  final String? currentId;
  final List<TimezoneOption> options;

  /// The digest screen's tests and instrumentation read this key; callers that
  /// are not the digest screen pass their own.
  final Key searchKey;

  const TimezonePickerSheet({
    super.key,
    required this.title,
    required this.searchHint,
    required this.emptyText,
    required this.currentId,
    required this.options,
    this.searchKey = const ValueKey('digestTimezoneSearch'),
  });

  @override
  State<TimezonePickerSheet> createState() => _TimezonePickerSheetState();
}

class _TimezonePickerSheetState extends State<TimezonePickerSheet> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = Localizations.localeOf(context).languageCode;
    final filtered = [
      for (final tz in widget.options)
        if (tz.matches(_query, languageCode: lang)) tz,
    ];
    final maxHeight = MediaQuery.sizeOf(context).height * 0.75;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.lg, AppSpace.lg, AppSpace.sm),
              child: Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
              child: FittingLabel(
                label: widget.searchHint,
                iconsInField: 1,
                builder: (context, label) => TextField(
                  key: widget.searchKey,
                  controller: _search,
                  autofocus: false,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: label,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpace.xl),
                      child: Center(child: Text(widget.emptyText)),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (_, index) {
                        final opt = filtered[index];
                        final selected = opt.id == widget.currentId;
                        final lang = Localizations.localeOf(context).languageCode;
                        return ListTile(
                          title: Text(opt.labelFor(lang)),
                          trailing: selected ? const Icon(Icons.check) : null,
                          selected: selected,
                          onTap: () => Navigator.of(context).pop(opt.id),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
