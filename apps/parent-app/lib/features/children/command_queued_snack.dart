import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/family_provider.dart';

/// #1293: the "queued, not confirmed yet" snackbar is built from the POST answer (`{status: pending}`),
/// and it used to keep saying that for its whole life, even when the phone had already locked. A parent
/// looking at a locked phone read it as "not working".
///
/// This is the snackbar's content. It starts as [queuedText] and follows the command it was shown for
/// ([commandId], from the POST answer) through the device's command history, which the realtime
/// `command_acked` frame refreshes: once the phone acknowledges, the same snackbar reads "Confirmed by
/// device"; if the phone refuses, it reads the device card's failure line. #969's rule holds: it never
/// says confirmed before the ack.
/// How long the snackbar waits for the phone before it gives up and leaves (UI/UX Bureau, #1293).
const Duration kCommandSnackWait = Duration(seconds: 30);

/// How long the settled answer (confirmed or failed) stays readable before the snackbar leaves.
const Duration kCommandSnackSettledLinger = Duration(seconds: 4);

/// Shows the snackbar for a command the server just queued. It replaces any snackbar already up, so the
/// newest command is the one on screen; it waits up to [kCommandSnackWait] for the phone, shows the
/// answer for [kCommandSnackSettledLinger], and always dismisses on its own.
void showCommandQueuedSnackBar(
  BuildContext context, {
  required String deviceId,
  required Object? responseBody,
  required String queuedText,
}) {
  final messenger = ScaffoldMessenger.of(context);
  final commandId = CommandQueuedSnackText.commandIdOf(responseBody);
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? controller;
  var closed = false;
  messenger.removeCurrentSnackBar();
  controller = messenger.showSnackBar(
    SnackBar(
      // Without an id there is nothing to follow, so it behaves like any other snackbar.
      duration: commandId == null ? kCommandSnackSettledLinger : kCommandSnackWait,
      content: CommandQueuedSnackText(
        deviceId: deviceId,
        commandId: commandId,
        queuedText: queuedText,
        onSettledLingerOver: () {
          if (closed) return;
          // `close()` throws once the bar is already gone (#1558); gone is the outcome wanted.
          try {
            controller?.close();
          } catch (_) {}
        },
      ),
    ),
  );
  controller.closed.then((_) => closed = true);
}

class CommandQueuedSnackText extends ConsumerStatefulWidget {
  const CommandQueuedSnackText({
    super.key,
    required this.deviceId,
    required this.commandId,
    required this.queuedText,
    this.onSettledLingerOver,
  });

  final String deviceId;

  /// Null when the server's answer carried no id; the text then stays [queuedText].
  final String? commandId;
  final String queuedText;

  /// Called once, [kCommandSnackSettledLinger] after the command was confirmed or refused.
  final VoidCallback? onSettledLingerOver;

  /// The id of the command a `POST /v1/devices/:id/command` answer queued, if it names one.
  static String? commandIdOf(Object? responseBody) {
    if (responseBody is! Map) return null;
    final id = responseBody['id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  @override
  ConsumerState<CommandQueuedSnackText> createState() => _CommandQueuedSnackTextState();
}

class _CommandQueuedSnackTextState extends ConsumerState<CommandQueuedSnackText> {
  Timer? _linger;

  @override
  void dispose() {
    _linger?.cancel();
    super.dispose();
  }

  void _settled() {
    if (_linger != null) return;
    _linger = Timer(kCommandSnackSettledLinger, () => widget.onSettledLingerOver?.call());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final id = widget.commandId;
    String? status;
    if (id != null) {
      final history = ref.watch(deviceCommandHistoryProvider(widget.deviceId)).valueOrNull;
      for (final command in history ?? const []) {
        if (command.id == id) {
          status = command.status;
          break;
        }
      }
    }
    if (status == 'acked' || status == 'failed') _settled();
    final color = DefaultTextStyle.of(context).style.color;
    Widget withIcon(IconData icon, String text, String key) => Row(
          key: ValueKey(key),
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text)),
          ],
        );
    return switch (status) {
      'acked' => withIcon(Icons.check_circle_outline, l10n.statusConfirmed, 'commandSnackConfirmed'),
      'failed' => withIcon(Icons.error_outline, l10n.deviceControlFailed, 'commandSnackFailed'),
      _ => Text(widget.queuedText, key: const ValueKey('commandSnackQueued')),
    };
  }
}
