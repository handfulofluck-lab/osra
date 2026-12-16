#if os(iOS)
import SwiftUI
import UIKit

/// #771: the pairing code field backed by `UITextField` so the visibly edited text always equals the
/// accepted code. The shared `PairingCodeInput` rule decides every edit before it reaches the field:
/// supported digits are normalised and shown as ASCII digits in reading order, and an invalid or overlong
/// edit is refused without ever appearing in the field. Alignment follows the layout direction so the
/// placeholder stays right-aligned in Arabic while the digits keep their left-to-right numeric order.
struct PairingCodeField: UIViewRepresentable {
    let text: String
    let onAccept: (String) -> Void
    let onReject: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = .numberPad
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.semanticContentAttribute = .forceLeftToRight
        field.textAlignment = .left
        field.font = UIFont.preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.accessibilityLabel = L10n.tr("pair_code_field")
        field.accessibilityIdentifier = A11yID.pairCode
        field.text = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
            moveCursorToEnd(uiView)
        }
    }

    private func moveCursorToEnd(_ field: UITextField) {
        if let end = field.position(from: field.endOfDocument, offset: 0) {
            field.selectedTextRange = field.textRange(from: end, to: end)
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PairingCodeField

        init(_ parent: PairingCodeField) {
            self.parent = parent
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            let current = textField.text ?? ""
            guard let swiftRange = Range(range, in: current) else { return false }
            let proposed = current.replacingCharacters(in: swiftRange, with: string)
            switch PairingCodeInput.apply(proposed) {
            case .accept(let value):
                textField.text = value
                // Keep the caret at the boundary of the edit, not at the end: a mid-string deletion
                // followed by a replacement digit must stay in the corrected position.
                let offset = min(max(0, range.location + string.utf16.count), value.utf16.count)
                if let position = textField.position(from: textField.beginningOfDocument, offset: offset) {
                    textField.selectedTextRange = textField.textRange(from: position, to: position)
                }
                parent.onAccept(value)
            case .reject:
                parent.onReject()
            }
            return false
        }
    }
}
#endif
