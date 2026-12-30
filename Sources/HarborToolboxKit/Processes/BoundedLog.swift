import Foundation

/// Bounded chunk deque. Incoming bytes are scanned once; discarded chunks are compacted
/// occasionally. Hidden services do not materialize strings or copy the whole ring on every read.
struct BoundedLog: Sendable {
    private var chunks: [Data] = []
    private var head = 0
    private var offset = 0
    private var byteCount = 0
    private var newlineCount = 0
    let byteLimit: Int
    let lineLimit: Int

    init(byteLimit: Int = 256 * 1024, lineLimit: Int = 500) {
        self.byteLimit = max(1, byteLimit)
        self.lineLimit = max(1, lineLimit)
    }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        let incoming = Data(data.suffix(byteLimit))
        chunks.append(incoming)
        byteCount += incoming.count
        newlineCount += incoming.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        discard(max(0, byteCount - byteLimit))
        let partialLine = byteCount > 0 && chunks.last?.last != 10 ? 1 : 0
        while newlineCount + partialLine > lineLimit, head < chunks.count {
            let chunk = chunks[head]
            let start = chunk.index(chunk.startIndex, offsetBy: offset)
            if let newline = chunk[start...].firstIndex(of: 10) {
                discard(chunk.distance(from: start, to: newline) + 1)
            } else {
                discard(chunk.count - offset)
            }
        }
        if head >= 32 && head * 2 >= chunks.count {
            chunks.removeFirst(head)
            head = 0
        }
    }

    private mutating func discard(_ count: Int) {
        var remaining = count
        while remaining > 0 && head < chunks.count {
            let chunk = chunks[head]
            let size = min(remaining, chunk.count - offset)
            let start = chunk.index(chunk.startIndex, offsetBy: offset)
            let end = chunk.index(start, offsetBy: size)
            newlineCount -= chunk[start..<end].reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
            byteCount -= size
            remaining -= size
            offset += size
            if offset == chunk.count { head += 1; offset = 0 }
        }
    }

    mutating func clear() {
        chunks.removeAll(keepingCapacity: false)
        head = 0
        offset = 0
        byteCount = 0
        newlineCount = 0
    }

    var bytes: Data {
        guard head < chunks.count else { return Data() }
        var result = Data(capacity: byteCount)
        result.append(chunks[head].dropFirst(offset))
        for chunk in chunks.dropFirst(head + 1) { result.append(chunk) }
        return result
    }

    var text: String { String(decoding: bytes, as: UTF8.self) }
}
