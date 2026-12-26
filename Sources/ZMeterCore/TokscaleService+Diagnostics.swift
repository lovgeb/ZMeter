import Foundation

public extension TokscaleService {
    /// Resolves a CLI binary without mutating cached `UserDefaults` entries.
    func resolveBinaryReadOnly(for tool: CLITool) -> String? {
        pathLock.lock()
        let cached = cachedBinaries[tool]
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: tool.defaultsKey), isExecutableFile(saved) {
            return saved
        }
        if let candidate = candidatePaths(for: tool).first(where: { isExecutableFile($0) }) {
            return candidate
        }
        if isNegativelyCached(tool) {
            return nil
        }
        return shellWhichProvider(tool.command)
    }
}
