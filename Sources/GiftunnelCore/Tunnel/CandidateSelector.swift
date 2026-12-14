import Foundation

/// Decides which candidates of a profile may be tried (ARCHITECTURE §4.1 step 3, §7).
struct CandidateSelector {
    public let network: NetworkProvider

    public init(network: NetworkProvider) {
        self.network = network
    }

    /// `nil` if `candidate` may be tried, else the reason to skip it (for the log).
    /// `networks`: the named networks of the config.
    func skipReason(_ candidate: Config.Candidate, networks: [String: Config.Network]) -> String? {
        guard let name = candidate.whenNetwork else { return nil }
        guard let named = networks[name] else { return "no network named \"\(name)\"" }
        if named.isWiFi {
            switch network.wifi() {
            case .name(let current):
                return current == Data((named.ssid ?? "").utf8) ? nil : "not on network \"\(name)\" (Wi-Fi)"
            case .unknown(let reason):
                return "Wi-Fi name unknown (\(reason))"
            }
        }
        guard let mac = network.gateway()?.mac else { return "gateway not identified" }
        return mac == named.gatewayMac ? nil : "not on network \"\(name)\" (router)"
    }

    /// Index of the first candidate at or after `start` that may be tried, with the
    /// candidates skipped on the way.
    public func next(
        in candidates: [Config.Candidate], networks: [String: Config.Network], from start: Int
    ) -> (index: Int?, skipped: [(host: String, reason: String)]) {
        var skipped: [(String, String)] = []
        var index = start
        while index < candidates.count {
            if let reason = skipReason(candidates[index], networks: networks) {
                skipped.append((candidates[index].host, reason))
                index += 1
            } else {
                return (index, skipped)
            }
        }
        return (nil, skipped)
    }
}
