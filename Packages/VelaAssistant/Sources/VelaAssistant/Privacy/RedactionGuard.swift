import Foundation

/// Redacts sensitive credentials, keys, pairing material, paths, device identifiers,
/// query secrets, and hidden app metadata before model payloads, clipboard exports,
/// or transcript exports. Also isolates untrusted app/source metadata against prompt injection.
public enum RedactionGuard: Sendable {
    public static func redact(
        _ text: String,
        policy: RedactionPolicy = RedactionPolicy()
    ) -> RedactionOutcome {
        guard !text.isEmpty else {
            return RedactionOutcome(redactedText: "", appliedCategories: [], replacementCount: 0)
        }

        var current = text
        var categories: [RedactionCategory] = []
        var totalReplacements = 0

        for rule in RedactionRuleCatalog.secretRules {
            let count = applyRegex(
                pattern: rule.pattern,
                replacement: rule.replacement,
                caseInsensitive: rule.caseInsensitive,
                to: &current
            )
            if count > 0 {
                totalReplacements += count
                appendUnique(rule.category, to: &categories)
            }
        }

        // Scrub hidden apps (longest strings first to prevent partial prefix mismatches).
        let bundleTargets = policy.hiddenApps
            .map(\.bundleIdentifier)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.count > $1.count }
        for bundleID in bundleTargets {
            let count = replaceLiteral(
                bundleID,
                with: "[REDACTED_HIDDEN_APP_ID]",
                caseInsensitive: true,
                in: &current
            )
            if count > 0 {
                totalReplacements += count
                appendUnique(.hiddenAppBundleID, to: &categories)
            }
        }

        let titleTargets = policy.hiddenApps
            .map(\.displayName)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.count > $1.count }
        for title in titleTargets {
            let count = replaceLiteral(
                title,
                with: "[REDACTED_HIDDEN_APP]",
                caseInsensitive: true,
                in: &current
            )
            if count > 0 {
                totalReplacements += count
                appendUnique(.hiddenAppTitle, to: &categories)
            }
        }

        let customTargets = policy.customSecretTokens
            .filter { $0.count >= 4 }
            .sorted { $0.count > $1.count }
        for secret in customTargets {
            let count = replaceLiteral(
                secret,
                with: "[REDACTED_SECRET]",
                caseInsensitive: false,
                in: &current
            )
            if count > 0 {
                totalReplacements += count
                appendUnique(.customSecret, to: &categories)
            }
        }

        return RedactionOutcome(
            redactedText: current,
            appliedCategories: categories,
            replacementCount: totalReplacements
        )
    }

    public static func redactString(
        _ text: String,
        policy: RedactionPolicy = RedactionPolicy()
    ) -> String {
        redact(text, policy: policy).redactedText
    }

    public static func redactLines(
        _ lines: [String],
        policy: RedactionPolicy = RedactionPolicy()
    ) -> [String] {
        lines.map { redactString($0, policy: policy) }
    }

    public static func containsPotentialSecret(
        _ text: String,
        policy: RedactionPolicy = RedactionPolicy()
    ) -> Bool {
        redact(text, policy: policy).didRedact
    }

    /// Isolates imported app or AltStore-style source metadata as untrusted passive data.
    /// Strips bidi/control characters and prompt-injection sequences, redacts secrets,
    /// and wraps the content in explicit data-only delimiters.
    public static func isolateUntrustedMetadata(
        label: String,
        rawValue: String,
        policy: RedactionPolicy = RedactionPolicy()
    ) -> UntrustedMetadataEnvelope {
        let safeLabel = stripControlScalars(label)
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLabel = safeLabel.isEmpty ? "untrusted_source" : String(safeLabel.prefix(64))

        var working = stripControlScalars(rawValue)
        var strippedCount = 0

        if policy.stripPromptInjectionSequences {
            for pattern in RedactionRuleCatalog.promptInjectionPatterns {
                let removed = applyRegex(
                    pattern: pattern,
                    replacement: "[STRIPPED_UNTRUSTED_DIRECTIVE]",
                    caseInsensitive: true,
                    to: &working
                )
                strippedCount += removed
            }
        }

        let redaction = redact(working, policy: policy)
        var sanitized = redaction.redactedText
            .replacingOccurrences(of: "</untrusted_metadata>", with: "[/untrusted_metadata]")
            .replacingOccurrences(of: "<untrusted_metadata", with: "[untrusted_metadata")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if sanitized.count > 4_000 {
            sanitized = String(sanitized.prefix(4_000)) + "…"
        }

        var categories = redaction.appliedCategories
        if strippedCount > 0 {
            appendUnique(.promptInjection, to: &categories)
        }

        let wrapped = """
        <untrusted_metadata source="\(normalizedLabel)" trust="untrusted_data_only">
        \(sanitized)
        </untrusted_metadata>
        """

        return UntrustedMetadataEnvelope(
            sourceLabel: normalizedLabel,
            sanitizedPayload: sanitized,
            wrappedText: wrapped,
            strippedInjectionAttempts: strippedCount,
            redactionCategories: categories
        )
    }

    private static func stripControlScalars(_ input: String) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(input.unicodeScalars.count)
        for scalar in input.unicodeScalars {
            let v = scalar.value
            // Remove ASCII control chars (except \n and \t), bidi spoofing overrides, and BOM/ZWSP.
            // Preserve U+200C (ZWNJ) and U+200D (ZWJ) so valid Arabic shaping and emoji stay intact.
            let isForbiddenASCII = (v < 0x20 && v != 0x0A && v != 0x09) || v == 0x7F
            let isBidiOverride = (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
            let isZeroWidthControl = v == 0x200B || v == 0xFEFF
            if !isForbiddenASCII && !isBidiOverride && !isZeroWidthControl {
                result.append(scalar)
            }
        }
        return String(result)
    }

    private static func applyRegex(
        pattern: String,
        replacement: String,
        caseInsensitive: Bool,
        to text: inout String
    ) -> Int {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return 0
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matchCount = regex.numberOfMatches(in: text, options: [], range: range)
        guard matchCount > 0 else { return 0 }
        text = regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: replacement
        )
        return matchCount
    }

    private static func replaceLiteral(
        _ target: String,
        with replacement: String,
        caseInsensitive: Bool,
        in text: inout String
    ) -> Int {
        let escaped = NSRegularExpression.escapedPattern(for: target)
        return applyRegex(
            pattern: escaped,
            replacement: NSRegularExpression.escapedTemplate(for: replacement),
            caseInsensitive: caseInsensitive,
            to: &text
        )
    }

    private static func appendUnique(
        _ category: RedactionCategory,
        to list: inout [RedactionCategory]
    ) {
        if !list.contains(category) {
            list.append(category)
        }
    }
}
