import Foundation

/// Merges independent tool claims into one tap configuration. A rejected new claim restores
/// the previously working configuration when possible; a broken tap invalidates its owners.
@MainActor
final class ToolboxInputCoordinator {
    private var shuttingDown = false
    private var claims: [String: InputInterceptHub.Options] = [:]
    private let configure: (InputInterceptHub.Options) -> Bool
    var onLost: ((Set<String>, Bool) -> Void)?

    init(configure: @escaping (InputInterceptHub.Options) -> Bool) {
        self.configure = configure
    }

    static func merge(_ claims: [String: InputInterceptHub.Options]) -> InputInterceptHub.Options {
        InputInterceptHub.Options(
            keyboardUntil: claims.values.compactMap(\.keyboardUntil).max(),
            reverseVertical: claims.values.contains(where: \.reverseVertical),
            reverseHorizontal: claims.values.contains { $0.reverseVertical && $0.reverseHorizontal })
    }

    func claim(_ id: String, _ options: InputInterceptHub.Options) -> Bool {
        guard !shuttingDown else { return false }
        // A keyboard lock has one deadline and a single recovery UI. Composite tools use
        // the registered keyboard-lock tool rather than creating a competing lock lease.
        if options.keyboardUntil != nil && claims.contains(where: { $0.key != id && $0.value.keyboardUntil != nil }) {
            return false
        }
        let previous = claims
        claims[id] = options.mask == 0 ? nil : options
        let old = Self.merge(previous), new = Self.merge(claims)
        if old == new || configure(new) { return true }
        claims = previous
        if !configure(old) { failed() }
        return false
    }

    func release(_ id: String) {
        let old = Self.merge(claims)
        claims.removeValue(forKey: id)
        let new = Self.merge(claims)
        if old != new && !configure(new) { failed() }
    }

    func failed() {
        let affected = Set(claims.keys)
        claims.removeAll()
        _ = configure(.init())
        if !affected.isEmpty { onLost?(affected, false) }
    }

    func lockExpired() {
        let affected = Set(claims.filter { $0.value.keyboardUntil != nil }.keys)
        for id in affected { claims.removeValue(forKey: id) }
        if !configure(Self.merge(claims)) { failed() }
        if !affected.isEmpty { onLost?(affected, true) }
    }

    func shutdown() {
        shuttingDown = true
        claims.removeAll()
        _ = configure(.init())
    }
}
