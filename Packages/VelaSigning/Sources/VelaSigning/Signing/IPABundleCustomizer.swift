import Foundation
import VelaCore

public enum SignableTargetKind: Int, Sendable, Equatable, Comparable {
    case dylib = 0
    case framework = 1
    case appExtension = 2
    case mainApp = 3

    public static func < (lhs: SignableTargetKind, rhs: SignableTargetKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct DiscoveredSignableTarget: Sendable, Equatable {
    public let kind: SignableTargetKind
    public let bundleURL: URL
    public let executableURL: URL
    public let relativePathInApp: String
    public let originalBundleID: String
    public let mappedBundleID: String
    public let depth: Int

    public init(
        kind: SignableTargetKind, bundleURL: URL, executableURL: URL,
        relativePathInApp: String, originalBundleID: String, mappedBundleID: String, depth: Int
    ) {
        self.kind = kind
        self.bundleURL = bundleURL
        self.executableURL = executableURL
        self.relativePathInApp = relativePathInApp
        self.originalBundleID = originalBundleID
        self.mappedBundleID = mappedBundleID
        self.depth = depth
    }
}

public struct CustomizedIPABundle: Sendable, Equatable {
    public let mainAppURL: URL
    public let originalMainBundleID: String
    public let mappedMainBundleID: String
    public let resolvedBundleMappings: [String: String]
    public let signableTargetsInsideOut: [DiscoveredSignableTarget]

    public init(
        mainAppURL: URL, originalMainBundleID: String, mappedMainBundleID: String,
        resolvedBundleMappings: [String: String], signableTargetsInsideOut: [DiscoveredSignableTarget]
    ) {
        self.mainAppURL = mainAppURL
        self.originalMainBundleID = originalMainBundleID
        self.mappedMainBundleID = mappedMainBundleID
        self.resolvedBundleMappings = resolvedBundleMappings
        self.signableTargetsInsideOut = signableTargetsInsideOut
    }
}

/// Customizes an unpacked IPA staging directory (never mutating the source IPA), embeds raw
/// `.mobileprovision` files strictly in `.app`/`.appex` bundles, and discovers all signable
/// Mach-O targets inside-out (`.dylib` -> `.framework` -> `.appex` -> main `.app`).
public enum IPABundleCustomizer: Sendable {
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public static func prepare(
        unpackedDirectory: URL,
        customizationOptions: IPACustomizationOptions = IPACustomizationOptions(),
        customIconPNGData: Data? = nil,
        rawProfilesByBundleID: [String: Data] = [:],
        preservedMappings: [String: String] = [:]
    ) throws -> CustomizedIPABundle {
        let fm = FileManager.default
        let appURL = try locateMainAppBundle(in: unpackedDirectory, fileManager: fm)
        let infoURL = appURL.appendingPathComponent("Info.plist", isDirectory: false)
        var mainInfo = try readPlistDictionary(at: infoURL)

        guard let originalMainID = mainInfo["CFBundleIdentifier"] as? String, !originalMainID.isEmpty,
              let mainExecName = mainInfo["CFBundleExecutable"] as? String, !mainExecName.isEmpty else {
            throw fail("Main Info.plist is missing CFBundleIdentifier or CFBundleExecutable.", "CUSTOMIZE_INVALID_INFO_PLIST")
        }
        _ = try SafePath.validatedRelativeComponents(from: mainExecName)

        let mappedMainID = nonEmpty(customizationOptions.customBundleIdentifier)
            ?? nonEmpty(preservedMappings[originalMainID])
            ?? originalMainID

        try removeSelectedExtensions(in: appURL, removedBundleIDs: customizationOptions.removedExtensionBundleIDs, fileManager: fm)

        if let displayName = nonEmpty(customizationOptions.customDisplayName) {
            mainInfo["CFBundleDisplayName"] = displayName
            mainInfo["CFBundleName"] = displayName
        }
        mainInfo["CFBundleIdentifier"] = mappedMainID

        if let iconData = customIconPNGData, !iconData.isEmpty {
            try applyCustomIcon(pngData: iconData, to: appURL, infoPlist: &mainInfo)
        }
        try writePlistDictionary(mainInfo, to: infoURL)

        var resolvedMappings: [String: String] = [originalMainID: mappedMainID]
        try rebaseExtensions(
            in: appURL, originalMainID: originalMainID, mappedMainID: mappedMainID,
            preservedMappings: preservedMappings, resolvedMappings: &resolvedMappings, fileManager: fm
        )

        var targets: [DiscoveredSignableTarget] = []
        try discoverNestedTargets(
            in: appURL, relativePrefix: "", depth: 1,
            resolvedMappings: resolvedMappings, fileManager: fm, into: &targets
        )

        let mainExecURL = appURL.appendingPathComponent(mainExecName, isDirectory: false)
        guard fm.fileExists(atPath: mainExecURL.path) else {
            throw fail("Main executable '\(mainExecName)' was not found in app bundle.", "CUSTOMIZE_MISSING_EXECUTABLE")
        }
        targets.append(DiscoveredSignableTarget(
            kind: .mainApp, bundleURL: appURL, executableURL: mainExecURL,
            relativePathInApp: "", originalBundleID: originalMainID, mappedBundleID: mappedMainID, depth: 0
        ))

        let ordered = sortInsideOut(targets)

        // Write raw `.mobileprovision` verbatim strictly into `.app` and `.appex` bundles (NEVER `.framework`/`.dylib`).
        for target in ordered where target.kind == .appExtension || target.kind == .mainApp {
            if let rawProfile = resolveProfileData(
                mappedBundleID: target.mappedBundleID,
                originalBundleID: target.originalBundleID,
                rawProfilesByBundleID: rawProfilesByBundleID
            ) {
                let destURL = target.bundleURL.appendingPathComponent("embedded.mobileprovision", isDirectory: false)
                try rawProfile.write(to: destURL, options: [.atomic])
            }
        }

        return CustomizedIPABundle(
            mainAppURL: appURL, originalMainBundleID: originalMainID, mappedMainBundleID: mappedMainID,
            resolvedBundleMappings: resolvedMappings, signableTargetsInsideOut: ordered
        )
    }

    public static func resolveProfileData(
        mappedBundleID: String,
        originalBundleID: String,
        rawProfilesByBundleID: [String: Data]
    ) -> Data? {
        if let exact = rawProfilesByBundleID[mappedBundleID] { return exact }
        if let orig = rawProfilesByBundleID[originalBundleID] { return orig }
        let wildcardMatches = rawProfilesByBundleID
            .filter { EntitlementSemantics.matchesWildcardPattern(pattern: $0.key, candidate: mappedBundleID) }
            .sorted { $0.key.count > $1.key.count }
        return wildcardMatches.first?.value ?? rawProfilesByBundleID["*"]
    }

    private static func locateMainAppBundle(in unpackedDirectory: URL, fileManager: FileManager) throws -> URL {
        let payloadSafe = try SafePath.resolve(relativePath: "Payload", inside: unpackedDirectory, allowNonexistentLeaf: false)
        let apps = try fileManager.contentsOfDirectory(atPath: payloadSafe.resolvedURL.path).sorted().filter { $0.hasSuffix(".app") }
        guard apps.count == 1, let appName = apps.first else {
            throw fail(
                apps.isEmpty ? "Unpacked IPA is missing Payload/*.app." : "Unpacked IPA contains ambiguous Payload/*.app bundles.",
                apps.isEmpty ? "CUSTOMIZE_MISSING_APP" : "CUSTOMIZE_AMBIGUOUS_APP"
            )
        }
        return try SafePath.resolve(relativePath: "Payload/\(appName)", inside: unpackedDirectory, allowNonexistentLeaf: false).resolvedURL
    }

    private static func removeSelectedExtensions(
        in appURL: URL,
        removedBundleIDs: Set<String>,
        fileManager: FileManager
    ) throws {
        guard !removedBundleIDs.isEmpty else { return }
        for folder in ["PlugIns", "Extensions"] {
            guard let dirSafe = try? SafePath.resolve(relativePath: folder, inside: appURL, allowNonexistentLeaf: false),
                  let names = try? fileManager.contentsOfDirectory(atPath: dirSafe.resolvedURL.path) else { continue }
            for name in names where name.hasSuffix(".appex") {
                let extSafe = try SafePath.resolve(relativePath: "\(folder)/\(name)", inside: appURL, allowNonexistentLeaf: false)
                let infoURL = extSafe.resolvedURL.appendingPathComponent("Info.plist", isDirectory: false)
                if let dict = try? readPlistDictionary(at: infoURL),
                   let extID = dict["CFBundleIdentifier"] as? String,
                   removedBundleIDs.contains(extID) {
                    try fileManager.removeItem(at: extSafe.resolvedURL)
                }
            }
        }
    }

    private static func rebaseExtensions(
        in appURL: URL,
        originalMainID: String,
        mappedMainID: String,
        preservedMappings: [String: String],
        resolvedMappings: inout [String: String],
        fileManager: FileManager
    ) throws {
        for folder in ["PlugIns", "Extensions"] {
            guard let dirSafe = try? SafePath.resolve(relativePath: folder, inside: appURL, allowNonexistentLeaf: false),
                  let names = try? fileManager.contentsOfDirectory(atPath: dirSafe.resolvedURL.path).sorted() else { continue }
            for name in names where name.hasSuffix(".appex") {
                let extSafe = try SafePath.resolve(relativePath: "\(folder)/\(name)", inside: appURL, allowNonexistentLeaf: false)
                let infoURL = extSafe.resolvedURL.appendingPathComponent("Info.plist", isDirectory: false)
                guard var extInfo = try? readPlistDictionary(at: infoURL),
                      let origExtID = extInfo["CFBundleIdentifier"] as? String, !origExtID.isEmpty else { continue }
                let mappedExtID = nonEmpty(preservedMappings[origExtID])
                    ?? ((mappedMainID != originalMainID && origExtID.hasPrefix(originalMainID + "."))
                        ? "\(mappedMainID)\(origExtID.dropFirst(originalMainID.count))"
                        : origExtID)
                resolvedMappings[origExtID] = mappedExtID
                extInfo["CFBundleIdentifier"] = mappedExtID

                if let companion = extInfo["WKCompanionAppBundleIdentifier"] as? String {
                    if companion == originalMainID {
                        extInfo["WKCompanionAppBundleIdentifier"] = mappedMainID
                    } else if companion.hasPrefix(originalMainID + ".") {
                        extInfo["WKCompanionAppBundleIdentifier"] = "\(mappedMainID)\(companion.dropFirst(originalMainID.count))"
                    }
                }
                if var nsExt = extInfo["NSExtension"] as? [String: Any],
                   var nsAttrs = nsExt["NSExtensionAttributes"] as? [String: Any],
                   let wkAppID = nsAttrs["WKAppBundleIdentifier"] as? String,
                   wkAppID.hasPrefix(originalMainID + ".") {
                    nsAttrs["WKAppBundleIdentifier"] = "\(mappedMainID)\(wkAppID.dropFirst(originalMainID.count))"
                    nsExt["NSExtensionAttributes"] = nsAttrs
                    extInfo["NSExtension"] = nsExt
                }
                try writePlistDictionary(extInfo, to: infoURL)
            }
        }
    }

    private static func applyCustomIcon(pngData: Data, to appURL: URL, infoPlist: inout [String: Any]) throws {
        guard pngData.starts(with: pngSignature) else {
            throw fail("Custom icon payload is not a valid PNG image.", "CUSTOMIZE_INVALID_ICON_PNG")
        }
        for file in ["VelaCustomIcon60x60@2x.png", "VelaCustomIcon60x60@3x.png", "VelaCustomIcon76x76@2x~ipad.png"] {
            try pngData.write(to: appURL.appendingPathComponent(file, isDirectory: false), options: [.atomic])
        }
        infoPlist["CFBundleIcons"] = [
            "CFBundlePrimaryIcon": ["CFBundleIconFiles": ["VelaCustomIcon60x60"], "CFBundleIconName": "VelaCustomIcon"],
        ]
        infoPlist["CFBundleIcons~ipad"] = [
            "CFBundlePrimaryIcon": ["CFBundleIconFiles": ["VelaCustomIcon60x60", "VelaCustomIcon76x76"], "CFBundleIconName": "VelaCustomIcon"],
        ]
    }

    private static func discoverNestedTargets(
        in directoryURL: URL,
        relativePrefix: String,
        depth: Int,
        resolvedMappings: [String: String],
        fileManager: FileManager,
        into targets: inout [DiscoveredSignableTarget]
    ) throws {
        let names = try fileManager.contentsOfDirectory(atPath: directoryURL.path).sorted()
        for name in names where name != "_CodeSignature" && name != ".DS_Store" {
            let childURL = directoryURL.appendingPathComponent(name, isDirectory: false)
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let fileType = (try fileManager.attributesOfItem(atPath: childURL.path))[.type] as? FileAttributeType
            if fileType == .typeSymbolicLink { continue }

            let ext = (name as NSString).pathExtension.lowercased()
            if fileType == .typeRegular && ext == "dylib" {
                targets.append(DiscoveredSignableTarget(
                    kind: .dylib, bundleURL: childURL, executableURL: childURL,
                    relativePathInApp: relPath, originalBundleID: name, mappedBundleID: name, depth: depth
                ))
            } else if fileType == .typeDirectory {
                try discoverNestedTargets(
                    in: childURL, relativePrefix: relPath, depth: depth + 1,
                    resolvedMappings: resolvedMappings, fileManager: fileManager, into: &targets
                )
                if ext == "framework" || ext == "appex" {
                    let info = (try? readPlistDictionary(at: childURL.appendingPathComponent("Info.plist", isDirectory: false))) ?? [:]
                    let stem = (name as NSString).deletingPathExtension
                    let execURL = childURL.appendingPathComponent((info["CFBundleExecutable"] as? String) ?? stem, isDirectory: false)
                    guard fileManager.fileExists(atPath: execURL.path) else { continue }
                    let bundleID = (info["CFBundleIdentifier"] as? String) ?? stem
                    let origID = resolvedMappings.first(where: { $0.value == bundleID })?.key ?? bundleID
                    targets.append(DiscoveredSignableTarget(
                        kind: ext == "appex" ? .appExtension : .framework,
                        bundleURL: childURL, executableURL: execURL, relativePathInApp: relPath,
                        originalBundleID: origID, mappedBundleID: bundleID, depth: depth
                    ))
                }
            }
        }
    }

    private static func sortInsideOut(_ targets: [DiscoveredSignableTarget]) -> [DiscoveredSignableTarget] {
        targets.sorted { lhs, rhs in
            if lhs.kind != rhs.kind && (lhs.kind == .mainApp || rhs.kind == .mainApp) {
                return lhs.kind != .mainApp
            }
            if lhs.depth != rhs.depth { return lhs.depth > rhs.depth }
            if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
            return lhs.relativePathInApp < rhs.relativePathInApp
        }
    }

    private static func readPlistDictionary(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            throw fail("Property list '\(url.lastPathComponent)' is malformed.", "CUSTOMIZE_INVALID_PLIST")
        }
        return dict
    }

    private static func writePlistDictionary(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: [.atomic])
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func fail(_ summary: String, _ code: String) -> VelaError {
        VelaError.archiveUnsafe(stage: "ipa_customization", summary: summary, code: code)
    }
}
