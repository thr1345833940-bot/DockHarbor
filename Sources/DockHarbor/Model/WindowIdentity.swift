import CoreGraphics
import Foundation

/// IDs belong to this DockHarbor session. Neither the app's title nor its z-order is an identity.
struct WindowIdentityTable<Element> {
    struct Candidate {
        var element: Element
        var number: CGWindowID?
        var title: String
        var isMenuProxy = false
    }

    struct Record {
        let id: UInt64
        let ordinal: Int
        var candidate: Candidate
        var needsNumber: Bool
    }

    private var nextID: UInt64 = 0
    private var nextOrdinal: [pid_t: Int] = [:]
    private var records: [pid_t: [Record]] = [:]

    /// Replace a successful snapshot. Never recycle a token, even if a window server number
    /// reappears after a window was removed. An unavailable AX snapshot must not call this method.
    mutating func update(pid: pid_t, candidates: [Candidate], equal: (Element, Element) -> Bool,
                         canRebind: (Record) -> Bool = { _ in false },
                         retainMissing: (Record) -> Bool = { _ in false }) -> [Record] {
        var previous = records[pid] ?? []
        var result: [Record] = []
        let counts = Dictionary(grouping: candidates, by: \.title).mapValues(\.count)
        for candidate in candidates {
            // Reject duplicated AX elements in the same scan, including duplicate recovery paths.
            guard !result.contains(where: { Self.matches($0.candidate, candidate, equal: equal) }) else { continue }
            let matches = previous.indices.filter {
                let prior = previous[$0]
                return Self.matches(prior.candidate, candidate, equal: equal)
                    && (equal(prior.candidate.element, candidate.element) || canRebind(prior))
            }
            if matches.count == 1, let index = matches.first {
                var record = previous.remove(at: index)
                record.candidate = candidate
                record.needsNumber = record.needsNumber || counts[candidate.title, default: 0] > 1
                result.append(record)
            } else {
                nextID &+= 1
                nextOrdinal[pid, default: 0] += 1
                result.append(Record(id: nextID, ordinal: nextOrdinal[pid] ?? 1,
                                     candidate: candidate, needsNumber: counts[candidate.title, default: 0] > 1))
            }
        }
        records[pid] = result + previous.filter(retainMissing)
        return result.sorted { $0.ordinal < $1.ordinal }
    }

    func snapshot(pid: pid_t) -> [Record] { records[pid] ?? [] }

    func record(pid: pid_t, id: UInt64) -> Record? {
        records[pid]?.first { $0.id == id }
    }

    mutating func remove(pid: pid_t, element: Element, equal: (Element, Element) -> Bool) {
        records[pid]?.removeAll { equal($0.candidate.element, element) }
    }

    mutating func forget(pid: pid_t) {
        records.removeValue(forKey: pid)
        nextOrdinal.removeValue(forKey: pid)
    }

    static func matches(_ a: Candidate, _ b: Candidate, equal: (Element, Element) -> Bool) -> Bool {
        guard a.isMenuProxy == b.isMenuProxy else { return false }
        // Menu item identity is only a proxy for a uniquely named window. A reused menu item with
        // a different title must never acquire the old reference.
        if a.isMenuProxy { return a.title == b.title && equal(a.element, b.element) }
        if let x = a.number, let y = b.number { return x == y }
        return equal(a.element, b.element)
    }
}


enum WindowInteractionPolicy {
    static func shouldMinimize(
        frontmost: Bool, focused: Bool, minimized: Bool, fullScreen: Bool, offSpace: Bool, menuProxy: Bool
    ) -> Bool {
        frontmost && focused && !minimized && !fullScreen && !offSpace && !menuProxy
    }
}

/// Only an unambiguous match is safe. Window server enumeration order may differ from AX order.
enum WindowPreviewMatcher {
    struct Candidate {
        var pid: pid_t
        var number: CGWindowID
        var title: String
        var frame: CGRect
    }

    static func match(_ reference: WindowRef, candidates: [Candidate]) -> Int? {
        let indices = candidates.indices.filter { candidates[$0].pid == reference.pid }
        let matches: [Int]
        if let number = reference.windowNumber {
            matches = indices.filter { candidates[$0].number == number }
        } else if let frame = reference.frame {
            matches = indices.filter {
                let candidate = candidates[$0]
                return candidate.title == reference.title
                    && abs(candidate.frame.minX - frame.minX) <= 2
                    && abs(candidate.frame.minY - frame.minY) <= 2
                    && abs(candidate.frame.width - frame.width) <= 2
                    && abs(candidate.frame.height - frame.height) <= 2
            }
        } else {
            return nil
        }
        return matches.count == 1 ? matches.first : nil
    }
}
