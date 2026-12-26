import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/content_provider.dart';
import '../../theme/app_tokens.dart';
import '../content/search_safety_screen.dart'
    show searchEngineIcon, searchSeverityColor;
import '../social/quoted_message_text.dart';
import 'alert_detail_screen.dart' show formatAlertLocalTime;
import 'message_time.dart';

/// Whether [alert] is a server-issued flagged-search alert (`bodyKey: alertBodySearchFlagged`).
bool isFlaggedSearchAlert(Alert alert) =>
    alert.metadata['bodyKey'] == 'alertBodySearchFlagged';

/// Grouped-search revision of a flagged-search alert. The server advances `flaggedCount`,
/// `latestSourceEventId`, `sourceEventIds` and `lastActivityAt` each time it groups a newer
/// search under the same alert, so any change here means the linked search words changed.
String searchAlertRevision(Alert alert) {
  final m = alert.metadata;
  final ids = m['sourceEventIds'];
  return [
    m['flaggedCount'],
    m['latestSourceEventId'],
    ids is List ? ids.length : null,
    m['lastActivityAt'],
  ].map((v) => v?.toString() ?? '').join('|');
}

/// Human-friendly display label for a search engine or source key
/// (`google` -> `Google`, `google_app` -> localized "Google app", `in_app` -> localized "In-app search",
/// `web` -> localized "Browser").
String formatSearchEngineLabel(String raw, AppLocalizations l10n) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return l10n.searchSafetyEngineFallback;
  return switch (trimmed.toLowerCase()) {
    'google' => 'Google',
    'google_app' => l10n.searchSourceGoogleApp,
    'youtube' => 'YouTube',
    'bing' => 'Bing',
    'duckduckgo' => 'DuckDuckGo',
    'yahoo' => 'Yahoo',
    'yandex' => 'Yandex',
    'ecosia' => 'Ecosia',
    'brave' => 'Brave',
    'startpage' => 'Startpage',
    'baidu' => 'Baidu',
    'whatsapp' => 'WhatsApp',
    'instagram' => 'Instagram',
    'tiktok' => 'TikTok',
    'snapchat' => 'Snapchat',
    'twitter' => 'X',
    'discord' => 'Discord',
    'line' => 'LINE',
    'telegram' => 'Telegram',
    'reddit' => 'Reddit',
    'messenger' => 'Messenger',
    'facebook' => 'Facebook',
    'in_app' => l10n.searchSourceInApp,
    'web' => l10n.searchSourceBrowser,
    _ => trimmed[0].toUpperCase() + trimmed.substring(1),
  };
}

/// "Recorded by OSRA …" for a search that reached OSRA long after it was made, otherwise null. It says why an old search
/// gives an alert now.
String? searchRecordedLine(
  SearchEventItem? item, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final searchedAt = item?.searchedAt;
  final recordedAt = item?.createdAt;
  if (searchedAt == null ||
      recordedAt == null ||
      recordedAt.difference(searchedAt.at) <= kLateMessageAfter) {
    return null;
  }
  return formatAlertLocalTime(recordedAt, l10n: l10n, localeName: localeName, now: now);
}

/// The time on the card of one search. Null when the head of the alert says the same time already, within a minute.
String? _searchCardTime(
  Alert alert,
  SearchEventItem item,
  BuildContext context,
  DateTime Function()? nowProvider,
) {
  final l10n = context.l10n;
  final localeName = context.localeName;
  final now = nowProvider?.call();
  final searchedAt = item.searchedAt;
  if (searchedAt == null) {
    return item.createdAt == null
        ? null
        : formatAlertLocalTime(item.createdAt!, l10n: l10n, localeName: localeName, now: now);
  }
  final head = alert.newestMessage;
  if (head != null && head.at.difference(searchedAt.at).abs() <= const Duration(minutes: 1)) {
    return null;
  }
  return [
    formatMessageTime(searchedAt, l10n: l10n, localeName: localeName, now: now),
    searchRecordedLine(item, l10n: l10n, localeName: localeName, now: now),
  ].nonNulls.join('\n');
}

/// #1517: In-app alert detail section displaying the vault-decrypted search words for a flagged-search
/// alert, including any later searches throttled inside the same 5-minute window.
class SearchAlertWordsSection extends ConsumerWidget {
  final Alert alert;
  final DateTime Function()? nowProvider;

