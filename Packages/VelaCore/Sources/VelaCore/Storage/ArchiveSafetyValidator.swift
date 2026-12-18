import CryptoKit
import Foundation

public struct ArchiveValidationPolicy: Sendable, Codable, Hashable {
    public let maxEntryCount: Int
    public let maxUncompressedTotalBytes: Int64
    public let maxSingleEntryBytes: Int64
    public let maxCompressionRatio: Double
    public let compressionRatioThresholdBytes: Int64
    public let minimumHeadroomBytes: Int64
    public let requiredSpaceMultiplier: Double

    public init(
        maxEntryCount: Int = 20_000,
        maxUncompressedTotalBytes: Int64 = 4_294_967_296,
        maxSingleEntryBytes: Int64 = 2_147_483_648,
        maxCompressionRatio: Double = 100.0,
        compressionRatioThresholdBytes: Int64 = 1_048_576,
        minimumHeadroomBytes: Int64 = 100 * 1024 * 1024,
        requiredSpaceMultiplier: Double = 2.0
    ) {
        self.maxEntryCount = max(1, maxEntryCount)
        self.maxUncompressedTotalBytes = max(1, maxUncompressedTotalBytes)
        self.maxSingleEntryBytes = max(1, maxSingleEntryBytes)
        self.maxCompressionRatio = max(1.0, maxCompressionRatio)
        self.compressionRatioThresholdBytes = max(1, compressionRatioThresholdBytes)
        self.minimumHeadroomBytes = max(0, minimumHeadroomBytes)
        self.requiredSpaceMultiplier = max(1.0, requiredSpaceMultiplier)
    }
}

public struct IPAPackageReport: Sendable, Codable, Hashable {
    public let sha256Digest: String
    public let compressedFileBytes: Int64
    public let totalUncompressedBytes: Int64
    public let entryCount: Int
    public let appBundleDirectory: String
    public let bundleIdentifier: String
    public let displayName: String
    public let marketingVersion: String
    public let buildNumber: String?
    public let minimumOSVersion: String?
    public let executableName: String
    public let supportedPlatforms: [String]
    public let embeddedExtensionBundleIDs: [String]
    public let machOInspection: MachOInspectionSummary
    public let isFairPlayEncrypted: Bool

    public init(
        sha256Digest: String,
        compressedFileBytes: Int64,
        totalUncompressedBytes: Int64,
        entryCount: Int,
        appBundleDirectory: String,
        bundleIdentifier: String,
        displayName: String,
        marketingVersion: String,
        buildNumber: String?,
        minimumOSVersion: String?,
        executableName: String,
        supportedPlatforms: [String],
        embeddedExtensionBundleIDs: [String],
        machOInspection: MachOInspectionSummary,
        isFairPlayEncrypted: Bool
    ) {
        self.sha256Digest = sha256Digest
        self.compressedFileBytes = compressedFileBytes
        self.totalUncompressedBytes = totalUncompressedBytes
        self.entryCount = entryCount
        self.appBundleDirectory = appBundleDirectory
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.minimumOSVersion = minimumOSVersion
        self.executableName = executableName
        self.supportedPlatforms = supportedPlatforms
        self.embeddedExtensionBundleIDs = embeddedExtensionBundleIDs
        self.machOInspection = machOInspection
        self.isFairPlayEncrypted = isFairPlayEncrypted
    }
}

/// Pure-Swift IPA safety validator defending against zip bombs, path traversal,
/// escaping symlinks, malformed Mach-O headers, low disk space, and FairPlay binaries.
public enum ArchiveSafetyValidator: Sendable {
    /// Streams SHA-256 over the file on disk, verifies available volume capacity, and validates the IPA.
    public static func validate(
        fileURL: URL,
        availableVolumeBytes: Int64? = nil,
        policy: ArchiveValidationPolicy = ArchiveValidationPolicy()
    ) throws -> IPAPackageReport {
        let digest = try streamingSHA256(of: fileURL)
        let resolvedAvailable = availableVolumeBytes ?? queryAvailableCapacity(for: fileURL)
        let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
        return try validateParsedArchive(
            data: data,
            precomputedDigest: digest,
            availableVolumeBytes: resolvedAvailable,
            policy: policy
        )
    }

