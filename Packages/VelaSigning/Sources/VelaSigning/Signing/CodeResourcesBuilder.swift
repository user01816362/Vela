import CryptoKit
import Foundation
import VelaCore

public struct CodeResourcesResult: Sendable, Equatable {
    public let plistData: Data
    public let sha256Digest: Data
    public let fileCount: Int
    public let fileURL: URL

    public init(plistData: Data, sha256Digest: Data, fileCount: Int, fileURL: URL) {
        self.plistData = plistData
        self.sha256Digest = sha256Digest
        self.fileCount = fileCount
        self.fileURL = fileURL
    }
}

/// Builds Apple v2 `_CodeSignature/CodeResources` XML property lists by streaming bundle files
/// in 1 MB chunks for SHA-1 and SHA-256 digests while preserving symlinks, optional `*.lproj/`
/// localizations, and nested code seals.
public enum CodeResourcesBuilder: Sendable {
    private static let streamChunkSize = 1_048_576
    private static let rootExcludedNames: Set<String> = [
        "_CodeSignature",
        "Info.plist",
        "PkgInfo",
        "CodeResources",
    ]
    private static let nestedBundleExtensions: Set<String> = [
        "appex",
        "framework",
        "app",
        "xpc",
    ]

    public static func build(
        bundleURL: URL,
        mainExecutableName: String? = nil,
        nestedCodeSeals: [String: Data] = [:]
    ) throws -> CodeResourcesResult {
        let fm = FileManager.default
        let resolvedBundleURL = bundleURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedBundleURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw VelaError.archiveUnsafe(
                stage: "code_resources",
                summary: "Bundle directory does not exist for CodeResources generation.",
                code: "CODERESOURCES_MISSING_BUNDLE"
            )
        }

        let executableName = mainExecutableName ?? resolveMainExecutableName(in: resolvedBundleURL)
        var filesV1: [String: Any] = [:]
        var filesV2: [String: Any] = [:]
        var sealedNestedPaths: [String] = []
        var omittedNestedPaths: [String] = []
        var sealedFileCount = 0

        try walkDirectory(
            currentURL: resolvedBundleURL,
            relativePrefix: "",
            mainExecutableName: executableName,
            nestedCodeSeals: nestedCodeSeals,
            fileManager: fm,
            filesV1: &filesV1,
            filesV2: &filesV2,
            sealedNestedPaths: &sealedNestedPaths,
            omittedNestedPaths: &omittedNestedPaths,
            sealedFileCount: &sealedFileCount
        )

        let rules = defaultV1Rules()
        var rules2 = defaultV2Rules()
        applyNestedRules(
            sealedNestedPaths: sealedNestedPaths,
            omittedNestedPaths: omittedNestedPaths,
            into: &rules2
        )

        let rootPlist: [String: Any] = [
            "files": filesV1,
            "files2": filesV2,
            "rules": rules,
            "rules2": rules2,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: rootPlist, format: .xml, options: 0)

        let codeSigDir = resolvedBundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try fm.createDirectory(at: codeSigDir, withIntermediateDirectories: true)
        let codeResourcesURL = codeSigDir.appendingPathComponent("CodeResources", isDirectory: false)
        try plistData.write(to: codeResourcesURL, options: [.atomic])

