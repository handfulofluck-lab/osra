import 'package:flutter/material.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// Maximum allowed length (in grapheme clusters) for a parent-chosen device label (#1574).
const int kMaxDeviceDisplayNameLength = 30;

/// How long the "Device renamed" snackbar offers Undo (#1574, matching #1562's 4 s window).
const Duration kRenameDeviceUndoWindow = Duration(seconds: 4);

/// Result returned by [showRenameDeviceSheet].
/// A `null` Future result means the parent cancelled; a non-null [RenameDeviceResult] with
/// `displayName == null` means the parent reset to the reported hardware model.
@immutable
class RenameDeviceResult {
  final String? displayName;
  const RenameDeviceResult(this.displayName);
}

/// Validates a trimmed device name against #1574 rules (1..30 grapheme clusters; emoji & Arabic allowed).
/// Returns null when valid, or an error key tag (`empty` | `tooLong`) when invalid.
String? validateDeviceNameInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return 'empty';
  if (trimmed.characters.length > kMaxDeviceDisplayNameLength) return 'tooLong';
  return null;
}

/// Formats the Child Overview device subtitle (#1574 UI/UX Bureau 7475371717):
/// when a custom name is set, keeps the hardware model visible (`Pixel 7a · Android 14 · online`);
/// otherwise shows `Android 14 · online` (or just `online` when platform label is empty).
String formatDeviceCardSubtitle({
  required Device device,
  required String platformLabel,
  required String statusLabel,
}) {
  final parts = <String>[
    if (device.hasCustomName && device.model.trim().isNotEmpty)
      firstStrongIsolate(device.model.trim()),
    if (platformLabel.isNotEmpty) platformLabel,
    if (statusLabel.isNotEmpty) statusLabel,
  ];
  return parts.join(' · ');
}

/// Formats an alert or device-scoped header (`Alex · Kids tablet`) with first-strong bidi
/// isolation around both names so Latin models/names and Arabic child/device names never
/// scramble the `·` separator or digits (Arabic Bureau 7475377016 / 7475385114).
String formatChildDeviceHeader(String childName, Device? device) {
  final isolatedChild = firstStrongIsolate(childName);
  final deviceLabel = device?.effectiveName.trim() ?? '';
  if (deviceLabel.isEmpty) return isolatedChild;
  return '$isolatedChild · ${firstStrongIsolate(deviceLabel)}';
}

/// Opens the modal bottom sheet for renaming [device] (#1574).
Future<RenameDeviceResult?> showRenameDeviceSheet(
  BuildContext context, {
  required Device device,
}) {
  return showModalBottomSheet<RenameDeviceResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => RenameDeviceSheet(device: device),
  );
}

/// Modal bottom sheet content for #1574 Rename device.
///
/// Designed to sit cleanly above the software keyboard at 320 px / 200 % text scale
/// with the **Save** button always visible and reachable.
class RenameDeviceSheet extends StatefulWidget {
  final Device device;

  /// Optional test/frame override for the initial text field value.
  final String? initialTextOverride;

  /// Optional test/frame flag to show empty validation immediately (for Bureau frame capture).
  final bool showValidationImmediately;

  const RenameDeviceSheet({
    super.key,
    required this.device,
    this.initialTextOverride,
    this.showValidationImmediately = false,
  });

  @override
  State<RenameDeviceSheet> createState() => _RenameDeviceSheetState();
}

class _RenameDeviceSheetState extends State<RenameDeviceSheet> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late bool _hasEdited;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialTextOverride ?? widget.device.effectiveName;
    _controller = TextEditingController(text: initial);
    _controller.selection =
        TextSelection(baseOffset: 0, extentOffset: initial.length);
    _focusNode = FocusNode();
    _hasEdited = widget.showValidationImmediately;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  String get _trimmed => _controller.text.trim();

  String? get _validationTag => validateDeviceNameInput(_controller.text);

  bool get _isUnchanged => _trimmed == widget.device.effectiveName.trim();

  bool get _canSave => _validationTag == null && !_isUnchanged;

  void _submit() {
    if (!_canSave) {
      if (!_hasEdited) setState(() => _hasEdited = true);
      return;
    }
    final normalizedModel = widget.device.model.trim();
    final nextName =
        normalizedModel.isNotEmpty && _trimmed == normalizedModel ? null : _trimmed;
    Navigator.of(context).pop(RenameDeviceResult(nextName));
  }

  void _resetToModel() {
    Navigator.of(context).pop(const RenameDeviceResult(null));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final isCompactKeyboard =
        bottomInset > 0 && MediaQuery.sizeOf(context).height < 640;

    final String? errorText = switch (_hasEdited ? _validationTag : null) {
      'empty' => l10n.deviceNameEmpty,
      'tooLong' => l10n.deviceNameTooLong(kMaxDeviceDisplayNameLength),
      _ => null,
    };

    // Keep hardware model intact on one line inside "Use model name (Pixel 7a)" so RTL
    // wrapping never splits "(Pixel" and "7a)" across two lines (#1574).
    final nonBreakingModel =
        widget.device.model.trim().replaceAll(' ', '\u00A0');

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              key: const ValueKey('renameDeviceSheetScroll'),
              padding: EdgeInsetsDirectional.fromSTEB(
                AppSpace.lg,
                isCompactKeyboard ? 0 : AppSpace.xs,
                AppSpace.lg,
                AppSpace.xs,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.renameDeviceTitle,
                    key: const ValueKey('renameDeviceSheetTitle'),
                    style: isCompactKeyboard
                        ? theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600)
                        : theme.textTheme.titleLarge,
                  ),
                  SizedBox(height: isCompactKeyboard ? AppSpace.xs : AppSpace.md),
                  TextField(
                    key: const ValueKey('renameDeviceTextField'),
                    controller: _controller,
                    focusNode: _focusNode,
                    autofocus: true,
                    maxLines: 1,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => setState(() => _hasEdited = true),
                    onSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      labelText: l10n.deviceNameLabel,
                      hintText: l10n.deviceNameHint,
                      helperText: errorText == null ? l10n.deviceNameHelper : null,
                      helperMaxLines: 3,
                      errorText: errorText,
                      errorMaxLines: 3,
                      isDense: isCompactKeyboard,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (widget.device.hasCustomName &&
                      widget.device.model.trim().isNotEmpty) ...[
                    const SizedBox(height: AppSpace.xs),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        key: const ValueKey('renameDeviceUseModelButton'),
                        onPressed: _resetToModel,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.xs,
                            vertical: AppSpace.xs,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          l10n.deviceNameUseModel(
                            isolateDeviceLabel(nonBreakingModel),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // Pin Cancel / Save above the keyboard so Save is always reachable at 320/200.
          Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              AppSpace.lg,
              AppSpace.xs,
              AppSpace.lg,
              (isCompactKeyboard ? AppSpace.sm : AppSpace.lg) +
                  (bottomInset > 0 ? 0 : safeBottom),
            ),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                TextButton(
                  key: const ValueKey('renameDeviceCancelButton'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  key: const ValueKey('renameDeviceSaveButton'),
                  onPressed: _canSave ? _submit : null,
                  child: Text(l10n.save),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
