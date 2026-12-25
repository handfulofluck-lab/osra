import 'dart:convert';
import 'dart:io';

/// Reads what the screen pictures found, compares it with the faults everybody already knows, and writes a
/// page to look through the pictures. Ends with an error when a text is cut off that was not cut off before,
/// or when a picture cannot be trusted.
///
/// `dart run tool/screen_report.dart <pictures folder> [--accept]`
/// `--accept` rewrites the list of known faults from this run.
void main(List<String> args) {
  final folder = Directory(args.first);
  final known = File('test/screens/known_cut_text.txt');
  final results = [
    for (final language in languages)
      ...(jsonDecode(File('${folder.path}/$language/report.json').readAsStringSync()) as List)
          .map((r) => ScreenResult.fromJson(r as Map<String, dynamic>)),
  ];
  final report = ScreenReport(
    results,
    known: known.existsSync() ? parseKnown(known.readAsStringSync()) : const {},
    classesInApp: screenClasses(Directory('lib')),
  );
  for (final language in languages) {
    File('${folder.path}/$language/index.html').writeAsStringSync(report.html(language));
  }
  File('${folder.path}/summary.md').writeAsStringSync(report.markdown());
  if (args.contains('--accept')) {
    known.writeAsStringSync(renderKnown(report.current));
    stdout.writeln('${known.path} now lists ${report.current.length} faults.');
  }
  stdout.write(report.markdown());
  if (!report.passed) exitCode = 1;
}

const languages = ['en', 'ar', 'tr', 'ur', 'id', 'ms', 'fr'];

/// Screens without a picture, each with the reason. Anything else in `lib/` must be seen in some picture.
const withoutPicture = {
  'AddChildDialog': 'the form before P-04; the store build opens AddChildP04Screen',
  'WelcomeScreen': 'holds WelcomeP01Screen, which is the picture',
};

class ScreenResult {
  ScreenResult({
    required this.language,
    required this.screen,
    required this.size,
    this.pictures = const [],
    this.broken = const [],
    this.shown = const [],
    this.cut = const [],
  });

  factory ScreenResult.fromJson(Map<String, dynamic> json) => ScreenResult(
        language: json['language'] as String,
        screen: json['screen'] as String,
        size: json['size'] as String,
        pictures: [...(json['pictures'] as List).cast<String>()],
        broken: [...(json['broken'] as List).cast<String>()],
        shown: [...(json['shown'] as List).cast<String>()],
        cut: [
          for (final c in (json['cut'] as List).cast<Map<String, dynamic>>())
            (kind: c['kind'] as String, text: c['text'] as String, detail: c['detail'] as String),
        ],
      );

  final String language;
  final String screen;
  final String size;
  final List<String> pictures;
  final List<String> broken;
  final List<String> shown;
  final List<({String kind, String text, String detail})> cut;

  /// One line per fault, the same line in every run.
  Iterable<String> get faults =>
      cut.map((c) => [language, size, screen, c.kind, c.text.replaceAll('|', '/')].join(' | '));
}

Set<String> parseKnown(String file) => {
      for (final line in const LineSplitter().convert(file))
        if (line.trim().isNotEmpty && !line.startsWith('#')) line.trim(),
    };

String renderKnown(Set<String> faults) => [
      '# Texts that were already cut off when the screen pictures were switched on, or accepted since.',
      '# language | width-text size | screen | what is wrong | text',
      '# This list may only get shorter. Remove a line when its text is fixed; the report names the fixed ones.',
      ...faults.toList()..sort(),
      '',
    ].join('\n');

