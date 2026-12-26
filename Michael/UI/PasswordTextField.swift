import SwiftUI
import UIKit

/// PasswordTextField is a password field whose text can be shown. It's a
/// UIKit text field because SwiftUI can't turn off smart punctuation. With
/// the password shown, the keyboard would change "--" to "—" and straight
/// quotes to curly ones as they're typed, changing the password.
struct PasswordTextField: UIViewRepresentable {
    var placeholder: String
    @Binding var text: String
    var showsText: Bool
    var contentType: UITextContentType
    var returnKey: UIReturnKeyType
    @Binding var isFocused: Bool
    var identifier: String
    var onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        // The password is taken exactly as typed.
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.font = UIFont.preferredFont(forTextStyle: .callout)
        field.adjustsFontForContentSizeCategory = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.accessibilityIdentifier = identifier
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        // Setting the text moves the cursor to the end, so it's set only
        // when it differs.
        if field.text != text {
            field.text = text
        }
        field.placeholder = placeholder
        field.textContentType = contentType
        field.returnKeyType = returnKey
        if field.isSecureTextEntry == showsText {
            field.isSecureTextEntry = !showsText
            // A hidden field clears its text when typing resumes, so that
            // a password is typed again from the start after returning to
            // the field. Hiding the password while typing it isn't that, so
            // the text is put back as typed input, which the field keeps.
            if !showsText && field.isFirstResponder {
                let typed = field.text ?? ""
                field.text = ""
                field.insertText(typed)
            }
        }
        // Focus changes go to UIKit after SwiftUI's update, because the
        // delegate reports them back into isFocused.
        if isFocused && !field.isFirstResponder {
            Task {
                field.becomeFirstResponder()
            }
        } else if !isFocused && field.isFirstResponder {
            Task {
                field.resignFirstResponder()
            }
        }
    }

    /// SizeThatFits gives the field the height of its text, as a SwiftUI text
    /// field has. A UIKit view otherwise takes all the height it's offered.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: UITextField, context: Context) -> CGSize? {
        let natural = field.intrinsicContentSize
        return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator(parent: self)
    }

    /// Coordinator passes the UIKit field's changes back to SwiftUI.
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PasswordTextField

        init(parent: PasswordTextField) {
            self.parent = parent
        }

        @objc func textChanged(_ field: UITextField) {
            let newText = field.text ?? ""
            if parent.text != newText {
                parent.text = newText
            }
        }

        func textFieldDidBeginEditing(_ field: UITextField) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}
