import SwiftUI
import VelaCore
import VelaDesignSystem
#if canImport(UIKit)
import UIKit
#endif

/// Previews the allowlist-redacted `RedactedSupportReport` before copying or sharing,
/// surfacing 3-state Developer Mode cleanly without ever exposing secrets.
public struct SupportReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var copyTriggerCount: Int = 0
    @State private var didCopy: Bool = false

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    private var activeReport: RedactedSupportReport {
        if let existing = coordinator.lastSupportReport {
            return existing
        }
        let input = SupportReportInput(
            stage: "general",
            route: "diagnostics",
            osBuild: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            eventDate: Date(),
            errorCategory: coordinator.activity.lastError?.category ?? .unknown,
            developerMode: .unknown,
            technicalCode: coordinator.activity.lastError?.technicalCode ?? "NONE",
            rawDiagnosticNotes: coordinator.activity.lastError?.userSummary
        )
        return SupportReportBuilder.build(from: input, for: .supportExport)
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let report = activeReport
        let previewText = report.formattedPreviewText()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    metadataSummaryCard(report: report, palette: palette)

                    if let guidance = report.developerModeGuidance {
                        VelaStatusBanner(
                            "Developer Mode Disabled",
                            message: LocalizedStringResource(
                                "Turn on Developer Mode in Settings > Privacy & Security, then restart if prompted.",
                                comment: "Guidance shown ONLY when Developer Mode is confirmed disabled."
                            ),
                            systemImage: "wrench.and.screwdriver",
                            tone: .attention
                        )
                        .accessibilityLabel(Text(verbatim: guidance))
                    }

                    previewTextCard(previewText: previewText, palette: palette)

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.shield")
                            .font(.footnote)
                            .foregroundStyle(palette.positiveForeground)
                            .accessibilityHidden(true)
                        Text(
                            "Emails, tokens, private keys, pairing records, team IDs, device UDIDs, query strings, and local paths are scrubbed automatically.",
                            comment: "Privacy footer note beneath the outgoing support report preview."
                        )
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 4)

                    exportActionsBar(previewText: previewText)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(palette.groupedBackground)
            .velaScrollEdgeFade()
            .navigationTitle("Support Report")
            .navigationBarTitleDisplayMode(.inline)
            .velaSuccessFeedback(trigger: copyTriggerCount)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func metadataSummaryCard(report: RedactedSupportReport, palette: VelaPalette) -> some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Included Summary", comment: "Heading for allowlisted support report metadata.")
                    .font(.headline)
                    .foregroundStyle(palette.primaryForeground)
                    .accessibilityAddTraits(.isHeader)

                AdaptiveDetailRow("Stage", technicalValue: report.stage)
                AdaptiveDetailRow("Route", technicalValue: report.route)
                AdaptiveDetailRow("Error Category", technicalValue: report.errorCategory.rawValue)
                AdaptiveDetailRow("Technical Code", technicalValue: report.technicalCode)
                AdaptiveDetailRow("App Version", technicalValue: report.appVersion)
                AdaptiveDetailRow("OS Build", technicalValue: report.osBuild)
                AdaptiveDetailRow("Developer Mode") {
                    VelaStatusTag(
                        developerModeLabel(report.developerMode),
                        tone: developerModeTone(report.developerMode)
                    )
                }
            }
        }
    }

    private func previewTextCard(previewText: String, palette: VelaPalette) -> some View {
        VelaGroupedCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Outgoing Preview", comment: "Heading above the exact text copied or shared in a support report.")
                        .font(.headline)
                        .foregroundStyle(palette.primaryForeground)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if didCopy {
                        VelaStatusTag("Copied", systemImage: "checkmark", tone: .positive)
                    }
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    LTRIsolatedText(previewText, font: .caption, isSelectable: true)
                        .foregroundStyle(palette.primaryForeground)
                        .padding(10)
                }
                .background(palette.codeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func exportActionsBar(previewText: String) -> some View {
        GlassEffectContainer(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    copyButton(previewText: previewText)
                    shareButton(previewText: previewText)
                }
                VStack(alignment: .leading, spacing: 10) {
                    copyButton(previewText: previewText)
                    shareButton(previewText: previewText)
                }
            }
        }
    }

    private func copyButton(previewText: String) -> some View {
        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = previewText
            #endif
            didCopy = true
            copyTriggerCount += 1
        } label: {
            Label("Copy Report", systemImage: "doc.on.doc")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private func shareButton(previewText: String) -> some View {
        ShareLink(
            item: previewText,
            subject: Text("Vela Support Report", comment: "Share sheet subject for a redacted Vela support report.")
        ) {
            Label("Share Report", systemImage: "square.and.arrow.up")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private func developerModeLabel(_ status: DeveloperModeStatus) -> LocalizedStringResource {
        switch status {
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .unknown: "Unknown"
        }
    }

    private func developerModeTone(_ status: DeveloperModeStatus) -> VelaStatusTone {
        switch status {
        case .enabled: .positive
        case .disabled: .attention
        case .unknown: .neutral
        }
    }
}
