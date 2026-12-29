import Foundation

/// OpenChamber drives OpenCode instances; session state lives in OpenCode's
/// own store `~/.local/share/opencode/opencode.db` (`session_v2`). Each
/// session names its agent mode and model, and tokscale already scans
/// OpenCode as the "opencode" client — so this reader is metadata-only
/// (OmpReader precedent): which sessions run, on which models, how fresh.
public struct OpenChamberSummary: Equatable, Sendable {
    public var hosted: [HostedAgent] = []
    public var activeProjects: [ProjectIdentity] = []
    public var lastActivity: Date? { hosted.first?.lastActivity }

    public init(hosted: [HostedAgent] = [], activeProjects: [ProjectIdentity] = []) {
        self.hosted = hosted
        self.activeProjects = activeProjects
    }
}

public final class OpenChamberReader {
    public static let shared = OpenChamberReader()
    public static let clientID = "openchamber"
    /// Activity within this window counts the host as "working now".
    public static let activeWindow: TimeInterval = 15 * 60
    /// Sessions whose latest update falls this close to the newest one count
    /// as running together — parallel audit runs are the normal shape.
    public static let liveWindow: TimeInterval = 15 * 60

    private let queue = DispatchQueue(label: "zmeter.openchamber", qos: .utility)
    private let lock = NSLock()
    private let customDBURL: URL?
    private var cachedSignature: SQLiteFileSignature?
    private var cachedSummary: OpenChamberSummary?

    /// Counter for unit tests verifying idle file-signature skips.
    private(set) var databaseOpenCount = 0

    public init(dbURL: URL? = nil) {
        customDBURL = dbURL
    }

    private var dbURL: URL {
        customDBURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/share/opencode/opencode.db")
    }

    public func summary(completion: @escaping (OpenChamberSummary) -> Void) {
        queue.async {
            completion(self.summarySync())
        }
    }

    public func summarySync() -> OpenChamberSummary {
        lock.lock()
        defer { lock.unlock() }

        let path = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            cachedSignature = nil
            cachedSummary = nil
            return OpenChamberSummary()
        }

        let currentSignature = ReadOnlySQLite.fileSignature(at: path)
        if let currentSignature, cachedSignature == currentSignature, let cachedSummary {
            return cachedSummary
        }

        databaseOpenCount += 1
        let queried = try? ReadOnlySQLite.withDatabase(at: path, tempPrefix: "openchamber") { database in
            try queryHosted(using: database)
        }
        guard let queried else {
            return OpenChamberSummary()
        }

        let summary = OpenChamberSummary(hosted: queried.hosted, activeProjects: queried.projects)
        cachedSignature = currentSignature
        cachedSummary = summary
        return summary
    }

    private struct SessionRow {
        let model: String?
        let updated: Date
        let workspace: String?
    }

    /// Newest sessions within the live window, one entry per model (recency
    /// order): parallel sessions on one model collapse into a single line.
    private func queryHosted(
        using database: ReadOnlySQLite
    ) throws -> (hosted: [HostedAgent], projects: [ProjectIdentity]) {
        let workspaceColumn = detectWorkspaceColumn(using: database)
        let selectCols = workspaceColumn.map { "json_extract(model, '$.id'), time_updated, \($0)" }
            ?? "json_extract(model, '$.id'), time_updated"
        var sessions: [SessionRow] = []
        try database.query("""
        SELECT \(selectCols)
        FROM session_v2
        ORDER BY time_updated DESC LIMIT 25
        """) { stmt in
            let updated = Date(timeIntervalSince1970: Double(ReadOnlySQLite.int64(stmt, 1)) / 1000)
            let workspace = workspaceColumn != nil ? ReadOnlySQLite.text(stmt, 2) : nil
            sessions.append(SessionRow(model: ReadOnlySQLite.text(stmt, 0), updated: updated, workspace: workspace))
        }
        guard let newest = sessions.first?.updated else { return ([], []) }

        var hosted: [HostedAgent] = []
        var projects: [ProjectIdentity] = []
        var seenModels = Set<String>()
        var seenProjects = Set<String>()
        for session in sessions where newest.timeIntervalSince(session.updated) <= Self.liveWindow {
            if let identity = ProjectPathSanitizer.sanitize(session.workspace),
               seenProjects.insert(identity.projectKey).inserted
            {
                projects.append(identity)
            }
            let model = session.model ?? "unknown"
            guard seenModels.insert(model).inserted else { continue }
            hosted.append(HostedAgent(agentID: "opencode", model: model, lastActivity: session.updated))
        }
        return (hosted, projects)
    }

    private func detectWorkspaceColumn(using database: ReadOnlySQLite) -> String? {
        var columns = Set<String>()
        try? database.query("PRAGMA table_info(session_v2)") { stmt in
            if let name = ReadOnlySQLite.text(stmt, 1) {
                columns.insert(name.lowercased())
            }
        }
        for candidate in ["directory", "cwd", "workspace"] where columns.contains(candidate) {
            return candidate
        }
        return nil
    }
}
