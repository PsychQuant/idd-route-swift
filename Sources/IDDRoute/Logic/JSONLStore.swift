import Foundation

/// Append-only JSONL store for `RoutingDecision` records.
///
/// Each record serializes to a single line; the file is opened for `append`
/// on every write. `loadAll()` reads the whole file into memory at once and
/// then decodes it line by line.
///
/// File layout: one JSON object per line. Empty lines are tolerated and
/// skipped. Malformed lines are reported via `LoadResult.warnings` rather
/// than throwing — the recommendation engine should be robust to a few
/// corrupted records (a manually-edited line shouldn't break aggregation).
public struct JSONLStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public init(path: String) {
        self.url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    // MARK: - Write

    /// Append a record to the file, creating parent directories if needed.
    /// Atomic with respect to a single process (uses POSIX `O_APPEND`); cross-process
    /// concurrent writes may interleave bytes — acceptable since IDD skill
    /// invocations are single-threaded per session.
    public func append(_ decision: RoutingDecision) throws {
        try ensureParentDir()

        let data = try RoutingDecision.jsonEncoder.encode(decision)
        var line = data
        line.append(0x0A) // '\n'

        if !FileManager.default.fileExists(atPath: url.path) {
            try line.write(to: url)
            return
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    // MARK: - Read

    public struct LoadResult: Sendable {
        public let decisions: [RoutingDecision]
        public let warnings: [String]
        public init(decisions: [RoutingDecision], warnings: [String]) {
            self.decisions = decisions
            self.warnings = warnings
        }
    }

    /// Load all records. Returns empty array if file does not exist
    /// (treat missing file as cold start, not an error).
    public func loadAll() throws -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return LoadResult(decisions: [], warnings: [])
        }

        // Split the bytes, then decode each line on its own: a line that is
        // not valid UTF-8 is one malformed line (a warning), not a reason to
        // reject the whole file. Splitting on the 0x0A byte also handles CRLF
        // files; split as text, "\r\n" is a single `Character` and the whole
        // file was one line (#1).
        let raw = try Data(contentsOf: url)
        var decisions: [RoutingDecision] = []
        var warnings: [String] = []

        for (i, rawLine) in raw.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            guard let text = String(data: Data(rawLine), encoding: .utf8) else {
                warnings.append("line \(i + 1): not valid UTF-8")
                continue
            }
            // Also drops the "\r" of a CRLF line end.
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            do {
                let d = try RoutingDecision.jsonDecoder.decode(
                    RoutingDecision.self,
                    from: Data(line.utf8)
                )
                decisions.append(d)
            } catch {
                warnings.append("line \(i + 1): \(error.localizedDescription)")
            }
        }

        return LoadResult(decisions: decisions, warnings: warnings)
    }

    // MARK: - Helpers

    private func ensureParentDir() throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true
        )
    }
}
