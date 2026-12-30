import 'package:flutter/widgets.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import 'social_app_catalog.dart';

/// What the parent changed for one child on "Social" and has not saved yet (#2550).
///
/// The page holds it, not the two sections: a section can be built anew while the page is open, and the page has to
/// know about unsaved choices to ask before it closes. What is stored is always taken from the loaded rules, so
/// another guardian's saved change is never hidden by a copy kept here.
class SocialDraft extends ChangeNotifier {
  SocialDraft() {
    number.addListener(notifyListeners);
  }

  final Map<String, bool> _monitoring = {};
  final Map<String, bool> _trusted = {};
  Map<String, bool>? _sendingMonitoring;
  Map<String, bool>? _sendingTrusted;
  bool _disposed = false;

  /// The phone number being typed. It counts as a choice before the parent taps "+".
  final TextEditingController number = TextEditingController();

  bool get savingMonitoring => _sendingMonitoring != null;
  bool get savingTrusted => _sendingTrusted != null;

  /// Normalise the digit forms first, then keep digits only: '+1 (555) 123-4567' and the same number typed with
  /// Arabic digits both become '15551234567' (#771).
  static String normalizePhone(String raw) => normalizeDigits(raw).replaceAll(RegExp(r'\D'), '');

  bool appValue(RuleSet stored, String appKey) =>
      _monitoring[appKey] ?? socialMonitoringEnabled(stored.socialMonitoring, appKey);

  void chooseApp(String appKey, bool on) {
    _monitoring[appKey] = on;
    notifyListeners();
  }

  /// true = added, false = removed.
  void chooseTrusted(String digits, bool added) {
    _trusted[digits] = added;
    notifyListeners();
  }

  /// Moves the typed number into the list.
  void addNumber() {
    final digits = normalizePhone(number.text);
    if (digits.isEmpty) return;
    _trusted[digits] = true;
    number.clear();
  }

  List<String> trustedList(RuleSet stored, [Map<String, bool>? changes]) {
    final edits = changes ?? _trusted;
    return [
      for (final n in stored.contactAllowlist)
        if (edits[n] != false) n,
      for (final e in edits.entries)
        if (e.value && !stored.contactAllowlist.contains(e.key)) e.key,
    ];
  }

  /// The choices that differ from [stored]. One put back to its stored value is not a change.
  Map<String, bool> monitoringChanges(RuleSet? stored) => {
        for (final e in _monitoring.entries)
          if (stored == null || !monitoringHolds(stored, {e.key: e.value})) e.key: e.value,
      };

  Map<String, bool> trustedChanges(RuleSet? stored) {
    final typed = normalizePhone(number.text);
    return {
      for (final e in {..._trusted, if (typed.isNotEmpty) typed: true}.entries)
        if (stored == null || !trustedHolds(stored, {e.key: e.value})) e.key: e.value,
    };
  }

  /// A value that can't be read (#1372) holds neither choice, so "off" is a change there too.
  static bool monitoringHolds(RuleSet stored, Map<String, bool> changes) => changes.entries.every((e) =>
      !stored.unreadableSwitches.contains(e.key) &&
      socialMonitoringEnabled(stored.socialMonitoring, e.key) == e.value);

  static bool trustedHolds(RuleSet stored, Map<String, bool> changes) =>
      changes.entries.every((e) => stored.contactAllowlist.contains(e.key) == e.value);

  /// Whether leaving now would lose something. A choice that is on its way to the server is not lost: its save
  /// finishes, or says that it failed, wherever the parent is.
  bool hasUnsaved(RuleSet? stored) =>
      monitoringChanges(stored).entries.any((e) => _sendingMonitoring?[e.key] != e.value) ||
      trustedChanges(stored).entries.any((e) => _sendingTrusted?[e.key] != e.value);

  void sendMonitoring(Map<String, bool> changes) {
    _sendingMonitoring = changes;
    notifyListeners();
  }

  void sendTrusted(Map<String, bool> changes) {
    _sendingTrusted = changes;
    notifyListeners();
  }

  /// Ends a save. The choices it [saved] are settled, unless the parent changed one again meanwhile.
  void endMonitoring({required bool saved}) {
    final sent = _sendingMonitoring;
    _sendingMonitoring = null;
    if (saved && sent != null) _monitoring.removeWhere((key, on) => sent[key] == on);
    notifyListeners();
  }

  void endTrusted({required bool saved}) {
    final sent = _sendingTrusted;
    _sendingTrusted = null;
    if (saved && sent != null) _trusted.removeWhere((n, added) => sent[n] == added);
    notifyListeners();
  }

  void discard() {
    _monitoring.clear();
    _trusted.clear();
    number.clear();
    notifyListeners();
  }

  /// A save can end after its page has gone.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    number.dispose();
    super.dispose();
  }
}
