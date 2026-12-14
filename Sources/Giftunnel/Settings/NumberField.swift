import SwiftUI
import GiftunnelCore

/// A number field of the Settings window held within `range` (`Config.Limits`): over
/// the maximum while typing, it shows the maximum; under the minimum, it becomes the
/// minimum when the field is left or Return is pressed.
/// `optional`: empty means nil (the default), else empty means 0 until the field is left.
struct NumberField: View {
    @Binding var value: Int?
    let range: ClosedRange<Int>
    var prompt: String?
    var width: CGFloat = 64
    var optional = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: Binding(
            get: {
                guard let value else { return "" }
                // A field that cannot be 0 shows 0 as empty while it is typed.
                return value == 0 && !range.contains(0) ? "" : String(value)
            },
            set: { text in
                let typed = Config.Limits.typing(text, in: range)
                value = typed ?? (optional ? nil : 0)
            }
        ), prompt: prompt.map(Text.init))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .font(.body.monospacedDigit())
        .frame(width: width)
        .focused($focused)
        .onSubmit(settle)
        .onChange(of: focused) { _, isFocused in if !isFocused { settle() } }
        .help("\(ConfigValidation.describe(range))\(optional ? " (empty: the default)" : "")")
    }

    private func settle() {
        guard let current = value else { return }
        let settled = Config.Limits.settled(current, in: range)
        if settled != current { value = settled }
    }
}

extension NumberField {
    /// A field that always holds a number.
    init(_ value: Binding<Int>, range: ClosedRange<Int>, prompt: String? = nil, width: CGFloat = 64) {
        self.init(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0 ?? 0 }),
                  range: range, prompt: prompt, width: width)
    }

    /// A field that may be empty (nil: the default value).
    init(optional value: Binding<Int?>, range: ClosedRange<Int>, prompt: String? = nil, width: CGFloat = 64) {
        self.init(value: value, range: range, prompt: prompt, width: width, optional: true)
    }
}
