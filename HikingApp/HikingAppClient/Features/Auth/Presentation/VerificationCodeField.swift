import SwiftUI

/// A single native input keeps AutoFill, paste, keyboard and VoiceOver in sync.
/// Only the visual digits are redrawn. Never paint a second copy of the code.
struct VerificationCodeField: View {
    @Binding var code: String
    var length: Int = 6
    var underlined = false
    var errorMessage: String?
    var onComplete: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    static func normalized(_ input: String, length: Int) -> String {
        String(input.unicodeScalars.lazy.compactMap { scalar -> Character? in
            guard scalar.properties.numericType == .decimal,
                  let value = Character(scalar).wholeNumberValue else { return nil }
            return Character(String(value))
        }.prefix(max(0, length)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: Binding(
                get: { code },
                set: { code = Self.normalized($0, length: length) }
            ))
            .textFieldStyle(.plain)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
            .foregroundStyle(.clear).tint(.clear)
            .focused($focused)
            .accessibilityLabel(L10n.text("auth.otp.title"))
            .accessibilityIdentifier("otp.input")
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
            .overlay {
                HStack(spacing: 10) {
                    ForEach(0..<length, id: \.self) { index in
                        digit(at: index)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .environment(\.layoutDirection, .leftToRight)
            .onAppear { focused = enabled }
            .onChange(of: enabled) { _, enabled in
                if enabled && code.count < length { focused = true }
            }
            .onChange(of: code) { _, value in
                if value.count == length { onComplete?() }
                if value.isEmpty && enabled { focused = true }
            }
            OTPInlineError(message: errorMessage)
        }
    }

    @ViewBuilder private func digit(at index: Int) -> some View {
        let active = focused && enabled && code.count == index
        let border: Color = errorMessage != nil ? .red : active ? .hikingPine : Color(uiColor: .separator)
        let width: CGFloat = active ? 2 : 1
        Text(index < code.count ? String(code[code.index(code.startIndex, offsetBy: index)]) : "")
            .font((underlined ? Font.title : .title3).monospacedDigit().weight(.medium))
            .lineLimit(1).minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if !underlined {
                    RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .secondarySystemGroupedBackground))
                }
            }
            .overlay {
                if active { Capsule().fill(Color.hikingPine).frame(width: 2, height: 26) }
            }
            .overlay(alignment: .bottom) {
                if underlined {
                    Rectangle().fill(border).frame(height: width)
                } else {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(border, lineWidth: width)
                }
            }
    }
}

struct OTPInlineError: View {
    let message: String?

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("otp.error")
                .onChange(of: message, initial: true) { _, value in
                    AccessibilityNotification.Announcement(value).post()
                }
        }
    }
}
