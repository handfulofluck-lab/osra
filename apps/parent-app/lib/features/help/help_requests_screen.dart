import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart' show apiClientProvider;
import '../../providers/help_requests_provider.dart';
import '../../theme/app_tokens.dart';
import 'help_requests_card.dart';

String formatHelpRequestTime(DateTime at, String locale) {
  final resolved = DateFormat.localeExists(locale) ? locale : 'en';
  return firstStrongIsolate(normalizeDigits(DateFormat.yMMMd(resolved).add_Hm().format(at.toLocal())));
}

/// Every message this parent may still read, newest first, without the text.
class HelpRequestsScreen extends ConsumerWidget {
  const HelpRequestsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final opened = ref.watch(helpRequestsOpenedProvider);
    final list = ref.watch(helpRequestsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.helpRequestsTitle)),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(helpRequestsProvider);
          try {
            await ref.read(helpRequestsProvider.future);
          } catch (_) {}
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: list.when(
            skipLoadingOnRefresh: true,
            loading: () => const [
              Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator())),
            ],
            error: (_, __) => [
              _LoadFailed(text: l10n.helpRequestsLoadFailed, onRetry: () => ref.invalidate(helpRequestsProvider)),
            ],
            data: (items) => [
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(AppSpace.xl),
                  child: Text(l10n.helpRequestsEmpty, textAlign: TextAlign.center),
                ),
              for (final item in items)
                ListTile(
                  key: ValueKey('helpRequest-${item.id}'),
                  leading: Icon(opened.contains(item.id) ? Icons.chat_bubble_outline : Icons.mark_chat_unread_outlined),
                  title: Text(
                    helpRequestTitle(l10n, item),
                    // The icon and the bold text say nothing to a screen reader.
                    semanticsLabel:
                        opened.contains(item.id) ? null : '${l10n.helpRequestNew}. ${helpRequestTitle(l10n, item)}',
                    style: opened.contains(item.id) ? null : const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(formatHelpRequestTime(item.createdAt, l10n.localeName)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/help-requests/${Uri.encodeComponent(item.id)}'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One message. The text is read from the server each time and is not kept on the phone.
class HelpRequestScreen extends ConsumerStatefulWidget {
  final String id;
  const HelpRequestScreen({super.key, required this.id});

  @override
  ConsumerState<HelpRequestScreen> createState() => _HelpRequestScreenState();
}

class _HelpRequestScreenState extends ConsumerState<HelpRequestScreen> {
  bool _deleting = false;
  bool _deleteFailed = false;

  Future<void> _delete() async {
    final l10n = context.l10n;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.helpRequestDeleteTitle),
        content: Text(l10n.helpRequestDeleteBody),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l10n.cancel)),
          TextButton(
            key: const ValueKey('helpRequestDeleteConfirm'),
            style: TextButton.styleFrom(foregroundColor: Theme.of(dialog).colorScheme.error),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.helpRequestDeleteNow),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() {
      _deleting = true;
      _deleteFailed = false;
    });
    var gone = false;
    try {
      final res = await ref.read(apiClientProvider).raw.delete('/v1/help-requests/${Uri.encodeComponent(widget.id)}');
      gone = res.data is Map && (res.data as Map)['deleted'] == true;
    } on DioException catch (e) {
      gone = e.response?.statusCode == 404; // someone else deleted it, or the child took it back
    } catch (_) {}
    if (!mounted) return;
    if (!gone) {
      setState(() {
        _deleting = false;
        _deleteFailed = true;
      });
      return;
    }
    ref.invalidate(helpRequestsProvider);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    ref.listen(helpRequestProvider(widget.id), (_, next) {
      if (next.valueOrNull == null) return;
      ref.read(helpRequestsOpenedProvider.notifier).markOpened(
            widget.id,
            listed: [...?ref.read(helpRequestsProvider).valueOrNull?.map((item) => item.id)],
          );
    });
    return Scaffold(
      appBar: AppBar(title: Text(l10n.helpRequestTitle)),
      body: ref.watch(helpRequestProvider(widget.id)).when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (_, __) => _LoadFailed(
                text: l10n.helpRequestLoadFailed, onRetry: () => ref.invalidate(helpRequestProvider(widget.id))),
            data: (found) => found == null
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpace.xl),
                    child: Text(l10n.helpRequestGone, textAlign: TextAlign.center),
                  )
                : ListView(
                    padding: const EdgeInsets.all(AppSpace.lg),
                    children: [
                      Text(helpRequestTitle(l10n, found.summary), style: theme.textTheme.titleLarge),
                      const SizedBox(height: AppSpace.xs),
                      Text(formatHelpRequestTime(found.summary.createdAt, l10n.localeName),
                          style: theme.textTheme.bodySmall),
                      const SizedBox(height: AppSpace.lg),
                      Text(
                        found.message,
                        key: const ValueKey('helpRequestMessage'),
                        style: theme.textTheme.bodyLarge,
                        // The child's own words decide the direction, whatever the app's language is.
                        textDirection: _directionOf(found.message) ?? Directionality.of(context),
                      ),
                      const SizedBox(height: AppSpace.xl),
                      Text(l10n.helpRequestReaders, style: theme.textTheme.bodySmall),
                      if (found.summary.deleteAfter case final at?) ...[
                        const SizedBox(height: AppSpace.xs),
                        Text(l10n.helpRequestDeletedOn(formatHelpRequestTime(at, l10n.localeName)),
                            style: theme.textTheme.bodySmall),
                      ],
                      const SizedBox(height: AppSpace.lg),
                      if (_deleteFailed) ...[
                        Text(l10n.helpRequestDeleteFailed, style: TextStyle(color: theme.colorScheme.error)),
                        const SizedBox(height: AppSpace.sm),
                      ],
                      OutlinedButton.icon(
                        key: const ValueKey('helpRequestDelete'),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(kMinInteractiveDimension, 48)),
                        onPressed: _deleting ? null : _delete,
                        icon: const Icon(Icons.delete_outline),
                        label: Text(l10n.helpRequestDeleteNow),
                      ),
                    ],
                  ),
          ),
    );
  }
}

/// The direction of the first letter that has one; null for digits and emoji only.
TextDirection? _directionOf(String text) {
  for (final rune in text.runes) {
    if ((rune >= 0x0590 && rune <= 0x08FF) || (rune >= 0xFB1D && rune <= 0xFEFC)) {
      if (rune >= 0x0660 && rune <= 0x0669 || rune >= 0x06F0 && rune <= 0x06F9) continue;
      return TextDirection.rtl;
    }
    if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A) || (rune >= 0xC0 && rune <= 0x024F)) {
      return TextDirection.ltr;
    }
  }
  return null;
}

class _LoadFailed extends StatelessWidget {
  final String text;
  final VoidCallback onRetry;
  const _LoadFailed({required this.text, required this.onRetry});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, textAlign: TextAlign.center),
            const SizedBox(height: AppSpace.md),
            OutlinedButton(onPressed: onRetry, child: Text(context.l10n.retry)),
          ],
        ),
      );
}
