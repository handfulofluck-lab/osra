import { prisma } from "../db.js";

/**
 * How SOS emails and texts name the child (#2027). Karim's decisions of 23 Dec 2026: the first name only, and
 * the next word as well only when two children of the family would get the same name. The profile holds one
 * free-text name, so the first name is worked out here. The Arabic Bureau owns the word lists.
 */
const MAX_NAME_CHARS = 40;
/** An SOS never waits longer than this to learn the other children's names. */
const FAMILY_NAMES_WAIT_MS = 1_000;

/** For comparing only: no case, marks, tatweel, hamza on the alif, Urdu letter forms or closing punctuation. */
function plain(word: string): string {
  return word
    .normalize("NFD")
    .replace(/[\p{M}\p{Cf}\u0640]/gu, "")
    .replace(/ہ/g, "ه")
    .replace(/ۃ/g, "ة")
    .replace(/ی/g, "ي")
    .replace(/[.'’‘ʼ`-]+$/u, "")
    .toLowerCase();
}
const wordSet = (words: string) => new Set(words.split(" ").map(plain));

/** Only half a name: "Abdul Rahman" and "عبد الله" are each one first name. */
const HALF_NAMES = wordSet(
  "عبد أبو أم أمة ذو غلام قرة قرۃ Abd Ab Abdul Abdel Abdal Abdur Abdus Abdoul Abu Umm Umme Um Oum Ghulam Qurat Qurrat",
);
/** A title or a short form before the given name: "Mohd. Hakim", "Syed Danial", "Tengku Amir". Malay and Urdu rule. */
const TITLES = wordSet("Mohd Muhd Mhd Md Syed Syeda Tengku Tg Tunku Ungku Engku Megat Meor Mior");
/** Only with the Urdu ی. With the Arabic ي it is a first name on its own in Egypt: "سيد محمود" stays "سيد". */
const URDU_TITLES = new Set(["سید", "سیده"]);
const MAX_TITLES = 2;
/** Start the father's name, which never goes out: "Mohd bin Ali" stays "Mohd". */
const FATHER_WORDS = wordSet("bin bint binti ibn ben bent bt bte b a/l a/p anak ak بن ابن بنت");
/** Stand between the two halves, as in "Abd al Rahman". Elsewhere they start a family name: "Sara Al Ahmed". */
const JOINING_WORDS = wordSet("al el ul ar er ur as es us ash ush an un at ut ad ud az uz ال");
/** Never a name alone, so they belong to the word before: "نور الدين". */
const SECOND_HALVES = wordSet("الله اللہ الدين");
/** The article written onto the family name: "Al-Ahmed", "AlAhmed". "Alif" and "ALI" are given names. */
const ARTICLE_WITH_HYPHEN = /^(\p{L}+)[-\u2010\u2011\u2013]\p{L}/u;
const ARTICLE_ATTACHED = /^(?:[Aa]l|[Ee]l)\p{Lu}\p{Ll}/u;
const ABD = plain("عبد");
const RABB = plain("رب");

function isTitle(word: string): boolean {
  const urdu = word.normalize("NFD").replace(/[\p{M}\p{Cf}\u0640]/gu, "").replace(/ہ/g, "ه");
  return TITLES.has(plain(word)) || URDU_TITLES.has(urdu);
}

/** In the Gulf "Mohd" is the whole first name, and the father's comes next. "Md" isn't here: "Md Abdullah Al Mamun" in Bangladesh. */
const SHORT_MOHAMMED = wordSet("Mohd Muhd Mhd");

/** Does a family name with an article follow, as in "Mohd Ahmed Al ..."? What stands before "bin" is the child's own. */
function familyNameFollows(words: string[], from: number): boolean {
  for (const word of words.slice(from)) {
    if (FATHER_WORDS.has(plain(word))) return false;
    if (startsFamilyName(word)) return true;
  }
  return false;
}

/** An article starts the family name, after a title too, as "Mohd" is an ordinary short form in the Gulf too: "Mohd Al Ahmed". */
function startsFamilyName(word: string): boolean {
  const beforeHyphen = ARTICLE_WITH_HYPHEN.exec(word)?.[1];
  const start = plain(beforeHyphen ?? word);
  return start === "aal" || JOINING_WORDS.has(start) || ARTICLE_ATTACHED.test(word);
}

/** Given names that only begin with the letters «ال»; the article isn't in them. */
const NO_ARTICLE = wordSet("الطاف الياس الهام الماس الفت الين الينا");

/** "الأحمد": the Arabic article written onto the word. Read before `plain`, which would make «إلياس» look the same. */
function hasArabicArticle(word: string): boolean {
  const bare = word.normalize("NFC").replace(/[\p{M}\p{Cf}\u0640]/gu, "");
  return /^[\u0627\u0671]\u0644\p{L}{2,}/u.test(bare) && !NO_ARTICLE.has(plain(word));
}

/** Where the name that starts at `start` ends. */
function nameEnd(words: string[], start: number, titles = 0): number {
  const first = plain(words[start]);
  const title = titles < MAX_TITLES && isTitle(words[start]);
  let next = start + 1;
  if (title && next < words.length && startsFamilyName(words[next])) return next;
  if (title && SHORT_MOHAMMED.has(first) && familyNameFollows(words, next + 1)) return next;
  if (HALF_NAMES.has(first) || title) {
    while (next < words.length && (JOINING_WORDS.has(plain(words[next])) || (first === ABD && plain(words[next]) === RABB))) {
      next += 1;
    }
    if (next < words.length && FATHER_WORDS.has(plain(words[next]))) return next;
    // "أبو عبد الله": the second half can itself be half a name.
    return next < words.length ? nameEnd(words, next, title ? titles + 1 : titles) : words.length;
  }
  return next < words.length && SECOND_HALVES.has(plain(words[next])) ? next + 1 : next;
}

const splitName = (name: string | null | undefined) => (name ?? "").trim().split(/\s+/u).filter(Boolean);
const compareKey = (words: string[]) => words.map(plain).join(" ");

/** The first name; with the next one added when it is also the first name of one of `otherNames`, unless an article starts the family name there. */
export function sosChildName(displayName: string | null | undefined, otherNames: readonly string[] = []): string | null {
  const words = splitName(displayName);
  if (words.length === 0) return null;
  let end = nameEnd(words, 0);
  const key = compareKey(words.slice(0, end));
  const shared = otherNames.some((other) => {
    const otherWords = splitName(other);
    return otherWords.length > 0 && compareKey(otherWords.slice(0, nameEnd(otherWords, 0))) === key;
  });
  const next = words[end];
  // Brothers and sisters share the family name, so it tells a parent nothing.
  if (shared && next && !FATHER_WORDS.has(plain(next)) && !startsFamilyName(next) && !hasArabicArticle(next)) {
    end = nameEnd(words, end);
  }
  return Array.from(words.slice(0, end).join(" ")).slice(0, MAX_NAME_CHARS).join("");
}

/** As `sosChildName`, with the family's other children read first. If that fails or is slow, the first name goes out. */
export async function sosChildNameInFamily(
  familyId: string,
  childId: string | null | undefined,
  displayName: string | null | undefined,
): Promise<string | null> {
  let timer: NodeJS.Timeout | undefined;
  try {
    const children = await Promise.race([
      prisma.child.findMany({ where: { familyId }, select: { id: true, displayName: true } }),
      new Promise<null>((resolve) => {
        timer = setTimeout(() => resolve(null), FAMILY_NAMES_WAIT_MS);
      }),
    ]);
    const others = (children ?? []).filter((child) => child.id !== childId).map((child) => child.displayName);
    return sosChildName(displayName, others);
  } catch {
    return sosChildName(displayName);
  } finally {
    clearTimeout(timer);
  }
}
