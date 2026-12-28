import SwiftUI
import UIKit

/// Exposes the system input method's marked range so a draft never commits unfinished pinyin.
struct HikingReviewNotesField: UIViewRepresentable {
    @Binding var text: String
    @Binding var composing: Bool

    func makeUIView(context: Context) -> UITextView {
        let field = UITextView()
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.backgroundColor = .clear
        field.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        field.textContainer.lineFragmentPadding = 0
        field.text = text
        field.delegate = context.coordinator
        field.accessibilityLabel = L10n.ui("徒步心得")
        field.accessibilityIdentifier = "review.notes"
        return field
    }

    func updateUIView(_ field: UITextView, context: Context) {
        context.coordinator.parent = self
        if !field.isFirstResponder, field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: HikingReviewNotesField
        init(_ parent: HikingReviewNotesField) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            let marked = textView.markedTextRange != nil
            parent.composing = marked
            if !marked { parent.text = textView.text }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.composing = false
            parent.text = textView.text
        }
    }
}
