import Darwin
import Foundation

public enum FileCleanupOutcome: Sendable, Codable, Hashable {
    case removed
    case alreadyMissing
    case failed(String)
}

public struct FileCleanupReport: Sendable, Codable, Hashable {
    public let pathDescription: String
    public let outcome: FileCleanupOutcome
    public let preservedPreviousGoodFile: Bool

    public init(
        pathDescription: String,
        outcome: FileCleanupOutcome,
        preservedPreviousGoodFile: Bool
    ) {
        self.pathDescription = pathDescription
        self.outcome = outcome
        self.preservedPreviousGoodFile = preservedPreviousGoodFile
    }
}

public struct AtomicLoadResult<T: Sendable>: Sendable {
    public let value: T?
    public let wasQuarantined: Bool
    public let quarantineRelativePath: String?

    public init(
        value: T?,
        wasQuarantined: Bool = false,
        quarantineRelativePath: String? = nil
    ) {
        self.value = value
        self.wasQuarantined = wasQuarantined
        self.quarantineRelativePath = quarantineRelativePath
    }
}

/// Atomic JSON persistence store using temp-sibling replacement, corrupt-file quarantine
/// (never silent wiping), and non-crashing cleanup for already-missing disposable files (P8).
public actor AtomicFileStore {
    public nonisolated let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory.standardizedFileURL
    }

    public func save<T: Encodable & Sendable>(_ value: T, to relativePath: String) throws {
        let fm = FileManager.default
        let safePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let targetURL = safePath.resolvedURL
        let parentURL = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)

        let tempFilename = ".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp"
        let tempURL = parentURL.appendingPathComponent(tempFilename, isDirectory: false)

        do {
            #if os(iOS)
            try data.write(to: tempURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: tempURL, options: [.atomic])
            #endif

            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(
                    targetURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
        } catch {
            _ = Self.removeDisposableFile(at: tempURL, preservedPreviousGoodFile: true)
            throw error
        }
    }

    public func saveRawData(_ data: Data, to relativePath: String) throws {
        let fm = FileManager.default
        let safePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let targetURL = safePath.resolvedURL
        let parentURL = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            #if os(iOS)
            try data.write(to: tempURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: tempURL, options: [.atomic])
            #endif

            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(
                    targetURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: .usingNewMetadataOnly
                )
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
        } catch {
            _ = Self.removeDisposableFile(at: tempURL, preservedPreviousGoodFile: true)
            throw error
        }
    }

    public func load<T: Decodable & Sendable>(
        _ type: T.Type,
        from relativePath: String,
        quarantineIfCorrupt: Bool = true
    ) throws -> AtomicLoadResult<T> {
        let fm = FileManager.default
        let safePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        let targetURL = safePath.resolvedURL

        guard fm.fileExists(atPath: targetURL.path) else {
            return AtomicLoadResult(value: nil)
        }

        let data = try Data(contentsOf: targetURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            let decoded = try decoder.decode(type, from: data)
            return AtomicLoadResult(value: decoded)
        } catch {
            guard quarantineIfCorrupt else {
                throw error
            }
            let quarantinePath = try quarantineCorruptFile(at: targetURL, originalRelativePath: safePath.relativePath)
            return AtomicLoadResult(
                value: nil,
                wasQuarantined: true,
                quarantineRelativePath: quarantinePath
            )
        }
    }

    public func loadRawData(from relativePath: String) throws -> Data? {
        let fm = FileManager.default
        let safePath = try SafePath.resolve(relativePath: relativePath, inside: rootDirectory)
        guard fm.fileExists(atPath: safePath.resolvedURL.path) else {
            return nil
        }
        return try Data(contentsOf: safePath.resolvedURL)
    }

    public func exists(at relativePath: String) -> Bool {
        let fm = FileManager.default
        guard let safePath = try? SafePath.resolve(relativePath: relativePath, inside: rootDirectory) else {
            return false
        }
        return fm.fileExists(atPath: safePath.resolvedURL.path)
    }

    public func removeDisposableFile(
        at relativePath: String,
        preservedPreviousGoodFile: Bool = true
    ) -> FileCleanupReport {
        guard let safePath = try? SafePath.resolve(relativePath: relativePath, inside: rootDirectory) else {
            return FileCleanupReport(
                pathDescription: relativePath,
                outcome: .failed("Path failed boundary validation."),
                preservedPreviousGoodFile: preservedPreviousGoodFile
            )
        }
        return Self.removeDisposableFile(
            at: safePath.resolvedURL,
            preservedPreviousGoodFile: preservedPreviousGoodFile
        )
    }

    /// Safely cleans up a disposable export or staging file (P8).
    /// Treats nil URLs and already-deleted files as cleaned, never trapping or wiping good backups.
    public static func removeDisposableFile(
        at url: URL?,
        preservedPreviousGoodFile: Bool = true
    ) -> FileCleanupReport {
        guard let url else {
            return FileCleanupReport(
                pathDescription: "<none>",
                outcome: .alreadyMissing,
                preservedPreviousGoodFile: preservedPreviousGoodFile
            )
        }

        let nameOnly = url.lastPathComponent
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return FileCleanupReport(
                pathDescription: nameOnly,
                outcome: .alreadyMissing,
                preservedPreviousGoodFile: preservedPreviousGoodFile
            )
        }

        do {
            try fm.removeItem(at: url)
            return FileCleanupReport(
                pathDescription: nameOnly,
                outcome: .removed,
                preservedPreviousGoodFile: preservedPreviousGoodFile
            )
        } catch let error as NSError {
            if (error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)) {
                return FileCleanupReport(
                    pathDescription: nameOnly,
                    outcome: .alreadyMissing,
                    preservedPreviousGoodFile: preservedPreviousGoodFile
                )
            }
            return FileCleanupReport(
                pathDescription: nameOnly,
                outcome: .failed("Cleanup failed with code \(error.code)."),
                preservedPreviousGoodFile: preservedPreviousGoodFile
            )
        }
    }

    private func quarantineCorruptFile(at sourceURL: URL, originalRelativePath: String) throws -> String {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let sanitizedName = SafePath.sanitizeDisplayFilename(
            originalRelativePath.replacingOccurrences(of: "/", with: "_"),
            fallback: "state.json"
        )
        let quarantineRelative = "Quarantine/\(sanitizedName).\(stamp).\(UUID().uuidString.prefix(8)).corrupt"
        let dest = try SafePath.resolve(relativePath: quarantineRelative, inside: rootDirectory)
        try fm.createDirectory(
            at: dest.resolvedURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fm.moveItem(at: sourceURL, to: dest.resolvedURL)
        return dest.relativePath
    }
}
