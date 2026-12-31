import Foundation

extension InstalledAgentDetector {
    /// Checks application directory modification times on the detector's utility queue
    /// and performs a full scan only when forced, missing inventory, or changed.
    /// Calls `completion` with the scanned inventory when a scan ran, or `nil` when skipped.
    func scanIfNeeded(
        since inventory: InstalledAgentInventory?,
        additionalClientIDs: Set<String> = [],
        force: Bool = false,
        completion: @escaping (InstalledAgentInventory?) -> Void
    ) {
        queue.async {
            let shouldScan = force || (inventory.map {
                self.applicationsDirectoryChanged(since: $0) || $0.needsCheck(for: additionalClientIDs)
            } ?? true)
            guard shouldScan else {
                completion(nil)
                return
            }
            completion(self.scanSync(additionalClientIDs: additionalClientIDs))
        }
    }
}
