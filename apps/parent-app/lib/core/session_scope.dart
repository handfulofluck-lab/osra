import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/session_token_store.dart';

class SessionScopeController extends ChangeNotifier {
  SessionScopeController({SessionTokenStore? tokenStore})
      : tokenStore = tokenStore ?? SessionTokenStore() {
    this.tokenStore.onTerminalSessionRefusal = advance;
  }

  final SessionTokenStore tokenStore;

  int get generation => tokenStore.generation;

  Future<void> advance({void Function()? onCommitted}) {
    final completion = tokenStore.advanceGeneration().then((_) {
      onCommitted?.call();
      notifyListeners();
    });
    unawaited(completion.then<void>((_) {}, onError: (_, __) {}));
    return completion;
  }
}

final sessionScopeControllerProvider = Provider<SessionScopeController>(
  (ref) => SessionScopeController(),
);

class SessionScope extends StatefulWidget {
  const SessionScope({
    super.key,
    required this.child,
    this.overrides = const [],
    this.controller,
  });

  final Widget child;
  final List<Override> overrides;
  final SessionScopeController? controller;

  @override
  State<SessionScope> createState() => _SessionScopeState();
}

class _SessionScopeState extends State<SessionScope> {
  late final SessionScopeController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? SessionScopeController();
    _controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      key: ValueKey(_controller.generation),
      overrides: [
        sessionScopeControllerProvider.overrideWithValue(_controller),
        ...widget.overrides,
      ],
      child: widget.child,
    );
  }
}
