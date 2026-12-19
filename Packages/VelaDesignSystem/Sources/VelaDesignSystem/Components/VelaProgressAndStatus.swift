import Foundation
import SwiftUI

/// Honest progress model separating determinate progress (`0...1`) from
/// indeterminate unknown-total transfers. Never invents a percentage when
/// total bytes are unavailable.
public enum VelaProgressState: Sendable, Equatable, Hashable {
    case determinate(fraction: Double, completedBytes: Int64? = nil, totalBytes: Int64? = nil)
    case indeterminate(receivedBytes: Int64? = nil)

    /// Builds an honest progress state from transfer byte counters.
    ///
    /// Returns `.indeterminate(receivedBytes:)` whenever `totalBytes` is `nil` or `<= 0`,
    /// guaranteeing Vela never fabricates a percentage for unknown-length streams.
    public static func transfer(receivedBytes: Int64, totalBytes: Int64?) -> VelaProgressState {
        let safeReceived = max(receivedBytes, 0)
        guard let totalBytes, totalBytes > 0 else {
            return .indeterminate(receivedBytes: safeReceived)
        }
        let ratio = min(max(Double(safeReceived) / Double(totalBytes), 0.0), 1.0)
        return .determinate(
            fraction: ratio,
            completedBytes: safeReceived,
            totalBytes: totalBytes
        )
    }

    /// Clamped `0...1` completion fraction for determinate progress, or `nil` when indeterminate.
    public var clampedFraction: Double? {
        switch self {
        case .determinate(let fraction, _, _):
            min(max(fraction, 0.0), 1.0)
        case .indeterminate:
            nil
        }
    }

    /// Whether an honest percentage can be presented to the user.
    public var hasKnownPercentage: Bool {
        clampedFraction != nil
    }
}

/// Compact progress indicator supporting both determinate (`0...1`) and
/// indeterminate unknown-total transfers while respecting Dynamic Type and
/// Reduce Motion.
public struct VelaProgressBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .footnote) private var ringSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var ringLineWidth: CGFloat = 2.25
    @ScaledMetric(relativeTo: .footnote) private var horizontalSpacing: CGFloat = 8

    private let state: VelaProgressState
    private let label: Text?
    private let tint: Color?

    public init(
        state: VelaProgressState,
        label: LocalizedStringResource? = nil,
        tint: Color? = nil
    ) {
        self.state = state
        self.label = label.map { Text($0) }
        self.tint = tint
    }

    public init(
        state: VelaProgressState,
        verbatimLabel: String,
        tint: Color? = nil
    ) {
        self.state = state
        self.label = Text(verbatim: verbatimLabel)
        self.tint = tint
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let effectiveTint = tint ?? palette.brandAccent

        HStack(alignment: .center, spacing: horizontalSpacing) {
            indicator(palette: palette, effectiveTint: effectiveTint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let label {
                    label
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.primaryForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }

                metricLine(palette: palette)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityProgressValue)
    }

    @ViewBuilder
    private func indicator(palette: VelaPalette, effectiveTint: Color) -> some View {
        switch state {
        case .determinate(let fraction, _, _):
            let clamped = min(max(fraction, 0.0), 1.0)
            ZStack {
                Circle()
                    .stroke(palette.subtleFill, lineWidth: ringLineWidth)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        effectiveTint,
                        style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.2),
                        value: clamped
                    )
            }
            .frame(width: ringSize, height: ringSize)

        case .indeterminate:
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .tint(effectiveTint)
                .frame(width: ringSize, height: ringSize)
        }
    }

    @ViewBuilder
    private func metricLine(palette: VelaPalette) -> some View {
        switch state {
        case .determinate(let fraction, let completedBytes, let totalBytes):
            let clamped = min(max(fraction, 0.0), 1.0)
            HStack(spacing: 6) {
                Text(clamped, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(palette.secondaryForeground)

                if let completedBytes, let totalBytes, totalBytes > 0 {
                    let byteFormat = ByteCountFormatStyle(style: .file, locale: locale)
                    let received = completedBytes.formatted(byteFormat)
                    let total = totalBytes.formatted(byteFormat)
                    Text(
                        "\(received) of \(total)",
                        bundle: Bundle.module,
                        comment: "Determinate transfer progress label — the first variable is received bytes, the second is total bytes."
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.tertiaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

        case .indeterminate(let receivedBytes):
            if let receivedBytes {
                let formatted = receivedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                Text(
                    "Downloaded \(formatted)",
                    bundle: Bundle.module,
                    comment: "Indeterminate transfer progress label showing received byte count when total size is unknown."
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(palette.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
            } else if label == nil {
                Text(
                    "In progress",
                    bundle: Bundle.module,
                    comment: "Fallback indeterminate progress label when neither percentage nor byte count is available."
                )
                .font(.caption)
                .foregroundStyle(palette.secondaryForeground)
            }
        }
    }

    private var accessibilityProgressValue: Text {
        switch state {
        case .determinate(let fraction, _, _):
            let clamped = min(max(fraction, 0.0), 1.0)
            return Text(clamped, format: .percent.precision(.fractionLength(0)))

        case .indeterminate(let receivedBytes):
            if let receivedBytes {
                let formatted = receivedBytes.formatted(ByteCountFormatStyle(style: .file, locale: locale))
                return Text(
                    "Downloaded \(formatted), total size unknown",
                    bundle: Bundle.module,
                    comment: "VoiceOver progress value when total byte count is unavailable."
                )
            }
            return Text(
                "In progress",
                bundle: Bundle.module,
                comment: "Fallback indeterminate progress label when neither percentage nor byte count is available."
            )
        }
    }
}

/// Sleek status pill that always pairs an SF Symbol with written text,
/// ensuring state is never communicated through color alone.
public struct VelaStatusTag: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .caption2) private var horizontalPadding: CGFloat = 8
    @ScaledMetric(relativeTo: .caption2) private var verticalPadding: CGFloat = 3.5
    @ScaledMetric(relativeTo: .caption2) private var itemSpacing: CGFloat = 4

    private let title: Text
    private let systemImage: String
    private let tone: VelaStatusTone

    public init(
        _ title: LocalizedStringResource,
        systemImage: String? = nil,
        tone: VelaStatusTone = .neutral
    ) {
        self.title = Text(title)
        self.systemImage = systemImage ?? tone.defaultSymbolName
        self.tone = tone
    }

    public init(
        verbatim title: String,
        systemImage: String? = nil,
        tone: VelaStatusTone = .neutral
    ) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage ?? tone.defaultSymbolName
        self.tone = tone
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let toneColor = palette.foregroundColor(for: tone)
        let shape = Capsule(style: .continuous)

        HStack(alignment: .firstTextBaseline, spacing: itemSpacing) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(toneColor)
                .accessibilityHidden(true)

            title
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tone == .neutral ? palette.primaryForeground : toneColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(palette.surfaceTint(for: tone), in: shape)
        .overlay {
            shape.strokeBorder(
                colorSchemeContrast == .increased ? toneColor : .clear,
                lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.0
            )
        }
        .accessibilityElement(children: .combine)
    }
}
