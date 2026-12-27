import '../../api/models.dart';
import '../../widgets/play_protect_update_card.dart' show showsFullChildHelp;

/// The optional web-filter categories a parent can choose here. Karim, 25 Dec: they belong to OSRA Kids Full,
/// so only a build that goes with Full (`--dart-define=OSRA_FULL_CHILD_HELP=true`) offers them, and a store
/// build stops with that switch on.
///
/// One that is already [stored] for this child is listed in every build: a parent can always see and switch off
/// what was turned on before.
List<String> offeredOptionalCategories(List<String> stored) => [
      for (final c in kOptionalWebCategories)
        if (showsFullChildHelp || stored.contains(c)) c,
    ];
