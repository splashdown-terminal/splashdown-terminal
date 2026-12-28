import Foundation

/// Cuts what is read of a growing file into lines. The file is named by a program, so a "line" that never
/// ends must not fill the memory: one longer than `limit` is left out, and reading goes on after it.
struct LineBuffer: Sendable {
    static let limit = 64 << 20
    /// No conversation comes near this; a file that does is not read at all.
    static let largestFile: UInt64 = 4 << 30

    var limit = LineBuffer.limit
    private(set) var partial = Data()
    private var skipping = false

    init(limit: Int = LineBuffer.limit) { self.limit = limit }

    /// The lines `data` completes, without their line breaks.
    mutating func lines(adding data: Data) -> [Data] {
        var found: [Data] = []
        var start = data.startIndex
        // memchr over the raw bytes: Data's own firstIndex(of:) goes through its storage for every byte,
        // which made it most of the time spent reading a week of transcripts.
        while start < data.endIndex, let end = LineBuffer.newline(in: data, from: start) {
            if skipping {
                skipping = false
            } else if partial.isEmpty {
                found.append(data[start..<end])
            } else {
                partial.append(data[start..<end])
                found.append(partial)
                partial = Data()
            }
            start = end + 1
        }
        guard start < data.endIndex, !skipping else { return found }
        if partial.count + (data.endIndex - start) > limit {
            partial = Data()
            skipping = true
        } else {
            partial.append(data[start...])
        }
        return found
    }

    private static func newline(in data: Data, from start: Int) -> Int? {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            let offset = start - data.startIndex
            guard let hit = memchr(base + offset, 0x0a, raw.count - offset) else { return nil }
            return data.startIndex + (UnsafeRawPointer(hit) - base)
        }
    }
}
