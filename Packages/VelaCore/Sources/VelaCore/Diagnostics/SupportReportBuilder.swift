import Foundation
import OSLog

/// Three-state Developer Mode representation (P7).
/// Guidance is NEVER emitted when the state is `.unknown`.
public enum DeveloperModeStatus: String, Sendable, Codable, Hashable, CaseIterable {
    case enabled
    case disabled
    case unknown

    public var guidanceMessage: String? {
        switch self {
        case .disabled:
            return "Turn on Developer Mode in Settings > Privacy & Security, then restart if prompted."
        case .enabled, .unknown:
            return nil
        }
    }
}

public enum ReportDestination: String, Sendable, Codable, Hashable, CaseIterable {
    case supportExport
    case clipboard
    case assistantContext
    case osLog
}

public struct SupportReportInput: Sendable, Codable, Hashable {
    public let stage: String
    public let route: String
    public let osBuild: String
    public let appVersion: String
    public let eventDate: Date
    public let referenceDate: Date
    public let errorCategory: VelaErrorCategory
    public let developerMode: DeveloperModeStatus
    public let technicalCode: String
    public let rawDiagnosticNotes: String?
    public let nestedErrorDescriptions: [String]

    public init(
        stage: String,
        route: String,
        osBuild: String,
        appVersion: String,
        eventDate: Date,
        referenceDate: Date = Date(),
        errorCategory: VelaErrorCategory,
        developerMode: DeveloperModeStatus = .unknown,
        technicalCode: String,
        rawDiagnosticNotes: String? = nil,
        nestedErrorDescriptions: [String] = []
    ) {
        self.stage = stage
        self.route = route
        self.osBuild = osBuild
        self.appVersion = appVersion
        self.eventDate = eventDate
        self.referenceDate = referenceDate
        self.errorCategory = errorCategory
        self.developerMode = developerMode
        self.technicalCode = technicalCode
        self.rawDiagnosticNotes = rawDiagnosticNotes
        self.nestedErrorDescriptions = nestedErrorDescriptions
    }
}

/// Allowlist-only redacted troubleshooting report suitable for preview before copying,
/// sharing, passing to contextual help, or emitting to OSLog (P7).
public struct RedactedSupportReport: Sendable, Codable, Hashable {
    public let destination: ReportDestination
    public let stage: String
    public let route: String
    public let osBuild: String
    public let appVersion: String
    public let relativeTimestampSeconds: Int
    public let errorCategory: VelaErrorCategory
    public let developerMode: DeveloperModeStatus
    public let developerModeGuidance: String?
    public let technicalCode: String
    public let sanitizedNotes: String
    public let sanitizedNestedErrors: [String]

    public init(
        destination: ReportDestination,
        stage: String,
        route: String,
        osBuild: String,
        appVersion: String,
        relativeTimestampSeconds: Int,
        errorCategory: VelaErrorCategory,
        developerMode: DeveloperModeStatus,
        developerModeGuidance: String?,
        technicalCode: String,
        sanitizedNotes: String,
        sanitizedNestedErrors: [String]
    ) {
        self.destination = destination
        self.stage = stage
        self.route = route
        self.osBuild = osBuild
        self.appVersion = appVersion
        self.relativeTimestampSeconds = relativeTimestampSeconds
        self.errorCategory = errorCategory
        self.developerMode = developerMode
        self.developerModeGuidance = developerModeGuidance
        self.technicalCode = technicalCode
        self.sanitizedNotes = sanitizedNotes
        self.sanitizedNestedErrors = sanitizedNestedErrors
    }

