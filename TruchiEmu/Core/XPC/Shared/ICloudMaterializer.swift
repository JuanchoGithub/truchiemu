import Foundation

/// Detects and materializes iCloud "dataless" placeholder files.
///
/// When Desktop & Documents sync is on, macOS can evict a file's contents to
/// iCloud while leaving a placeholder on disk. `FileManager.fileExists(atPath:)`
/// still returns `true`, but any read fails until the OS downloads the data.
/// Emulator cores (e.g. Play! reading PS2 memory cards, or any core loading a
/// BIOS/save) then behave as if the file is missing/corrupt.
///
/// Use `ensureMaterialized(at:)` before handing a path to a core so the bytes
/// are guaranteed to be on local disk.
enum ICloudMaterializer {

    /// Returns `true` if the item at `url` is an iCloud placeholder whose
    /// contents are not yet downloaded to local storage.
    static func isDataless(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return false
        }
        guard values.isUbiquitousItem == true else {
            return false
        }
        // .current / .downloaded => bytes are local. .notDownloaded => placeholder.
        return values.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// Ensures the item at `url` has its contents available locally, downloading
    /// it from iCloud if it is a dataless placeholder. Blocks up to `timeout`
    /// seconds while the download completes.
    ///
    /// - Returns: `true` if the item exists and is (now) materialized, `false`
    ///   if it does not exist or could not be downloaded within `timeout`.
    @discardableResult
    static func ensureMaterialized(at url: URL, timeout: TimeInterval = 30) -> Bool {
        return ensureMaterialized(at: url, deadline: Date().addingTimeInterval(timeout))
    }

    private static func ensureMaterialized(at url: URL, deadline: Date) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        guard isDataless(url) else { return true }

        LoggerService.info(category: "iCloud", "Materializing dataless item: \(url.path)")
        do {
            try fm.startDownloadingUbiquitousItem(at: url)
        } catch {
            LoggerService.error(category: "iCloud", "startDownloadingUbiquitousItem failed for \(url.path): \(error.localizedDescription)")
            return false
        }

        while Date() < deadline {
            if !isDataless(url) {
                LoggerService.info(category: "iCloud", "Materialized: \(url.path)")
                return true
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        LoggerService.warning(category: "iCloud", "Timed out materializing: \(url.path)")
        return false
    }

    /// Recursively materializes every dataless placeholder under `directory`.
    /// Directories in iCloud can also contain evicted children (e.g. an entire
    /// PS2 memory-card folder), so this walks the tree and downloads each item.
    ///
    /// `budget` is shared across the whole walk — it bounds the total wait rather
    /// than applying a per-item timeout. A directory with many evicted children
    /// therefore can't stall the caller for minutes (which previously blocked the
    /// XPC service's connection queue while it was mid-launch).
    ///
    /// - Returns: `true` if the directory exists and all encountered items are
    ///   materialized, `false` if it does not exist or something timed out.
    @discardableResult
    static func ensureDirectoryMaterialized(at directory: URL, budget: TimeInterval = 15) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }

        // Fast path: if the directory root itself is not an iCloud item, none
        // of its children can be dataless placeholders either. Skipping the
        // recursive walk avoids enumerating thousands of files under non-iCloud
        // directories (e.g. the System folder with ~2949 entries).
        let rootKeys: Set<URLResourceKey> = [.isUbiquitousItemKey]
        if let rootValues = try? directory.resourceValues(forKeys: rootKeys),
           rootValues.isUbiquitousItem == false {
            return true
        }

        let deadline = Date().addingTimeInterval(budget)
        var allOK = true
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return ensureMaterialized(at: directory, deadline: deadline)
        }
        for case let child as URL in enumerator {
            if Date() >= deadline { break }
            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true { continue }
            if !ensureMaterialized(at: child, deadline: deadline) {
                allOK = false
            }
        }
        return allOK
    }
}
