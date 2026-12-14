import SwiftUI
import GiftunnelCore

/// Bindings that only let valid characters in.
@MainActor
enum Input {
    /// ssh destination: no whitespace or control characters, no leading `-`.
    static func host(_ value: Binding<String>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue },
            set: { text in
                var host = text.filter { !$0.isWhitespace && !$0.isControl }
                while host.hasPrefix("-") { host.removeFirst() }
                value.wrappedValue = host
            }
        )
    }

    /// Profile name: only letters, digits, ".", "_" and "-", no leading "-"
    /// (`ConfigValidation.validateProfileName`); other characters cannot be typed. A name
    /// longer than `maxProfileNameLength` is typed as is and reported until shortened
    /// (refusing it here would leave the field showing text the draft does not hold).
    static func name(_ value: Binding<String>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue },
            set: { text in
                let name = text.filter(ConfigValidation.isProfileNameCharacter)
                value.wrappedValue = String(name.drop(while: { $0 == "-" }))
            }
        )
    }
}

private extension Character {
    var isControl: Bool { unicodeScalars.contains(where: ConfigValidation.isControl) }
}
