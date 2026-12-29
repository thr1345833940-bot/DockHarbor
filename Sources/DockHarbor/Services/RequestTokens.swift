import Foundation

/// Tracks the current request for each source. A late completion cannot consume a newer request.
struct RequestTokens {
    private var tokens: [String: UUID] = [:]

    func contains(_ id: String) -> Bool { tokens[id] != nil }

    mutating func begin(_ id: String) -> UUID {
        let token = UUID()
        tokens[id] = token
        return token
    }

    mutating func finish(_ id: String, token: UUID) -> Bool {
        guard tokens[id] == token else { return false }
        tokens.removeValue(forKey: id)
        return true
    }

    mutating func invalidate(_ id: String) { tokens.removeValue(forKey: id) }
    mutating func invalidateAll() { tokens.removeAll() }
}
