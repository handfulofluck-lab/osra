/// #1552 (Karim, 5 Dec): which screen-time limit the child's phone applies today.
///
/// The child app uses the daily limit on school days and the weekend limit on the others
/// (`schoolDays` is the family's own setting), but the parent app never said so: raising the daily
/// limit on a Saturday changed nothing and looked broken. This is the decision in one pure place so
/// the screen and the tests share it, and so a family whose weekend is not Fri/Sat is covered.
library;

/// The two limits a family can set.
enum ScreenTimeLimitKind { daily, weekend }

/// The limit that applies on [localNow]'s weekday, in the family's own zone.
ScreenTimeLimitKind activeLimitKindFor(DateTime localNow, List<int> schoolDays) =>
    schoolDays.contains(localNow.weekday) ? ScreenTimeLimitKind.daily : ScreenTimeLimitKind.weekend;

/// Days the *other* limit covers, i.e. the complement of [schoolDays] within the week.
List<int> otherLimitDays(List<int> schoolDays) =>
    [for (var day = 1; day <= 7; day++) if (!schoolDays.contains(day)) day];

/// A compact, localized range label for a set of weekdays, e.g. `Mon–Fri` or `Sun–Thu`.
///
/// Consecutive numbers collapse to `first–last`; a run that wraps the week (Sunday evening into
/// Monday, as several Gulf weekends do) prints as one run: `{7,1,2,3,4}` becomes `Sun–Thu`.
/// [shortName] is the app's own `weekdayShort`, so this introduces no new copy.
List<List<int>> dayRuns(List<int> days) {
  if (days.isEmpty) return const [];
  final set = days.toSet();
  final runs = <List<int>>[];
  for (var day = DateTime.monday; day <= DateTime.sunday; day++) {
    if (!set.contains(day)) continue;
    if (runs.isNotEmpty && runs.last.last == day - 1) {
      runs.last.add(day);
    } else {
      runs.add(<int>[day]);
    }
  }
  // Both edges present: the Sunday run and the Monday run are one weekend run, printed Sun–….
  if (runs.length > 1 && runs.first.first == DateTime.monday && runs.last.last == DateTime.sunday) {
    final sunday = runs.removeLast();
    final monday = runs.removeAt(0);
    runs.insert(0, <int>[...sunday, ...monday]);
  }
  return runs;
}

String dayRangeLabel(List<int> days, String Function(int weekday) shortName) => dayRuns(days)
    .map((run) => run.length == 1 ? shortName(run.first) : '${shortName(run.first)}–${shortName(run.last)}')
    .join(', ');

/// Arabic joins runs with a preceding «و» and builds each run with the Bureau's range string
/// («من … إلى …»), never a Latin comma or en dash (#1552 Arabic Bureau note 2).
String arabicDayRangeLabel(
  List<int> days,
  String Function(int first, int last) range,
  String Function(int weekday) name,
) =>
    dayRuns(days)
        .map((run) => run.length == 1 ? name(run.first) : range(run.first, run.last))
        .join(' و');
