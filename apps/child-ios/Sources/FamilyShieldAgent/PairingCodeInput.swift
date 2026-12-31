import Foundation

/// #771: one pairing-code edit rule shared by the text field and submit eligibility.
/// Supported decimal forms (ASCII, Arabic-Indic, Extended Arabic-Indic) are normalised to
/// ASCII; an edit is accepted only when the normalised result is at most six ASCII digits
/// (exact scalar values 48–57, so a keycap emoji or other ordered lookalike cannot pass).
/// Any other input (an unsupported symbol, a letter or more than six digits) is refused as a
/// whole so a mixed or overlong paste can never silently become a different complete code.
enum PairingCodeInput {
    static let maxLength = 6

    enum Edit: Equatable {
        case accept(String)
        case reject
    }

    /// Returns the normalised ASCII code, or nil when the raw input is not a valid partial code.
    static func validated(_ raw: String) -> String? {
        let normalized = SupportedDigits.normalize(raw)
        guard normalized.count <= maxLength,
              normalized.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
            return nil
        }
        return normalized
    }

    static func apply(_ proposed: String) -> Edit {
        guard let value = validated(proposed) else { return .reject }
        return .accept(value)
    }

    static func isValidForSubmit(_ raw: String) -> Bool {
        validated(raw)?.count == maxLength
    }
}
