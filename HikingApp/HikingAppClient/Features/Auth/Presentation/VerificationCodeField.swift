import SwiftUI

struct VerificationCodeField: View {
    @Binding var code: String
    var length: Int = 6
    var underlined = false
    var onComplete: (() -> Void)? = nil
    @FocusState private var isKeyboardShowing: Bool

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<length, id: \.self) { index in
                if underlined {
                    Text(character(at: index)).font(.title.monospacedDigit().weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .overlay {
                            if isActive(index) { Capsule().fill(Color.hikingPine).frame(width: 2, height: 26) }
                        }
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(isActive(index) ? Color.hikingPine : Color(uiColor: .separator))
                                .frame(height: isActive(index) ? 2 : 1)
                        }
                        .accessibilityHidden(true)
                } else {
                    ZStack {
                        Text(character(at: index))
                            .font(.title3)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(width: 46, height: 54)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(borderColor(for: index), lineWidth: isActive(index) ? 2 : 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .background(
            TextField("", text: Binding(
                get: { code },
                set: { code = String($0.filter(\.isWholeNumber).prefix(length)) }
            ))
                .accessibilityLabel(L10n.text("auth.otp.title"))
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .focused($isKeyboardShowing)
        )
        .contentShape(Rectangle())
        .onTapGesture { isKeyboardShowing = true }
        .onAppear { isKeyboardShowing = true }
        .onChange(of: code) { _, value in
            guard value.count == length else { return }
            isKeyboardShowing = false
            DispatchQueue.main.async {
                onComplete?()
            }
        }
    }

    private func character(at index: Int) -> String {
        guard index < code.count else { return "" }
        let i = code.index(code.startIndex, offsetBy: index)
        return String(code[i])
    }

    private func isActive(_ index: Int) -> Bool {
        isKeyboardShowing && code.count == index
    }

    private func borderColor(for index: Int) -> Color {
        isActive(index) ? .yellow : .gray.opacity(0.6)
    }
}
