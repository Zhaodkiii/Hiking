import SwiftUI

struct LoginLegalAgreementNote: View {
    let hasAgreed: Bool
    var shakeTrigger: Int
    var showsValidationHighlight: Bool
    let onOpenAgreementPrompt: () -> Void

    var body: some View {
        Button(action: onOpenAgreementPrompt) {
            HStack(spacing: 8) {
                Image(systemName: hasAgreed ? "checkmark.circle.fill" : "circle")
                    .font(.body).foregroundStyle(hasAgreed ? Color.hikingPine : .secondary)
                Text("\(lead) \(terms) \(join) \(privacy)")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(hasAgreed ? .isSelected : [])
        .background(showsValidationHighlight ? Color.red.opacity(0.08) : .clear, in: .rect(cornerRadius: 10))
        .shakeOnTrigger(shakeTrigger)
    }

    private var lead: Text { Text(L10n.text("auth.login.legal.checkbox_lead")) }
    private var terms: Text { Text(L10n.text("auth.login.legal.terms")).foregroundColor(.hikingPine) }
    private var join: Text { Text(L10n.text("auth.login.legal.conjunction")) }
    private var privacy: Text { Text(L10n.text("auth.login.legal.privacy")).foregroundColor(.hikingPine) }
}
