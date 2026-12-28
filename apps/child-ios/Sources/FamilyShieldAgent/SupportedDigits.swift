import Foundation

/// #771: the three decimal forms a code or PIN may be typed in, normalised to ASCII before any
/// check, hash, comparison or request. Only ASCII 0-9, Arabic-Indic U+0660-U+0669 and
/// Extended Arabic-Indic U+06F0-U+06F9 count; every other character (including ½/②) is kept
/// unchanged so it stays invalid rather than silently becoming a digit.
enum SupportedDigits {
    private static let ascii: [Character] = Array("0123456789")
    private static let arabicIndic: [Character] = Array("٠١٢٣٤٥٦٧٨٩")
    private static let extendedArabicIndic: [Character] = Array("۰۱۲۳۴۵۶۷۸۹")

    static func normalize(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for ch in raw {
            if let i = arabicIndic.firstIndex(of: ch) {
                out.append(ascii[i])
            } else if let i = extendedArabicIndic.firstIndex(of: ch) {
                out.append(ascii[i])
            } else {
                out.append(ch)
            }
        }
        return out
    }
}