    public func formattedPreviewText() -> String {
        var lines: [String] = [
            "Vela Support Report (\(destination.rawValue))",
            "Stage: \(stage)",
            "Route: \(route)",
            "OS Build: \(osBuild)",
            "App Version: \(appVersion)",
            "Relative Time: \(relativeTimestampSeconds)s",
            "Error Category: \(errorCategory.rawValue)",
            "Technical Code: \(technicalCode)",
            "Developer Mode: \(developerMode.rawValue)",
        ]
        if let guidance = developerModeGuidance {
            lines.append("Developer Mode Action: \(guidance)")
        }
        if !sanitizedNotes.isEmpty {
            lines.append("Notes: \(sanitizedNotes)")
        }
        if !sanitizedNestedErrors.isEmpty {
            lines.append("Nested Details:")
            for item in sanitizedNestedErrors {
                lines.append("  - \(item)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

public enum SupportReportBuilder: Sendable {
    public static let diagnosticLogger = Logger(subsystem: "app.vela.core", category: "diagnostics")

    private struct RedactionRule: Sendable {
        let pattern: String
        let replacement: String
        let caseInsensitive: Bool

        init(pattern: String, replacement: String, caseInsensitive: Bool = false) {
            self.pattern = pattern
            self.replacement = replacement
            self.caseInsensitive = caseInsensitive
        }
    }

    private static let rules: [RedactionRule] = [
        // PEM private keys / certificates / pairing blocks
        RedactionRule(
            pattern: #"-----BEGIN [A-Z0-9 ]+-----[\s\S]*?-----END [A-Z0-9 ]+-----"#,
            replacement: "[REDACTED_CREDENTIAL]"
        ),
        // Sensitive key-value secrets, pairing record keys, passwords, tokens
        RedactionRule(
            pattern: #"(?i)\b(password|passphrase|token|secret|api[_-]?key|authorization|pairrecord|hostprivatekey|escrowbag|wifimacaddress|clientsecret|sessionid)\s*[:=]\s*("[^"]*"|'[^']*'|[^\s,;&}]+)"#,
            replacement: "$1=[REDACTED_SECRET]"
        ),
        // Bearer tokens & JWTs & API key prefixes
        RedactionRule(
            pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+"#,
            replacement: "Bearer [REDACTED_SECRET]"
        ),
        RedactionRule(
            pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            replacement: "[REDACTED_TOKEN]"
        ),
        RedactionRule(
            pattern: #"\b(sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{16,}|gho_[A-Za-z0-9]{16,})\b"#,
            replacement: "[REDACTED_TOKEN]"
        ),
        // URL query strings & fragments
        RedactionRule(
            pattern: #"(https?://[^\s?"'#]+)\?[^\s"'#]+"#,
            replacement: "$1?[REDACTED_QUERY]",
            caseInsensitive: true
        ),
        RedactionRule(
            pattern: #"(vela://[^\s?"'#]+)\?[^\s"'#]+"#,
            replacement: "$1?[REDACTED_QUERY]",
            caseInsensitive: true
        ),
        // Emails
        RedactionRule(
            pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#,
            replacement: "[REDACTED_EMAIL]"
        ),
        // Apple Device UDIDs (24-char modern hyphenated & 40-char legacy hex)
        RedactionRule(
            pattern: #"\b00008\d{3}-[0-9A-Fa-f]{16}\b"#,
            replacement: "[REDACTED_DEVICE_ID]"
        ),
        RedactionRule(
            pattern: #"\b[0-9a-fA-F]{40}\b"#,
            replacement: "[REDACTED_DEVICE_ID]"
        ),
        // Apple Team IDs in labeled contexts (TeamID=..., OU=..., prefix)
        RedactionRule(
            pattern: #"(?i)\b(team[_ -]?id|ou)\s*[:=]\s*[A-Z0-9]{10}\b"#,
            replacement: "$1=[REDACTED_TEAM_ID]"
        ),
        // Filesystem paths
        RedactionRule(
            pattern: #"(/(?:Users|var|private/var|Volumes|Library|Applications)/[^\s,;:"'()\[\]{}]+)"#,
            replacement: "[REDACTED_PATH]"
        ),
    ]

    public static func build(
        from input: SupportReportInput,
        for destination: ReportDestination
    ) -> RedactedSupportReport {
        let safeStage = sanitizeToken(input.stage, fallback: "unknown_stage")
        let safeRoute = sanitizeToken(input.route, fallback: "unknown_route")
        let safeOSBuild = sanitizeToken(input.osBuild, fallback: "unknown_os")
        let safeAppVersion = sanitizeToken(input.appVersion, fallback: "unknown_version")
        let safeCode = sanitizeToken(input.technicalCode, fallback: "UNKNOWN_CODE")
        let relativeSeconds = Int(input.eventDate.timeIntervalSince(input.referenceDate).rounded())

        let sanitizedNotes = input.rawDiagnosticNotes.map(redact) ?? ""
        let sanitizedNested = input.nestedErrorDescriptions.map(redact)

        return RedactedSupportReport(
            destination: destination,
            stage: safeStage,
            route: safeRoute,
            osBuild: safeOSBuild,
            appVersion: safeAppVersion,
            relativeTimestampSeconds: relativeSeconds,
            errorCategory: input.errorCategory,
            developerMode: input.developerMode,
            developerModeGuidance: input.developerMode.guidanceMessage,
            technicalCode: safeCode,
            sanitizedNotes: sanitizedNotes,
            sanitizedNestedErrors: sanitizedNested
        )
    }

    public static func redact(_ text: String) -> String {
        var current = text
        for rule in rules {
            let regexOptions: NSRegularExpression.Options = rule.caseInsensitive ? [.caseInsensitive] : []
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: regexOptions) else {
                continue
            }
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            current = regex.stringByReplacingMatches(
                in: current,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return current
    }

    public static func logStructuredFailure(_ report: RedactedSupportReport) {
        diagnosticLogger.error(
            "Vela failure stage=\(report.stage, privacy: .public) category=\(report.errorCategory.rawValue, privacy: .public) code=\(report.technicalCode, privacy: .public) devMode=\(report.developerMode.rawValue, privacy: .public)"
        )
    }

    private static func sanitizeToken(_ raw: String, fallback: String) -> String {
        let scrubbed = redact(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scrubbed.isEmpty else { return fallback }
        return String(scrubbed.prefix(128))
    }
}
