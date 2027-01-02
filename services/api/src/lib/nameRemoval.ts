/**
 * Removes names we know from a message before it is kept for AI learning (Karim, 1 Jan 2027: "without the other child's
 * name"). Known are the sender's and the group's name as the phone shows them, and the names of the family.
 *
 * A name goes as a whole and in its parts from three letters, as whole words. Words are compared without accents, vowel
 * marks, capitals and the spelling variants of Arabic letters, so a part that is also an everyday word goes too: losing
 * a word is better than keeping a name. Names nobody told us, and a name written in another script, are NOT found here.
 */
const NAME = "[NAME]";
const PART_MIN = 3;
/** Letters with their marks. The zero-width joiner and direction marks may stand inside a word; U+200C divides words. */
const WORD = /[\p{L}\p{M}](?:[\p{L}\p{M}\u200d\u200e\u200f\u061c\u2060\u00ad]*[\p{L}\p{M}])?/gu;
/** What Arabic writes in front of a word without a space: and, so, in, to, like, the, and the "ya" of calling somebody. */
const ARABIC_PREFIXES = ["", "و", "ف"].flatMap((first) => ["", "ب", "ل", "ك"].flatMap((second) => ["", "ال"].map((the) => first + second + the)))
  .concat(["لل", "ولل", "فلل", "يا"]).filter(Boolean);

function fold(word: string): string {
  return word.toLowerCase().normalize("NFKD").replace(/[\p{M}\p{Cf}\u0640]/gu, "")
    .replace(/ı/g, "i").replace(/[ىی]/g, "ي").replace(/ک/g, "ك").replace(/[ةہھۃە]/g, "ه").replace(/ٱ/g, "ا");
}

const wordsOf = (text: string) => (text.match(WORD) ?? []).map(fold).filter(Boolean);
const letters = (word: string) => [...word].length;

/** The ways one written word may stand for a name: as it is, without a stretched letter, without an Arabic prefix. */
function readings(word: string): string[] {
  const stretched = [word, word.replace(/(.)\1{2,}/gu, "$1"), word.replace(/(.)\1{2,}/gu, "$1$1")];
  return stretched.flatMap((w) => [w, ...ARABIC_PREFIXES.filter((prefix) => w.startsWith(prefix)).map((prefix) => w.slice(prefix.length))]);
}

export function removeNames(text: string, names: readonly (string | null | undefined)[]): string {
  const single = new Set<string>();
  const sequences: string[][] = [];
  for (const name of names) {
    const words = wordsOf(name ?? "");
    if (words.length === 1 && letters(words[0]!) >= 2) single.add(words[0]!);
    if (words.length > 1) sequences.push(words);
    for (const word of words) {
      if (letters(word) >= PART_MIN) single.add(word);
      if (word.startsWith("ال") && letters(word) >= PART_MIN + 2) single.add(word.slice(2));
    }
  }
  if (single.size === 0 && sequences.length === 0) return text;
  sequences.sort((a, b) => b.length - a.length);

  const found = [...text.matchAll(WORD)].map((match) => ({ start: match.index!, end: match.index! + match[0].length, readings: readings(fold(match[0])) }));
  let out = "";
  let from = 0;
  for (let i = 0; i < found.length; i += 1) {
    const whole = sequences.find((words) => words.every((word, k) => found[i + k]?.readings.includes(word)));
    const count = whole?.length ?? (found[i]!.readings.some((word) => single.has(word)) ? 1 : 0);
    if (count === 0) continue;
    out += text.slice(from, found[i]!.start) + NAME;
    i += count - 1;
    from = found[i]!.end;
  }
  return out + text.slice(from);
}