        let digest = Data(SHA256.hash(data: plistData))
        return CodeResourcesResult(
            plistData: plistData,
            sha256Digest: digest,
            fileCount: sealedFileCount,
            fileURL: codeResourcesURL
        )
    }

    private static func walkDirectory(
        currentURL: URL,
        relativePrefix: String,
        mainExecutableName: String?,
        nestedCodeSeals: [String: Data],
        fileManager: FileManager,
        filesV1: inout [String: Any],
        filesV2: inout [String: Any],
        sealedNestedPaths: inout [String],
        omittedNestedPaths: inout [String],
        sealedFileCount: inout Int
    ) throws {
        let names = try fileManager.contentsOfDirectory(atPath: currentURL.path).sorted()
        let isRoot = relativePrefix.isEmpty

        for name in names {
            if name == ".DS_Store" { continue }
            if isRoot && (rootExcludedNames.contains(name) || name == mainExecutableName) {
                continue
            }

            let relPath = isRoot ? name : "\(relativePrefix)/\(name)"
            if isLocVersionPlist(relPath) { continue }

            let childURL = currentURL.appendingPathComponent(name, isDirectory: false)
            let attrs = try fileManager.attributesOfItem(atPath: childURL.path)
            let fileType = attrs[.type] as? FileAttributeType
            let ext = (name as NSString).pathExtension.lowercased()
            let optional = isOptionalLocalizationPath(relPath)

            if fileType == .typeSymbolicLink {
                let target = try fileManager.destinationOfSymbolicLink(atPath: childURL.path)
                try SafePath.validateArchiveSymlink(entryPath: relPath, linkTarget: target)
                var entry: [String: Any] = ["symlink": target]
                if optional { entry["optional"] = true }
                filesV1[relPath] = entry
                filesV2[relPath] = entry
                sealedFileCount += 1
                continue
            }

            if fileType == .typeDirectory {
                if nestedBundleExtensions.contains(ext) {
                    recordNestedCodeItem(
                        relPath: relPath,
                        nestedCodeSeals: nestedCodeSeals,
                        filesV2: &filesV2,
                        sealedNestedPaths: &sealedNestedPaths,
                        omittedNestedPaths: &omittedNestedPaths
                    )
                    continue
                }
                try walkDirectory(
                    currentURL: childURL,
                    relativePrefix: relPath,
                    mainExecutableName: mainExecutableName,
                    nestedCodeSeals: nestedCodeSeals,
                    fileManager: fileManager,
                    filesV1: &filesV1,
                    filesV2: &filesV2,
                    sealedNestedPaths: &sealedNestedPaths,
                    omittedNestedPaths: &omittedNestedPaths,
                    sealedFileCount: &sealedFileCount
                )
                continue
            }

            if fileType == .typeRegular {
                if ext == "dylib" {
                    recordNestedCodeItem(
                        relPath: relPath,
                        nestedCodeSeals: nestedCodeSeals,
                        filesV2: &filesV2,
                        sealedNestedPaths: &sealedNestedPaths,
                        omittedNestedPaths: &omittedNestedPaths
                    )
                    continue
                }
                let digests = try streamFileDigests(at: childURL)
                if optional {
                    filesV1[relPath] = ["hash": digests.sha1, "optional": true]
                    filesV2[relPath] = ["hash": digests.sha1, "hash2": digests.sha256, "optional": true]
                } else {
                    filesV1[relPath] = digests.sha1
                    filesV2[relPath] = ["hash": digests.sha1, "hash2": digests.sha256]
                }
                sealedFileCount += 1
            }
        }
    }

    private static func recordNestedCodeItem(
        relPath: String,
        nestedCodeSeals: [String: Data],
        filesV2: inout [String: Any],
        sealedNestedPaths: inout [String],
        omittedNestedPaths: inout [String]
    ) {
        if let cdHash = nestedCodeSeals[relPath], cdHash.count >= 20 {
            let cdHash20 = Data(cdHash.prefix(20))
            let hex40 = cdHash20.map { String(format: "%02x", $0) }.joined()
            filesV2[relPath] = [
                "cdhash": cdHash20,
                "requirement": "cdhash H\"\(hex40)\"",
            ]
            sealedNestedPaths.append(relPath)
        } else {
            omittedNestedPaths.append(relPath)
        }
    }

    private static func streamFileDigests(at fileURL: URL) throws -> (sha1: Data, sha256: Data) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var sha1 = Insecure.SHA1()
        var sha256 = SHA256()
        while let chunk = try handle.read(upToCount: streamChunkSize), !chunk.isEmpty {
            sha1.update(data: chunk)
            sha256.update(data: chunk)
        }
        return (Data(sha1.finalize()), Data(sha256.finalize()))
    }

    private static func resolveMainExecutableName(in bundleURL: URL) -> String? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: infoURL),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return nil
        }
        return dict["CFBundleExecutable"] as? String
    }

    private static func isOptionalLocalizationPath(_ relPath: String) -> Bool {
        if relPath.hasPrefix("Base.lproj/") { return false }
        return relPath.contains(".lproj/")
    }

    private static func isLocVersionPlist(_ relPath: String) -> Bool {
        relPath.contains(".lproj/") && relPath.hasSuffix("/locversion.plist")
    }

    private static func defaultV1Rules() -> [String: Any] {
        [
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
            "^Base\\.lproj/": ["weight": 1010.0],
            "^version.plist$": true,
        ]
    }

    private static func defaultV2Rules() -> [String: Any] {
        [
            ".*\\.dSYM($|/)": ["weight": 11.0],
            "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2000.0],
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
            "^Base\\.lproj/": ["weight": 1010.0],
            "^Info\\.plist$": ["omit": true, "weight": 20.0],
            "^PkgInfo$": ["omit": true, "weight": 20.0],
            "^embedded\\.provisionprofile$": ["weight": 20.0],
            "^version\\.plist$": ["weight": 20.0],
        ]
    }

    private static func applyNestedRules(
        sealedNestedPaths: [String],
        omittedNestedPaths: [String],
        into rules2: inout [String: Any]
    ) {
        for path in sealedNestedPaths {
            let escaped = escapePOSIXRegex(path)
            rules2["^\(escaped)($|/)"] = ["nested": true, "weight": 10.0]
        }
        for path in omittedNestedPaths {
            let escaped = escapePOSIXRegex(path)
            rules2["^\(escaped)($|/)"] = ["omit": true, "weight": 20.0]
        }
    }

    private static func escapePOSIXRegex(_ input: String) -> String {
        let meta: Set<Character> = [".", "+", "*", "?", "^", "$", "(", ")", "[", "]", "{", "}", "|", "\\"]
        var out = ""
        out.reserveCapacity(input.count + 8)
        for ch in input {
            if meta.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