  const SearchAlertWordsSection({
    super.key,
    required this.alert,
    this.nowProvider,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final searchKey = (alertId: alert.id, revision: searchAlertRevision(alert));
    final searchesAsync = ref.watch(alertSearchEventsProvider(searchKey));

    return searchesAsync.when(
      loading: () => Card(
        key: const ValueKey('searchAlertWordsLoading'),
        color: tokens.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          side: BorderSide(color: tokens.border),
        ),
        child: const Padding(
          padding: EdgeInsets.all(AppSpace.lg),
          child: Center(child: CircularProgressIndicator()),
        ),
      ),
      error: (err, _) {
        final permError = ReadPermissionRequired.isRefusal(err);
        return Card(
          key: ValueKey(
            permError ? 'searchAlertWordsNoPermission' : 'searchAlertWordsError',
          ),
          color: tokens.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: tokens.border),
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  friendlyErrorText(l10n, err, () => l10n.searchSafetyLoadFailed),
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: tokens.onSurface),
                ),
                if (!permError) ...[
                  const SizedBox(height: AppSpace.md),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FilledButton.tonal(
                      key: const ValueKey('searchAlertWordsRetry'),
                      onPressed: () =>
                          ref.invalidate(alertSearchEventsProvider(searchKey)),
                      child: Text(l10n.retry),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
      data: (items) {
        if (items.isEmpty) {
          return Card(
            key: const ValueKey('searchAlertWordsUnavailable'),
            color: tokens.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              side: BorderSide(color: tokens.border),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.lg),
              child: Text(
                l10n.searchAlertWordsUnavailable,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: tokens.onSurfaceVariant),
              ),
            ),
          );
        }

        final primary = items.first;
        final others = items.length > 1 ? items.sublist(1) : const <SearchEventItem>[];
        final primaryEngine = formatSearchEngineLabel(primary.engine, l10n);
        final primaryTime = _searchCardTime(alert, primary, context, nowProvider);
        final primarySev = searchSeverityColor(primary.severity, context);
        final primaryText = primary.query.trim().isEmpty
            ? l10n.searchSafetyEmptyQuery
            : primary.query;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              key: const ValueKey('searchAlertWordsCard'),
              color: tokens.surfaceContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
                side: BorderSide(color: tokens.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(searchEngineIcon(primary.engine),
                            color: primarySev, size: 18),
                        Text(
                          // The time says "Searched" already, here or in the head of the alert.
                          primary.searchedAt != null
                              ? firstStrongIsolate(primaryEngine)
                              : '${l10n.searchAlertSearchedLabel} · ${firstStrongIsolate(primaryEngine)}',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: tokens.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (primaryTime != null)
                          Text(
                            primaryTime,
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: tokens.onSurfaceVariant),
                          ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.sm),
                    QuotedMessageText(
                      primaryText,
                      selectable: true,
                      key: const ValueKey('searchAlertPrimaryQuery'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: tokens.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (primary.concernTypes.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.sm),
                      Wrap(
                        spacing: AppSpace.xs,
                        runSpacing: AppSpace.xs,
                        children: [
                          for (final tag in primary.concernTypes)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              backgroundColor:
                                  primarySev.withValues(alpha: 0.14),
                              side: BorderSide(
                                  color: primarySev.withValues(alpha: 0.35)),
                              label: Text(
                                l10n.searchRiskCategory(tag),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: tokens.severityText(primary.severity),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AppSpace.sm),
                    Text(
                      l10n.p15CanBeWrong,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: tokens.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            if (others.isNotEmpty) ...[
              const SizedBox(height: AppSpace.md),
              Text(
                l10n.searchAlertMoreSearches(others.length),
                key: const ValueKey('searchAlertMoreHeader'),
                style: theme.textTheme.titleSmall?.copyWith(
                  color: tokens.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              for (final item in others)
                _AdditionalSearchRow(
                  item: item,
                  time: _searchCardTime(alert, item, context, nowProvider),
                ),
            ],
            if (alert.childId.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('searchAlertOpenHistory'),
                  onPressed: () =>
                      context.push('/child/${alert.childId}/searches'),
                  icon: const Icon(Icons.search, size: 18),
                  label: Text(l10n.searchSafetyTitle),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _AdditionalSearchRow extends StatelessWidget {
  final SearchEventItem item;
  final String? time;

  const _AdditionalSearchRow({
    required this.item,
    required this.time,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final sev = searchSeverityColor(item.severity, context);
    final engine = formatSearchEngineLabel(item.engine, l10n);
    final queryText = item.query.trim().isEmpty
        ? l10n.searchSafetyEmptyQuery
        : item.query;

    return Card(
      key: ValueKey('searchAlertItem-${item.id}'),
      margin: const EdgeInsets.only(bottom: AppSpace.xs),
      color: tokens.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: tokens.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(searchEngineIcon(item.engine), color: sev, size: 16),
                Text(
                  firstStrongIsolate(engine),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (time != null)
                  Text(
                    time!,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: tokens.onSurfaceVariant),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            QuotedMessageText(
              queryText,
              selectable: true,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: tokens.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (item.concernTypes.isNotEmpty) ...[
              const SizedBox(height: AppSpace.xs),
              Wrap(
                spacing: AppSpace.xs,
                runSpacing: AppSpace.xs,
                children: [
                  for (final tag in item.concernTypes)
                    Chip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(
                        l10n.searchRiskCategory(tag),
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