    /// Validates an in-memory IPA archive (safe for slices with arbitrary `Data.startIndex`).
    public static func validate(
        archiveData: Data,
        availableVolumeBytes: Int64? = nil,
        policy: ArchiveValidationPolicy = ArchiveValidationPolicy()
    ) throws -> IPAPackageReport {
        let digest = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        return try validateParsedArchive(
            data: archiveData,
            precomputedDigest: digest,
            availableVolumeBytes: availableVolumeBytes,
            policy: policy
        )
    }

    public static func streamingSHA256(of fileURL: URL, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: max(4096, chunkSize)), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func validateParsedArchive(
        data: Data,
        precomputedDigest: String,
        availableVolumeBytes: Int64?,
        policy: ArchiveValidationPolicy
    ) throws -> IPAPackageReport {
        let reader = SafeDataReader(data: data)
        let entries = try ZIPArchiveReader.parseCentralDirectory(in: reader, maxEntryCount: policy.maxEntryCount)

        var totalUncompressed: Int64 = 0
        for entry in entries {
            guard entry.uncompressedSize <= UInt64(policy.maxSingleEntryBytes) else {
                throw VelaError.archiveUnsafe(
                    summary: "An archive entry exceeds the maximum permitted size.",
                    code: "ZIP_ENTRY_TOO_LARGE"
                )
            }
            let (newTotal, overflow) = totalUncompressed.addingReportingOverflow(Int64(entry.uncompressedSize))
            guard !overflow, newTotal <= policy.maxUncompressedTotalBytes else {
                throw VelaError.archiveUnsafe(
                    summary: "Archive uncompressed size exceeds the safety limit.",
                    code: "ZIP_TOTAL_SIZE_EXCEEDED"
                )
            }
            totalUncompressed = newTotal

            if Int64(entry.uncompressedSize) >= policy.compressionRatioThresholdBytes {
                let denominator = max(Double(entry.compressedSize), 1.0)
                let ratio = Double(entry.uncompressedSize) / denominator
                if ratio > policy.maxCompressionRatio {
                    throw VelaError.archiveUnsafe(
                        summary: "Archive triggered zip-bomb expansion protection (ratio \(Int(ratio))x).",
                        code: "ZIP_BOMB_RATIO"
                    )
                }
            }

            if entry.isSymlink {
                let linkBytes = try ZIPArchiveReader.extractEntryData(
                    entry,
                    from: reader,
                    maxEntryBytes: policy.maxSingleEntryBytes
                )
                guard let linkTarget = String(data: linkBytes, encoding: .utf8) else {
                    throw VelaError.archiveUnsafe(
                        summary: "Archive contains an unreadable symbolic link.",
                        code: "ZIP_SYMLINK_UNREADABLE"
                    )
                }
                try SafePath.validateArchiveSymlink(entryPath: entry.path, linkTarget: linkTarget)
            }
        }

        if let available = availableVolumeBytes {
            let scaled = Int64(Double(totalUncompressed) * policy.requiredSpaceMultiplier)
            let (needed, overflow) = scaled.addingReportingOverflow(policy.minimumHeadroomBytes)
            let totalNeeded = overflow ? Int64.max : needed
            if available < totalNeeded {
                throw VelaError.insufficientStorage(
                    stage: "archive_validation",
                    requiredBytes: totalNeeded,
                    availableBytes: available
                )
            }
        }

        let appBundleDir = try locateMainAppBundle(in: entries)
        let infoPlistPath = "\(appBundleDir)/Info.plist"
        guard let infoEntry = entries.first(where: { $0.path == infoPlistPath && !$0.isSymlink }) else {
            throw VelaError.archiveUnsafe(
                summary: "Package is missing Payload/*.app/Info.plist.",
                code: "IPA_MISSING_INFO_PLIST"
            )
        }

        let infoData = try ZIPArchiveReader.extractEntryData(
            infoEntry,
            from: reader,
            maxEntryBytes: policy.maxSingleEntryBytes
        )
        let infoPlist = try parsePropertyListDictionary(infoData, code: "IPA_INVALID_INFO_PLIST")

        guard let bundleID = infoPlist["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
              let executableName = infoPlist["CFBundleExecutable"] as? String, !executableName.isEmpty else {
            throw VelaError.archiveUnsafe(
                summary: "Info.plist is missing CFBundleIdentifier or CFBundleExecutable.",
                code: "IPA_INCOMPLETE_INFO_PLIST"
            )
        }
        _ = try SafePath.validatedRelativeComponents(from: executableName)

        let displayName = (infoPlist["CFBundleDisplayName"] as? String)
            ?? (infoPlist["CFBundleName"] as? String)
            ?? bundleID
        let marketingVersion = (infoPlist["CFBundleShortVersionString"] as? String) ?? "1.0"
        let buildNumber = infoPlist["CFBundleVersion"] as? String
        let plistMinOS = infoPlist["MinimumOSVersion"] as? String
        let platforms = (infoPlist["CFBundleSupportedPlatforms"] as? [String]) ?? []

        let executablePath = "\(appBundleDir)/\(executableName)"
        guard let execEntry = entries.first(where: { $0.path == executablePath && !$0.isSymlink }) else {
            throw VelaError.archiveUnsafe(
                summary: "Main executable '\(executableName)' is missing from the app bundle.",
                code: "IPA_MISSING_EXECUTABLE"
            )
        }
        let execData = try ZIPArchiveReader.extractEntryData(
            execEntry,
            from: reader,
            maxEntryBytes: policy.maxSingleEntryBytes
        )
        let machO = try MachOHeaderInspector.inspect(execData)

        let extensionBundleIDs = try collectNestedExtensions(
            appBundleDir: appBundleDir,
            entries: entries,
            reader: reader,
            policy: policy
        )

        return IPAPackageReport(
            sha256Digest: precomputedDigest,
            compressedFileBytes: Int64(data.count),
            totalUncompressedBytes: totalUncompressed,
            entryCount: entries.count,
            appBundleDirectory: appBundleDir,
            bundleIdentifier: bundleID,
            displayName: displayName,
            marketingVersion: marketingVersion,
            buildNumber: buildNumber,
            minimumOSVersion: plistMinOS ?? machO.minimumOSVersion,
            executableName: executableName,
            supportedPlatforms: platforms,
            embeddedExtensionBundleIDs: extensionBundleIDs,
            machOInspection: machO,
            isFairPlayEncrypted: machO.isFairPlayEncrypted
        )
    }

    private static func locateMainAppBundle(in entries: [ArchiveEntryMetadata]) throws -> String {
        var appBundles: Set<String> = []
        for entry in entries {
            let parts = entry.path.split(separator: "/")
            if parts.count >= 2, parts[0] == "Payload", parts[1].hasSuffix(".app") {
                appBundles.insert("Payload/\(parts[1])")
            }
        }
        guard let bundle = appBundles.sorted().first, appBundles.count == 1 else {
            throw VelaError.archiveUnsafe(
                summary: appBundles.isEmpty
                    ? "IPA does not contain a Payload/*.app bundle."
                    : "IPA contains multiple ambiguous Payload/*.app bundles.",
                code: appBundles.isEmpty ? "IPA_MISSING_APP_BUNDLE" : "IPA_AMBIGUOUS_APP_BUNDLE"
            )
        }
        return bundle
    }

    private static func collectNestedExtensions(
        appBundleDir: String,
        entries: [ArchiveEntryMetadata],
        reader: SafeDataReader,
        policy: ArchiveValidationPolicy
    ) throws -> [String] {
        let pluginsPrefix = "\(appBundleDir)/PlugIns/"
        var extensionIDs: [String] = []
        for entry in entries where entry.path.hasPrefix(pluginsPrefix) && entry.path.hasSuffix(".appex/Info.plist") {
            let relative = String(entry.path.dropFirst(pluginsPrefix.count))
            let parts = relative.split(separator: "/")
            guard parts.count == 2, parts[0].hasSuffix(".appex"), parts[1] == "Info.plist" else { continue }
            let plistData = try ZIPArchiveReader.extractEntryData(
                entry,
                from: reader,
                maxEntryBytes: policy.maxSingleEntryBytes
            )
            let dict = try parsePropertyListDictionary(plistData, code: "IPA_INVALID_EXTENSION_PLIST")
            if let extID = dict["CFBundleIdentifier"] as? String, !extID.isEmpty {
                extensionIDs.append(extID)
            }
        }
        return extensionIDs.sorted()
    }

    private static func parsePropertyListDictionary(_ data: Data, code: String) throws -> [String: Any] {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            throw VelaError.archiveUnsafe(summary: "Property list inside package is malformed.", code: code)
        }
        return dict
    }

    private static func queryAvailableCapacity(for fileURL: URL) -> Int64? {
        let dir = fileURL.deletingLastPathComponent()
        let values = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
