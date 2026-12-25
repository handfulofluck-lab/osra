import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import 'computer_target.dart';
import 'pair_p05_screen.dart';
import 'pairing_completion.dart';

/// "Add a computer" (ADR-0041 D5, #627): which computer, then the account the child needs on it, then the code.
///
/// The code is asked for only on the last step, so every parent has passed the sentence about the standard
/// account before it, and its ten minutes do not run while they read.
class AddComputerScreen extends StatefulWidget {
  const AddComputerScreen({super.key, required this.childId, required this.computers, this.clock});

  final String childId;
  final List<ComputerTarget> computers;
  final DateTime Function()? clock;

  @override
  State<AddComputerScreen> createState() => _AddComputerScreenState();
}

class _AddComputerScreenState extends State<AddComputerScreen> {
  late ComputerTarget? _computer = _onlyComputer;
  bool _showCode = false;

  ComputerTarget? get _onlyComputer => widget.computers.length == 1 ? widget.computers.single : null;

  bool get _onFirstStep => !_showCode && _computer == _onlyComputer;

  void _back() {
    if (_onFirstStep) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {
      if (_showCode) {
        _showCode = false;
      } else {
        _computer = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final computer = _computer;
    return PopScope(
      canPop: _onFirstStep,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: switch (computer) {
        final target? when _showCode => PairP05Screen(
            childId: widget.childId,
            computer: target,
            clock: widget.clock,
            onBack: _back,
            onContinue: () => completeStandalonePairing(context, widget.childId),
          ),
        final target? => _AccountStep(
            computer: target,
            onBack: _back,
            onShowCode: () => setState(() => _showCode = true),
          ),
        null => _ChooseStep(
            computers: widget.computers,
            onBack: _back,
            onChosen: (target) => setState(() => _computer = target),
          ),
      },
    );
  }
}

class _ChooseStep extends StatelessWidget {
  const _ChooseStep({required this.computers, required this.onBack, required this.onChosen});

  final List<ComputerTarget> computers;
  final VoidCallback onBack;
  final ValueChanged<ComputerTarget> onChosen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: fittingAppBar(context, title: l10n.addComputer, leading: BackButton(onPressed: onBack)),
      body: SafeArea(
        child: ListView(
          key: const ValueKey('addComputerChoose'),
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            Text(l10n.addComputerWhich, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpace.md),
            for (final target in computers)
              Card(
                child: ListTile(
                  key: ValueKey('addComputer-${target.path}'),
                  minTileHeight: 64,
                  leading: Icon(switch (target) {
                    ComputerTarget.windows => Icons.desktop_windows_outlined,
                    ComputerTarget.mac => Icons.laptop_mac,
                  }),
                  title: Text(switch (target) {
                    ComputerTarget.windows => l10n.addComputerWindows,
                    ComputerTarget.mac => l10n.addComputerMac,
                  }),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => onChosen(target),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _AccountStep extends StatelessWidget {
  const _AccountStep({required this.computer, required this.onBack, required this.onShowCode});

  final ComputerTarget computer;
  final VoidCallback onBack;
  final VoidCallback onShowCode;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final largeText = isLargeText(context);
    final sentence = Text(
      l10n.addComputerStandardAccount,
      key: const ValueKey('addComputerStandardAccount'),
      style: textTheme.titleMedium?.copyWith(color: tokens.onPrimaryContainer),
    );
    // One step on each line of the text.
    final steps = switch (computer) {
      ComputerTarget.windows => l10n.addComputerMakeStandardWindows,
      ComputerTarget.mac => l10n.addComputerMakeStandardMac,
    }
        .split('\n');
    return Scaffold(
      appBar: fittingAppBar(context, title: l10n.addComputer, leading: BackButton(onPressed: onBack)),
      body: SafeArea(
        child: SingleChildScrollView(
          key: const ValueKey('addComputerAccount'),
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                color: tokens.primaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.lg),
                  // Large text needs the whole width, so the icon goes above it.
                  child: Flex(
                    direction: largeText ? Axis.vertical : Axis.horizontal,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.admin_panel_settings_outlined, color: tokens.onPrimaryContainer),
                      const SizedBox.square(dimension: AppSpace.md),
                      Flexible(flex: largeText ? 0 : 1, child: sentence),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.lg),
              Text(l10n.addComputerIfAdministrator, style: textTheme.titleSmall),
              const SizedBox(height: AppSpace.sm),
              for (final (i, step) in steps.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.sm),
                  child: MergeSemantics(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${i + 1}.', style: textTheme.bodyMedium),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(child: Text(step, style: textTheme.bodyMedium)),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: AppSpace.lg),
              FilledButton(
                key: const ValueKey('addComputerShowCode'),
                onPressed: onShowCode,
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                child: Text(l10n.addComputerShowCode, textAlign: TextAlign.center),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
