import { createHash } from "node:crypto";

/**
 * The texts a parent reads when giving consent for one child, as the Parent app shows them: the sentence above the box,
 * where there is one, then the box. They live in the app, so the app says which version and language it showed and the server looks up the
 * rest. A hash or a text from the request is never stored.
 *
 * A version never changes once an app with it is out. New words get a new version and a new entry here. The tests
 * compare the newest entries with the app's own language files.
 */
export const CHILD_CONSENT_TEXTS = {
  "child-add-v1": {
    en: ["Before you add a child, we need to confirm that you are their parent or guardian.", "I'm this child's parent or legal guardian."],
    ar: ["قبل إضافة طفل، نحتاج إلى التأكّد من أنك وليّ أمره.", "أنا وليّ أمر هذا الطفل (أحد والديه أو الوصي القانوني عليه)."],
    fr: ["Avant d’ajouter un enfant, nous devons confirmer que vous êtes son parent ou son représentant légal.", "Je suis le parent ou le tuteur légal de cet enfant."],
    id: ["Sebelum menambahkan anak, kami perlu memastikan bahwa Anda adalah orang tua atau walinya.", "Saya adalah orang tua atau wali sah dari anak ini."],
    ms: ["Sebelum anda menambah anak, kami perlu mengesahkan bahawa anda ialah ibu bapa atau penjaga mereka.", "Saya ialah ibu bapa atau penjaga sah kepada anak ini."],
    tr: ["Çocuk eklemeden önce ebeveyni veya velisi olduğunuzu doğrulamamız gerekir.", "Bu çocuğun ebeveyni veya yasal velisiyim."],
    ur: ["بچہ شامل کرنے سے پہلے ہمیں تصدیق کرنی ہوگی کہ آپ اس کے والدین یا سرپرست ہیں۔", "میں اس بچے کا والد، والدہ یا قانونی سرپرست ہوں۔"],
  },
  /** The newer page for adding a child: the box alone. */
  "child-add-box-v1": {
    en: ["I'm this child's parent or legal guardian."],
    ar: ["أنا وليّ أمر هذا الطفل (أحد والديه أو الوصي القانوني عليه)."],
    fr: ["Je suis le parent ou le tuteur légal de cet enfant."],
    id: ["Saya adalah orang tua atau wali sah dari anak ini."],
    ms: ["Saya ialah ibu bapa atau penjaga sah kepada anak ini."],
    tr: ["Bu çocuğun ebeveyni veya yasal velisiyim."],
    ur: ["میں اس بچے کا والد، والدہ یا قانونی سرپرست ہوں۔"],
  },
  "child-again-v1": {
    en: ["Confirm that you are this child's parent or guardian.", "I'm this child's parent or legal guardian."],
    ar: ["أكّد أنك وليّ أمر هذا الطفل.", "أنا وليّ أمر هذا الطفل (أحد والديه أو الوصي القانوني عليه)."],
    fr: ["Confirmez que vous êtes le parent ou le représentant légal de cet enfant.", "Je suis le parent ou le tuteur légal de cet enfant."],
    id: ["Konfirmasi bahwa Anda adalah orang tua atau wali anak ini.", "Saya adalah orang tua atau wali sah dari anak ini."],
    ms: ["Sahkan bahawa anda ialah ibu bapa atau penjaga anak ini.", "Saya ialah ibu bapa atau penjaga sah kepada anak ini."],
    tr: ["Bu çocuğun ebeveyni veya velisi olduğunuzu onaylayın.", "Bu çocuğun ebeveyni veya yasal velisiyim."],
    ur: ["تصدیق کریں کہ آپ اس بچے کے والدین یا سرپرست ہیں۔", "میں اس بچے کا والد، والدہ یا قانونی سرپرست ہوں۔"],
  },
} as const satisfies Record<string, Record<string, readonly string[]>>;

export interface ShownConsentText {
  version: string;
  locale: string;
}

/** What the record keeps about the text, or null for each when the app named no text or one the server doesn't know. */
export function childConsentTextFields(shown: ShownConsentText | undefined) {
  const byLocale: Record<string, readonly string[]> | undefined =
    shown && Object.hasOwn(CHILD_CONSENT_TEXTS, shown.version)
      ? CHILD_CONSENT_TEXTS[shown.version as keyof typeof CHILD_CONSENT_TEXTS]
      : undefined;
  const words = shown && byLocale && Object.hasOwn(byLocale, shown.locale) ? byLocale[shown.locale] : undefined;
  if (!shown || !words) return { textVersion: null, textLocale: null, textHash: null };
  return {
    textVersion: shown.version,
    textLocale: shown.locale,
    textHash: createHash("sha256").update(words.join("\n"), "utf8").digest("hex"),
  };
}
