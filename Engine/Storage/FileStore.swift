import Foundation

/// Preview and thumbnail files, one folder per month, in Application Support and excluded
/// from backup.
struct FileStore: Sendable {
    let root: URL
    /// Optional hook for tests to simulate disk-full write errors without filling a real volume.
    var writeOverride: (@Sendable (Data, URL) throws -> Void)?
    private var fileManager: FileManager { FileManager.default }

    init(root: URL, writeOverride: (@Sendable (Data, URL) throws -> Void)? = nil) {
        self.root = root
        self.writeOverride = writeOverride
    }

    /// The app's store: `Application Support/Previews`, kept out of iCloud backup.
    ///
    /// Not Caches: iOS empties Caches when the phone runs low on space, while the app is not
    /// running, and the database would go on saying the previews are here. Found out on a
    /// train is the worst time to find out, with no network to fetch them again. Space is
    /// given back the app's own way instead: tidy up and "Remove previews".
    static func standard() throws -> FileStore {
        let fileManager = FileManager.default
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let root = support.appendingPathComponent("Previews", isDirectory: true)
        // Builds before this one kept them in Caches: move them over once, same volume, instant.
        let caches = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let old = caches.appendingPathComponent("Previews", isDirectory: true)
        if fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: root.path) {
            try? fileManager.moveItem(at: old, to: root)
        }
        let store = FileStore(root: root)
        try store.prepare()
        return store
    }

    func prepare() throws {
        if !fileManager.fileExists(atPath: root.path) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func monthDirectory(_ month: MonthKey) -> URL {
        root.appendingPathComponent(month.string, isDirectory: true)
    }

    func url(assetId: String, month: MonthKey, size: ImmichClient.ThumbnailSize) -> URL {
        monthDirectory(month).appendingPathComponent("\(assetId)-\(size.rawValue).jpg")
    }

    func exists(assetId: String, month: MonthKey, size: ImmichClient.ThumbnailSize) -> Bool {
        fileManager.fileExists(atPath: url(assetId: assetId, month: month, size: size).path)
    }

    /// True when the file exists on disk and contains at least one byte (guards against empty
    /// truncated files left behind by a crash or full disk).
    func isUsable(assetId: String, month: MonthKey, size: ImmichClient.ThumbnailSize) -> Bool {
        let fileURL = url(assetId: assetId, month: month, size: size)
        guard fileManager.fileExists(atPath: fileURL.path) else { return false }
        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    func write(_ data: Data, assetId: String, month: MonthKey, size: ImmichClient.ThumbnailSize) throws {
        let directory = monthDirectory(month)
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let destination = url(assetId: assetId, month: month, size: size)
        if let writeOverride {
            try writeOverride(data, destination)
        } else {
            try data.write(to: destination, options: .atomic)
        }
    }

    /// Remove any files written for one asset (e.g. cleaning up a partial pair after a failed write).
    func remove(assetId: String, month: MonthKey) {
        for size in ImmichClient.ThumbnailSize.allCases {
            try? fileManager.removeItem(at: url(assetId: assetId, month: month, size: size))
        }
    }

    /// Delete every file of one month. Returns the bytes freed.
    @discardableResult
    func discardMonth(_ month: MonthKey) throws -> Int {
        let directory = monthDirectory(month)
        guard fileManager.fileExists(atPath: directory.path) else { return 0 }
        let freed = bytes(inMonth: month)
        try fileManager.removeItem(at: directory)
        return freed
    }

    func bytes(inMonth month: MonthKey) -> Int {
        directoryBytes(monthDirectory(month))
    }

    func totalBytes() -> Int {
        directoryBytes(root)
    }

    func months() -> [MonthKey] {
        let contents = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        return contents.compactMap(MonthKey.init).sorted(by: >)
    }

    private func directoryBytes(_ directory: URL) -> Int {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += values?.fileSize ?? 0
            }
        }
        return total
    }
}
