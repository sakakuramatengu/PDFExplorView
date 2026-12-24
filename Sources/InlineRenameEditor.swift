import SwiftUI
import UIKit

// The edit stays in the original row/cover, including the keyboard focus.
struct InlineRenameEditor: View {
    @Binding var name: String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SelectingNameField(text: $name, submit: save)
                .frame(height: 34)
            HStack(spacing: 8) {
                Button(action: cancel) { Image(systemName: "xmark.circle").font(.title3) }
                    .accessibilityLabel("名称変更をキャンセル")
                Spacer(minLength: 0)
                Button(action: save) { Image(systemName: "checkmark.circle.fill").font(.title3) }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("名称変更を確定")
            }.buttonStyle(.plain)
        }
    }
}

private struct SelectingNameField: UIViewRepresentable {
    @Binding var text: String
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> InitialFocusField {
        let field = InitialFocusField()
        field.text = text
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .body)
        field.autocorrectionType = .no
        field.returnKeyType = .done
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.accessibilityLabel = "新しい名称"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateUIView(_ field: InitialFocusField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SelectingNameField
        init(_ parent: SelectingNameField) { self.parent = parent }
        @objc func changed(_ sender: UITextField) { parent.text = sender.text ?? "" }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.submit()
            return false
        }
    }

    final class InitialFocusField: UITextField {
        private var didFocus = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !didFocus else { return }
            didFocus = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.becomeFirstResponder()
                self.selectAll(nil)
            }
        }
    }
}