/// The screens, sheets and dialogs defined in the app's code.
Set<String> screenClasses(Directory lib) {
  final definition =
      RegExp(r'^class (\w+(?:Screen|Sheet|Dialog|Modal|Picker)) extends (?:Consumer)?(?:Stateless|Stateful|)Widget', multiLine: true);
  return {
    for (final file in lib.listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart'))
        for (final match in definition.allMatches(file.readAsStringSync())) match[1]!,
  };
}

class ScreenReport {
  ScreenReport(this.results, {required this.known, required this.classesInApp});

  final List<ScreenResult> results;
  final Set<String> known;
  final Set<String> classesInApp;

  late final current = {for (final r in results) ...r.faults};
  late final fresh = current.difference(known);
  late final fixed = known.difference(current);

  late final problems = <String>{
    for (final r in results)
      for (final b in r.broken) '${r.language} ${r.size} ${r.screen}: $b',
    for (final r in results)
      if (r.pictures.length != 2 && r.broken.isEmpty) '${r.language} ${r.size} ${r.screen}: has no light and dark picture',
    for (final language in languages)
      for (final missing in _cases.difference(_casesIn(language))) '$language: no result for $missing',
    for (final name in classesInApp)
      if (!withoutPicture.containsKey(name) && !results.any((r) => r.shown.contains(name)))
        '$name is in the app but in no picture: add it to test/screens/screen_catalog.dart',
    for (final name in withoutPicture.keys)
      if (!classesInApp.contains(name)) '$name is excused from pictures but no longer exists',
  };

  late final _cases = {for (final r in results) '${r.screen} ${r.size}'};
  Set<String> _casesIn(String language) => {
        for (final r in results)
          if (r.language == language) '${r.screen} ${r.size}',
      };

  bool get passed => fresh.isEmpty && problems.isEmpty && results.isNotEmpty;

  String markdown() {
    final pictures = results.fold(0, (sum, r) => sum + r.pictures.length);
    final out = StringBuffer()
      ..writeln('## Parent app: pictures of every screen')
      ..writeln()
      ..writeln(passed ? 'Passed: no text is newly cut off.' : 'Failed: see the lists below.')
      ..writeln()
      ..writeln('$pictures pictures of ${{for (final r in results) r.screen}.length} screens, sheets and dialogs, '
          'light and dark. Each language is one download below; unpack it and open `index.html`.')
      ..writeln()
      ..writeln('| Language | Cut off now | New | Known |')
      ..writeln('|---|---|---|---|');
    for (final language in languages) {
      final all = current.where((f) => f.startsWith('$language |'));
      final news = all.where(fresh.contains).length;
      out.writeln('| $language | ${all.length} | $news | ${all.length - news} |');
    }
    void list(String title, Iterable<String> lines) {
      if (lines.isEmpty) return;
      out
        ..writeln()
        ..writeln('### $title (${lines.length})')
        ..writeln();
      for (final line in lines.take(200)) {
        out.writeln('- `${line.replaceAll('`', "'")}`');
      }
      if (lines.length > 200) out.writeln('- and ${lines.length - 200} more, marked in the downloads');
    }

    list('Newly cut off', fresh.toList()..sort());
    list('Pictures that cannot be trusted', problems);
    list('Fixed: please remove these lines from known_cut_text.txt', fixed.toList()..sort());
    return out.toString();
  }

  /// One language on one page without any outside file, so it opens from the unpacked download.
  String html(String language) {
    final data = [
      for (final r in results.where((r) => r.language == language))
        for (final picture in r.pictures)
          {
            'p': picture.split('/').last,
            's': r.screen,
            'z': r.size,
            't': picture.contains('.dark.') ? 'dark' : 'light',
            'c': [
              for (final (i, line) in r.faults.indexed)
                {'k': r.cut[i].kind, 'x': r.cut[i].text, 'd': r.cut[i].detail, 'n': fresh.contains(line)},
            ],
          },
    ];
    // `<` never appears raw, so no text can close the script.
    final json = jsonEncode(data).replaceAll('<', r'\u003c');
    return _page.replaceAll('LANGUAGE', language).replaceFirst('/*DATA*/', json);
  }
}

const _page = r'''<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>OSRA Parent app: every screen (LANGUAGE)</title>
<style>
body{font:15px system-ui,sans-serif;margin:0;background:#f4f8f6;color:#153b36}
header{position:sticky;top:0;background:#fff;padding:12px 16px;display:flex;flex-wrap:wrap;gap:12px;align-items:center;border-bottom:1px solid #cfdcd8;z-index:1}
h1{font-size:17px;margin:0 8px 0 0}select,input{font:inherit;padding:4px}
main{display:flex;flex-wrap:wrap;gap:20px;padding:16px;align-items:flex-start}
figure{margin:0;width:300px}img{width:300px;border:1px solid #9bb;background:#fff;display:block;max-height:900px;object-fit:cover;object-position:top}
figcaption{padding:6px 0;overflow-wrap:anywhere}li{margin:2px 0}.new{color:#a3142b;font-weight:600}
ul{margin:4px 0;padding-inline-start:18px;font-size:13px}
</style>
<header><h1>Every screen (LANGUAGE)</h1>
<label>Theme <select id="t"><option>light<option>dark</select></label>
<label>Size <select id="z"><option value="390-100">390 wide, normal text<option value="320-200">320 wide, 200 % text</select></label>
<label>Screen <input id="q" type="search" placeholder="for example home"></label>
<label><input id="c" type="checkbox"> only with cut-off text</label>
<span id="n"></span></header><main></main>
<script>
const all=/*DATA*/,$=i=>document.getElementById(i),main=document.querySelector('main');
const kinds={shortened:'shortened',boxTooSmall:'part of the text is cut',wordBroken:'word broken in the middle',hidden:'partly hidden',offScreen:'outside the screen',overflow:'does not fit',pageTooLong:'page far too long'};
function draw(){main.replaceChildren();let n=0;
for(const e of all){if(e.t!==$('t').value||e.z!==$('z').value||!e.s.includes($('q').value.trim())||($('c').checked&&!e.c.length))continue;n++;
const f=document.createElement('figure'),a=document.createElement('a'),i=new Image(),c=document.createElement('figcaption'),b=document.createElement('b'),u=document.createElement('ul');
i.loading='lazy';i.src=a.href=e.p;a.target='_blank';i.alt=e.s;a.append(i);b.textContent=e.s;c.append(b,u);
for(const x of e.c){const li=document.createElement('li');li.dir='auto';if(x.n)li.className='new';li.textContent=(x.n?'NEW: ':'')+(kinds[x.k]||x.k)+': '+x.x+' ('+x.d+')';u.append(li)}
f.append(c,a);main.append(f)}$('n').textContent=n+' pictures'}
for(const i of 'tzqc')$(i).addEventListener('input',draw);draw();
</script></html>
''';
