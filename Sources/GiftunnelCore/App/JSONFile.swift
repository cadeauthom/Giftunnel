import Foundation

/// The JSON the app writes for people to read (config files, exported profiles,
/// state.json, `--json` output): pretty-printed, sorted keys, `/` not escaped, ending
/// with a newline. The control socket uses compact one-line JSON instead.
enum JSONFile {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}
