import SwiftUI
import VelaCore
import VelaDesignSystem

/// Direct HTTPS IPA import sheet enforcing live `EndpointValidator.validateExternalHTTPS`
/// verification and optional 64-character SHA-256 checksum pinning before streaming download.
public struct HTTPSImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var urlInput: String = ""
    @State private var sha256Input: String = ""
    @State private var isStartingDownload: Bool = false
    @State private var submissionError: String? = nil

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private enum URLValidationState {
        case empty
        case invalidSyntax
        case blocked(String)
        case valid(ValidatedEndpoint)
    }

    private enum DigestValidationState {
        case omitted
        case valid(String)
        case invalid
    }

    private var urlValidation: URLValidationState {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard let parsed = URL(string: trimmed), parsed.scheme != nil else {
            return .invalidSyntax
        }
        do {
            let validated = try EndpointValidator.validateExternalHTTPS(parsed)
            return .valid(validated)
        } catch let error as VelaError {
            return .blocked(error.userSummary)
        } catch {
            return .blocked(error.localizedDescription)
        }
    }

    private var digestValidation: DigestValidationState {
        let trimmed = sha256Input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return .omitted }
        let isValidHex = trimmed.count == 64 && trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
        return isValidHex ? .valid(trimmed) : .invalid
    }

    private var canStartDownload: Bool {
        guard !isStartingDownload else { return false }
        guard case .valid = urlValidation else { return false }
        if case .invalid = digestValidation { return false }
        return true
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            Form {
                urlSection(palette: palette)
                digestSection(palette: palette)
            }
            .velaScrollEdgeFade()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomDownloadDock
            }
            .navigationTitle("Download from HTTPS URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func urlSection(palette: VelaPalette) -> some View {
        Section {
            TextField(
                text: $urlInput,
                prompt: Text(verbatim: "https://example.com/App.ipa")
            ) {
                Text("Package URL", comment: "Accessible label for the direct HTTPS IPA download URL text field.")
            }
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .environment(\.layoutDirection, .leftToRight)
            .onChange(of: urlInput) { _, _ in
                submissionError = nil
            }

            switch urlValidation {
            case .empty:
                EmptyView()
            case .valid(let endpoint):
                HStack(spacing: 8) {
                    VelaStatusTag("HTTPS verified", systemImage: "checkmark.shield.fill", tone: .positive)
                    Spacer(minLength: 8)
                    LTRIsolatedText(endpoint.host, font: .caption, isSelectable: false)
                        .foregroundStyle(palette.secondaryForeground)
                }
            case .invalidSyntax:
                VStack(alignment: .leading, spacing: 6) {
                    VelaStatusTag("Invalid URL", systemImage: "exclamationmark.triangle.fill", tone: .attention)
                    Text(
                        "Enter a complete public HTTPS address starting with https://.",
                        comment: "Validation message when the typed HTTPS IPA download URL has invalid syntax."
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                }
            case .blocked(let reason):
                VStack(alignment: .leading, spacing: 6) {
                    VelaStatusTag("Blocked URL", systemImage: "xmark.shield.fill", tone: .critical)
                    Text(verbatim: reason)
                        .font(.footnote)
                        .foregroundStyle(palette.criticalForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Package URL", comment: "Section header for entering a direct HTTPS IPA link.")
        } footer: {
            Text(
                "Only public HTTPS URLs are permitted. Plain HTTP, local hosts, private IP ranges, and embedded credentials are blocked.",
                comment: "Security footer explaining HTTPS and SSRF rules for direct IPA downloads."
            )
        }
    }

    private func digestSection(palette: VelaPalette) -> some View {
        Section {
            TextField("Optional 64-character SHA-256 hex digest", text: $sha256Input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .environment(\.layoutDirection, .leftToRight)

            switch digestValidation {
            case .omitted:
                EmptyView()
            case .valid:
                VelaStatusTag("SHA-256 pinned", systemImage: "lock.shield.fill", tone: .positive)
            case .invalid:
                Text(
                    "Enter a 64-character hexadecimal SHA-256 digest, or leave this field blank.",
                    comment: "Validation message when the optional SHA-256 digest field is malformed."
                )
                .font(.footnote)
                .foregroundStyle(palette.criticalForeground)
                .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Integrity Verification", comment: "Section header for optional SHA-256 checksum pinning.")
        } footer: {
            Text(
                "When provided, Vela verifies the downloaded file against this SHA-256 digest before opening signing review.",
                comment: "Footer explaining streaming SHA-256 verification before Import Review."
            )
        }
    }

    private var bottomDownloadDock: some View {
        VStack(spacing: 10) {
            if let submissionError {
                VelaStatusBanner(verbatim: submissionError, tone: .critical)
            }

            Button {
                Task { await startDownload() }
            } label: {
                HStack(spacing: 8) {
                    if isStartingDownload {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("Download & Review", comment: "Primary button starting a live HTTPS IPA download for review.")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!canStartDownload)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
    }

    private func startDownload() async {
        guard case .valid(let endpoint) = urlValidation else { return }
        let pinnedDigest: String?
        if case .valid(let hex) = digestValidation {
            pinnedDigest = hex
        } else {
            pinnedDigest = nil
        }

        isStartingDownload = true
        submissionError = nil
        defer { isStartingDownload = false }

        let inferredName = inferredAppName(from: endpoint)
        if let jobID = await coordinator.startLiveDownload(
            appName: inferredName,
            bundleID: endpoint.host,
            remoteURL: endpoint.url,
            expectedSHA256: pinnedDigest,
            sourceName: endpoint.host,
            sourceID: nil,
            version: nil
        ) {
            dismiss()
            coordinator.router.open(.job(jobID: jobID, accountScope: coordinator.store.activePurchasingAccountID))
        } else {
            submissionError = coordinator.activity.lastError?.userSummary
                ?? "Could not start download from this HTTPS URL."
        }
    }

    private func inferredAppName(from endpoint: ValidatedEndpoint) -> String {
        let base = endpoint.url.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty && base != "/" {
            return base
        }
        return endpoint.host
    }
}
