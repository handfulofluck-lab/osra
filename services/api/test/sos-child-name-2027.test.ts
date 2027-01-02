import { describe, expect, it, vi } from "vitest";
vi.mock("../src/db.js", () => ({ prisma: {} }));
const { sosChildName } = await import("../src/lib/sosChildName.js");

/** #2027: the names are the Arabic Bureau's and the lead's lists. */
describe("the child's name in an SOS message", () => {
  // Mutant: keep only the first word, or send the whole field.
  it.each([
    ["عبد الرحمن أحمد", "عبد الرحمن"],
    ["عبد الله", "عبد الله"],
    ["ابو بكر", "ابو بكر"],
    ["عَبْد الرحمن أحمد", "عَبْد الرحمن"],
    ["عبد رب النبي أحمد", "عبد رب النبي"],
    ["أبو عبد الله أحمد", "أبو عبد الله"],
    ["نور الدين", "نور الدين"],
    ["جار الله محمد", "جار الله"],
    ["عبد اللہ خان", "عبد اللہ"],
    ["نور الدین خان", "نور الدین"],
    ["عبده علي", "عبده"],
    ["Abdul Rahman Ali", "Abdul Rahman"],
    ["Abd. Rahman", "Abd. Rahman"],
    ["Abd al Rahman Ali", "Abd al Rahman"],
    ["Abdulrahman", "Abdulrahman"],
    ["Ghulam Hussain", "Ghulam Hussain"],
    ["Sara Al Ahmed", "Sara"],
    ["Sara Ahmed", "Sara"],
    ["Lina", "Lina"],
    ["  ABU   Bakr  Hassan", "ABU Bakr"],
    ["Abdul", "Abdul"],
    // Titles and short forms (Malay and Urdu lists, 24 Dec).
    ["Mohd. Hakim bin Razak", "Mohd. Hakim"],
    ["Muhd Aiman bin Azman", "Muhd Aiman"],
    ["Md. Fairuz bin Ismail", "Md. Fairuz"],
    ["Syed Danial bin Syed Ali", "Syed Danial"],
    ["Syeda Fatima", "Syeda Fatima"],
    ["Tengku Amir bin Tengku Azlan", "Tengku Amir"],
    ["Tg. Sofia binti Tg. Ahmad", "Tg. Sofia"],
    ["Syed Mohd Hakim bin Syed Ali", "Syed Mohd Hakim"],
    ["Tengku Abd Rahman bin Tengku Ali", "Tengku Abd Rahman"],
    ["Tengku Syed Mohd Hakim", "Tengku Syed Mohd"],
    ["سید بلال", "سید بلال"],
    ["سیدہ زینب", "سیدہ زینب"],
    // Mutant: read the Urdu ی and the Arabic ي as one letter here.
    ["سيد محمود", "سيد"],
    ["سيدة حسن", "سيدة"],
    // Never the father's name.
    ["Mohd bin Ali", "Mohd"],
    ["Syed Mohd a/l Ali", "Syed Mohd"],
    ["Abdul b. Ali", "Abdul"],
    ["عبد الله بن علي", "عبد الله"],
    ["سید ابن علی", "سید"],
    // Never the family name after a title (Ahmed's names, 1 Jan). Mutant: a title reads over the article.
    ["Mohd Al Ahmed", "Mohd"],
    ["Mohd. Al-Ahmed", "Mohd."],
    ["Syed Al Ahmed", "Syed"],
    ["Mohd El Ahmed", "Mohd"],
    ["Mohd El-Ahmed", "Mohd"],
    ["Mohd AlAhmed", "Mohd"],
    ["Syed Mohd Al Ahmed", "Syed Mohd"],
    ["Mohd bin Ahmed", "Mohd"],
    ["Syed ibn Ahmed", "Syed"],
    ["Syeda bint Ahmed", "Syeda"],
    ["Mohd Ben Ahmed", "Mohd"],
    ["Syeda Bent Ahmed", "Syeda"],
    ["Mohd Aal Ahmed", "Mohd"],
    // In the Gulf "Mohd" is the whole name when a family name with an article follows; the father's name stays out
    // (Arabic Bureau, 1 Jan). Mutants: look only at the next word; look past "bin"; treat "Md" the same way.
    ["Mohd Omar Al Ahmed", "Mohd"],
    ["Mohd. Omar Al-Ahmed", "Mohd."],
    ["Muhd Omar Al Ahmed", "Muhd"],
    ["Mhd Omar AlAhmed", "Mhd"],
    ["Mohd Omar Ali Al Ahmed", "Mohd"],
    ["Mohd Omar Aal Ahmed", "Mohd"],
    ["Syed Mohd Omar Al Ahmed", "Syed Mohd"],
    ["Mohd Abd Al-Rahman Ali", "Mohd"],
    ["Mohd Hakim bin Ali Al-Ahmed", "Mohd Hakim"],
    ["Md Abdullah Al Mamun", "Md Abdullah"],
    ["Mohd Omar Hassan", "Mohd Omar"],
    ["Abdel Aal Hassan", "Abdel Aal"],
    ["Ben Smith", "Ben"],
    // The article inside a given name stays, and "Al" at the start of a given name is no article.
    ["Tengku Abd al Rahman", "Tengku Abd al Rahman"],
    ["Mohd Alif bin Razak", "Mohd Alif"],
    ["MOHD ALI", "MOHD ALI"],
    // A first name on its own.
    ["Nik Smith", "Nik"],
    ["Raja Patel", "Raja"],
    ["Sharifah Khan", "Sharifah"],
    ["Nur Hassan", "Nur"],
    ["Sayed Mahmoud", "Sayed"],
    ["السيد محمود", "السيد"],
    ["   ", null],
    [undefined, null],
  ])("%j is %j", (full, short) => {
    expect(sosChildName(full)).toBe(short);
  });

  // Mutant: add the next word for every family, or only for one of the two children.
  it.each([
    ["Muhammad Haziq", ["Muhammad Aiman"], "Muhammad Haziq"],
    ["Muhammad Aiman", ["Muhammad Haziq"], "Muhammad Aiman"],
    ["محمد علي", ["مُحمد حسن"], "محمد علي"],
    ["Muhammad Abdul Rahman Ali", ["muhammad Omar"], "Muhammad Abdul Rahman"],
    // The family name stays out here too, as brothers and sisters share it (Ahmed, 1 Jan). Mutant: take it along.
    ["Muhammad Al Ahmed", ["Muhammad Omar"], "Muhammad"],
    ["Mohd Al Ahmed", ["Mohd Omar"], "Mohd"],
    ["Mohd Omar", ["Mohd Al Ahmed"], "Mohd Omar"],
    ["Sara Al Ahmed", ["Sara Hassan"], "Sara"],
    ["Sara Hassan", ["Sara Al Ahmed"], "Sara Hassan"],
    ["Sara Al-Ahmed", ["Sara Hassan"], "Sara"],
    ["Sara AlAhmed", ["Sara Hassan"], "Sara"],
    ["Sara Aal Ahmed", ["Sara Hassan"], "Sara"],
    ["Ali Hassan", ["Ali Omar"], "Ali Hassan"],
    // The article written onto the word, in Arabic letters (Arabic Bureau, 1 Jan). Mutants: leave it out; read it after
    // the hamza is gone; forget the given names that only begin with the same letters.
    ["سارة الأحمد", ["سارة حسن"], "سارة"],
    ["سارة ٱلأحمد", ["سارة حسن"], "سارة"],
    ["سارة حسن", ["سارة الأحمد"], "سارة حسن"],
    ["علي إلياس", ["علي حسن"], "علي إلياس"],
    ["علي إلهامي", ["علي حسن"], "علي إلهامي"],
    ["محمد الطاف", ["محمد بلال"], "محمد الطاف"],
    ["محمد الأمين", ["محمد الطاهر"], "محمد"],
    ["محمد نور الدين", ["محمد علي"], "محمد نور الدين"],
    ["Muhammad", ["Muhammad Haziq"], "Muhammad"],
    ["Muhammad Haziq", ["Muhammad"], "Muhammad Haziq"],
    ["Sara Ahmed", ["Sara Ahmed"], "Sara Ahmed"],
    ["Sara Ahmed", ["Omar Ahmed", "  "], "Sara"],
    ["Sara Ahmed", [], "Sara"],
    ["سيد علي", ["سيد حسن"], "سيد علي"],
    ["Muhammad bin Ali", ["Muhammad Omar"], "Muhammad"],
    ["Mohd Omar Al Ahmed", ["Mohd Hassan Al Ahmed"], "Mohd Omar"],
    ["Mohd Hassan Al Ahmed", ["Mohd Omar Al Ahmed"], "Mohd Hassan"],
  ])("%j next to %j is %j", (full, others, short) => {
    expect(sosChildName(full, others)).toBe(short);
  });
});
