import Foundation

public struct SafePath: Sendable, Hashable {
    public static let maxPathUTF8Bytes = 1024
    public static let maxComponentUTF8Bytes = 255

    public let rootURL: URL
    public let resolvedURL: URL
    public let relativePath: String

    public init(rootURL: URL, resolvedURL: URL, relativePath: String) {
        self.rootURL = rootURL
        self.resolvedURL = resolvedURL
        self.relativePath = relativePath
    }

    /// Validates that `relativePath` is strictly contained within `rootDirectory`,
    /// rejecting NUL bytes, traversal components (`..`), absolute paths, backslashes,
    /// overly long paths, and any ancestor or leaf symlink escaping `rootDirectory`.
    public static func resolve(
        relativePath: String,
        inside rootDirectory: URL,
        allowNonexistentLeaf: Bool = true
    ) throws -> SafePath {
        let components = try validatedRelativeComponents(from: relativePath)
        let canonicalRoot = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        var walkingURL = canonicalRoot
        let fileManager = FileManager.default

        for (index, component) in components.enumerated() {
            walkingURL.appendPathComponent(component, isDirectory: false)
            let isLeaf = index == components.count - 1
            let exists = fileManager.fileExists(atPath: walkingURL.path)

            // Inspect dangling symlinks via lstat-equivalent attributesOfItem before existence checks.
            let linkAttrs = try? fileManager.attributesOfItem(atPath: walkingURL.path)
            let isSymlink = (linkAttrs?[.type] as? FileAttributeType) == .typeSymbolicLink

            if isSymlink {
                walkingURL = try resolveSymlinkChain(
                    at: walkingURL,
                    canonicalRoot: canonicalRoot,
                    rootPrefix: rootPrefix,
                    fileManager: fileManager
                )
                if !allowNonexistentLeaf && !fileManager.fileExists(atPath: walkingURL.path) {
                    throw missingPathError(isLeaf: isLeaf)
                }
            } else if exists {
                let canonicalStep = walkingURL.standardizedFileURL.resolvingSymlinksInPath()
                guard isContained(canonicalStep, within: canonicalRoot, rootPrefix: rootPrefix) else {
                    throw symlinkEscapeError()
                }
                walkingURL = canonicalStep
            } else {
                if !allowNonexistentLeaf {
                    throw missingPathError(isLeaf: isLeaf)
                }
                if !isLeaf {
                    // Non-existent intermediate directory stays strictly lexical under canonicalRoot.
                    let canonicalStep = walkingURL.standardizedFileURL
                    guard isContained(canonicalStep, within: canonicalRoot, rootPrefix: rootPrefix) else {
                        throw VelaError.archiveUnsafe(
                            stage: "path_validation",
                            summary: "Path attempted to escape the allowed directory boundary.",
                            code: "SAFE_PATH_ESCAPE"
                        )
                    }
                }
            }
        }

        let finalURL = walkingURL.standardizedFileURL
        guard isContained(finalURL, within: canonicalRoot, rootPrefix: rootPrefix) else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Resolved path escaped the root directory.",
                code: "SAFE_PATH_FINAL_ESCAPE"
            )
        }

        return SafePath(
            rootURL: canonicalRoot,
            resolvedURL: finalURL,
            relativePath: components.joined(separator: "/")
        )
    }

    private static func resolveSymlinkChain(
        at initialURL: URL,
        canonicalRoot: URL,
        rootPrefix: String,
        fileManager: FileManager
    ) throws -> URL {
        var current = initialURL
        for _ in 0..<16 {
            let attrs = try? fileManager.attributesOfItem(atPath: current.path)
            guard (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink else {
                let canonical = current.standardizedFileURL.resolvingSymlinksInPath()
                guard isContained(canonical, within: canonicalRoot, rootPrefix: rootPrefix) else {
                    throw symlinkEscapeError()
                }
                return canonical
            }
            guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: current.path),
                  !destination.isEmpty else {
                throw symlinkEscapeError()
            }
            let targetURL = destination.hasPrefix("/")
                ? URL(fileURLWithPath: destination)
                : current.deletingLastPathComponent().appendingPathComponent(destination)
            let resolvedTarget = targetURL.standardizedFileURL.resolvingSymlinksInPath()
            guard isContained(resolvedTarget, within: canonicalRoot, rootPrefix: rootPrefix) else {
                throw symlinkEscapeError()
            }
            current = resolvedTarget
        }
        throw symlinkEscapeError()
    }

    private static func isContained(_ url: URL, within canonicalRoot: URL, rootPrefix: String) -> Bool {
        url.path == canonicalRoot.path || url.path.hasPrefix(rootPrefix)
    }

    private static func symlinkEscapeError() -> VelaError {
        VelaError.archiveUnsafe(
            stage: "path_validation",
            summary: "A symbolic link attempted to escape the allowed directory boundary.",
            code: "SAFE_PATH_SYMLINK_ESCAPE"
        )
    }

    private static func missingPathError(isLeaf: Bool) -> VelaError {
        VelaError.archiveUnsafe(
            stage: "path_validation",
            summary: isLeaf ? "Required path does not exist." : "Required intermediate directory does not exist.",
            code: isLeaf ? "SAFE_PATH_MISSING_LEAF" : "SAFE_PATH_MISSING_ANCESTOR"
        )
    }

    /// Validates an archive entry path lexically (no filesystem required).
    public static func validatedRelativeComponents(from rawPath: String) throws -> [String] {
        guard !rawPath.isEmpty else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Empty path is not allowed.",
                code: "SAFE_PATH_EMPTY"
            )
        }

        guard rawPath.utf8.count <= maxPathUTF8Bytes else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Path exceeds the maximum safe length.",
                code: "SAFE_PATH_TOO_LONG"
            )
        }

        guard !rawPath.contains("\0"), !rawPath.contains("\\") else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Path contains forbidden characters.",
                code: "SAFE_PATH_FORBIDDEN_CHAR"
            )
        }

        for scalar in rawPath.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Path contains control characters.",
                code: "SAFE_PATH_CONTROL_CHAR"
            )
        }

        guard !rawPath.hasPrefix("/") else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Absolute paths are not permitted inside packages.",
                code: "SAFE_PATH_ABSOLUTE"
            )
        }

        let rawComponents = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var cleaned: [String] = []
        cleaned.reserveCapacity(rawComponents.count)

        for (index, segment) in rawComponents.enumerated() {
            if segment.isEmpty {
                // Allow a single trailing slash for directory entries, reject empty interior segments.
                if index == rawComponents.count - 1 {
                    continue
                }
                throw VelaError.archiveUnsafe(
                    stage: "path_validation",
                    summary: "Path contains empty segments.",
                    code: "SAFE_PATH_EMPTY_SEGMENT"
                )
            }
            if segment == "." || segment == ".." {
                throw VelaError.archiveUnsafe(
                    stage: "path_validation",
                    summary: "Path traversal segments ('.' or '..') are rejected.",
                    code: "SAFE_PATH_TRAVERSAL"
                )
            }
            guard segment.utf8.count <= maxComponentUTF8Bytes else {
                throw VelaError.archiveUnsafe(
                    stage: "path_validation",
                    summary: "Path component exceeds maximum length.",
                    code: "SAFE_PATH_COMPONENT_TOO_LONG"
                )
            }
            cleaned.append(segment)
        }

        guard !cleaned.isEmpty else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Path resolved to no valid components.",
                code: "SAFE_PATH_NO_COMPONENTS"
            )
        }

        return cleaned
    }

    /// Validates whether a symlink inside an archive at `entryPath` pointing to `linkTarget`
    /// remains strictly inside the archive root.
    public static func validateArchiveSymlink(entryPath: String, linkTarget: String) throws {
        guard !linkTarget.isEmpty, !linkTarget.hasPrefix("/"), !linkTarget.contains("\0"), !linkTarget.contains("\\") else {
            throw VelaError.archiveUnsafe(
                stage: "path_validation",
                summary: "Archive symlink points outside the package root.",
                code: "SAFE_PATH_SYMLINK_ABSOLUTE"
            )
        }
        let entryComponents = try validatedRelativeComponents(from: entryPath)
        var stack = Array(entryComponents.dropLast())

        for part in linkTarget.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                guard !stack.isEmpty else {
                    throw VelaError.archiveUnsafe(
                        stage: "path_validation",
                        summary: "Archive symlink escapes the package root via '..'.",
                        code: "SAFE_PATH_SYMLINK_ESCAPE"
                    )
                }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
    }

    /// Produces a safe display-only filename suggestion (never used as a storage key).
    public static func sanitizeDisplayFilename(_ rawName: String, fallback: String = "Package.ipa") -> String {
        let stripped = rawName
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .last
            .map(String.init) ?? ""

        let safeScalars = stripped.unicodeScalars.filter { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && scalar != "\0"
        }
        let cleaned = String(String.UnicodeScalarView(safeScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." || cleaned.hasPrefix(".") {
            return fallback
        }
        if cleaned.utf8.count > 120 {
            return String(cleaned.prefix(120))
        }
        return cleaned
    }
}
