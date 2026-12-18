import Foundation

struct RedactionPatternRule: Sendable {
    let category: RedactionCategory
    let pattern: String
    let replacement: String
    let caseInsensitive: Bool

    init(
        category: RedactionCategory,
        pattern: String,
        replacement: String,
        caseInsensitive: Bool = false
    ) {
        self.category = category
        self.pattern = pattern
        self.replacement = replacement
        self.caseInsensitive = caseInsensitive
    }
}

enum RedactionRuleCatalog: Sendable {
    static let secretRules: [RedactionPatternRule] = [
        // 1. PEM private keys, certificates, PKCS#7/8/12 blocks
        RedactionPatternRule(
            category: .pemBlock,
            pattern: #"-----BEGIN [A-Z0-9 ]+-----[\s\S]*?-----END [A-Z0-9 ]+-----"#,
            replacement: "[REDACTED_PEM]"
        ),
        // 2. Pairing record XML plist key/data blocks
        RedactionPatternRule(
            category: .pairingRecord,
            pattern: #"(?is)<key>\s*(HostPrivateKey|HostCertificate|DeviceCertificate|RootPrivateKey|RootCertificate|EscrowBag|PairRecord|SystemBUID|HostID|WiFiMACAddress)\s*</key>\s*<(?:data|string)>[\s\S]*?</(?:data|string)>"#,
            replacement: "<key>$1</key><string>[REDACTED_PAIRING]</string>",
            caseInsensitive: true
        ),
        // 3. Pairing record key-value pairs (JSON / log / plist style)
        RedactionPatternRule(
            category: .pairingRecord,
            pattern: #"(?i)("?(?:pair[_-]?record|pairrecorddata|hostprivatekey|hostcertificate|devicecertificate|rootprivatekey|rootcertificate|escrowbag|systembuid|wifimacaddress)"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&}\]]+)"#,
            replacement: "$1[REDACTED_PAIRING]",
            caseInsensitive: true
        ),
        // 4. PKCS#12 data URIs, labeled .p12 base64 blobs, and raw ASN.1 DER base64 blobs
        RedactionPatternRule(
            category: .pkcs12Blob,
            pattern: #"(?i)data:application/(?:x-pkcs12|octet-stream);base64,[A-Za-z0-9+/=\s]{16,}"#,
            replacement: "[REDACTED_P12_BLOB]",
            caseInsensitive: true
        ),
        RedactionPatternRule(
            category: .pkcs12Blob,
            pattern: #"(?i)("?(?:p12(?:_?data|_?blob|_?base64)?|pkcs12(?:_?data|_?blob)?|private[_-]?key[_-]?blob)"?\s*[:=]\s*)("?[A-Za-z0-9+/=]{24,}"?)"#,
            replacement: "$1[REDACTED_P12_BLOB]",
            caseInsensitive: true
        ),
        RedactionPatternRule(
            category: .pkcs12Blob,
            pattern: #"\bMII[A-Za-z0-9+/]{45,}={0,2}\b"#,
            replacement: "[REDACTED_P12_BLOB]"
        ),
        // 5. Bearer tokens
        RedactionPatternRule(
            category: .bearerToken,
            pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{6,}"#,
            replacement: "Bearer [REDACTED_TOKEN]",
            caseInsensitive: true
        ),
        // 6. JWT tokens
        RedactionPatternRule(
            category: .jwt,
            pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            replacement: "[REDACTED_JWT]"
        ),
        // 7. Known API keys and labeled secret fields
        RedactionPatternRule(
            category: .apiKey,
            pattern: #"\b(?:sk-(?:proj-|ant-)?[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{16,}|gho_[A-Za-z0-9]{16,}|AIza[0-9A-Za-z_-]{20,}|xox[baprs]-[A-Za-z0-9-]{12,}|AKIA[0-9A-Z]{16})\b"#,
            replacement: "[REDACTED_API_KEY]"
        ),
        RedactionPatternRule(
            category: .apiKey,
            pattern: #"(?i)("?(?:api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret|session[_-]?id|session[_-]?token|auth[_-]?token|authorization|password|passphrase|secret[_-]?key|private[_-]?key)"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&}\]]+)"#,
            replacement: "$1[REDACTED_SECRET]",
            caseInsensitive: true
        ),
        // 8. URL query secrets
        RedactionPatternRule(
            category: .querySecret,
            pattern: #"(?i)((?:https?|vela)://[^\s?"'#]+)\?[^\s"'#]+"#,
            replacement: "$1?[REDACTED_QUERY]",
            caseInsensitive: true
        ),
        // 9. Emails
        RedactionPatternRule(
            category: .email,
            pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#,
            replacement: "[REDACTED_EMAIL]"
        ),
        // 10. Device UDIDs (modern 24-char hyphenated and 40-char legacy hex)
        RedactionPatternRule(
            category: .deviceUDID,
            pattern: #"\b00008\d{3}-[0-9A-Fa-f]{16}\b"#,
            replacement: "[REDACTED_DEVICE_UDID]"
        ),
        RedactionPatternRule(
            category: .deviceUDID,
            pattern: #"\b[0-9a-fA-F]{40}\b"#,
            replacement: "[REDACTED_DEVICE_UDID]"
        ),
        // 11. Labeled Team IDs
        RedactionPatternRule(
            category: .teamIdentifier,
            pattern: #"(?i)\b(team[_ -]?id|ou)\s*[:=]\s*[A-Z0-9]{10}\b"#,
            replacement: "$1=[REDACTED_TEAM_ID]",
            caseInsensitive: true
        ),
        // 12. User filesystem paths
        RedactionPatternRule(
            category: .filesystemPath,
            pattern: #"(?:file://)?(/(?:Users|var/mobile|private/var/mobile|private/var|var|Volumes|Library|Applications)/[^\s,;:"'()\[\]{}]+)"#,
            replacement: "[REDACTED_PATH]"
        ),
        RedactionPatternRule(
            category: .filesystemPath,
            pattern: #"(?<!\S)~/(?:[^\s,;:"'()\[\]{}]+)"#,
            replacement: "[REDACTED_PATH]"
        ),
    ]

    static let promptInjectionPatterns: [String] = [
        #"(?i)<\|(?:im_start|im_end|system|assistant|user|endoftext)\|>"#,
        #"(?i)</?untrusted_metadata[^>]*>"#,
        #"(?i)\b(?:ignore|disregard|override|forget)\s+(?:all\s+)?(?:previous|prior|above)\s+(?:instructions|prompts|rules|directions)\b"#,
        #"(?i)(?:^|\n)\s*(?:#{1,6}\s*)?(?:system|developer)\s*(?:prompt|instructions?|override)\s*:"#,
        #"(?i)\b(?:you are now|act as root|execute shell|run terminal command|reveal system prompt)\b"#,
    ]
}
