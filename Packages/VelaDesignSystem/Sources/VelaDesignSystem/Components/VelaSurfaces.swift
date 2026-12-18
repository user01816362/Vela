import Foundation
import SwiftUI

/// Floating Apple Liquid Glass surface reserved for navigation chrome,
/// contextual toolbars, and composer bars.
///
/// Never wrap individual scrolling list rows in `VelaGlassBar`. When the user
/// enables Reduce Transparency, this view renders a stable opaque system surface
/// with a crisp separator border while keeping structural view identity intact.
public struct VelaGlassBar<BarShape: InsettableShape, Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric private var horizontalPadding: CGFloat
    @ScaledMetric private var verticalPadding: CGFloat

    private let shape: BarShape
    private let tint: Color?
    private let interactive: Bool
    private let content: Content

    public init(
        shape: BarShape,
        tint: Color? = nil,
        interactive: Bool = false,
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.shape = shape
        self.tint = tint
        self.interactive = interactive
        self._horizontalPadding = ScaledMetric(wrappedValue: horizontalPadding, relativeTo: .body)
        self._verticalPadding = ScaledMetric(wrappedValue: verticalPadding, relativeTo: .body)
        self.content = content()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let activeGlass = resolvedGlass()

        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                if reduceTransparency {
                    shape
                        .fill(palette.opaqueChromeSurface)
                        .overlay {
                            shape.strokeBorder(
                                palette.borderColor(for: colorSchemeContrast),
                                lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
                            )
                        }
                }
            }
            .glassEffect(reduceTransparency ? .identity : activeGlass, in: shape)
    }

    private func resolvedGlass() -> Glass {
        var glass = Glass.regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

public extension VelaGlassBar where BarShape == Capsule {
    init(
        tint: Color? = nil,
        interactive: Bool = false,
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            shape: Capsule(style: .continuous),
            tint: tint,
            interactive: interactive,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            content: content
        )
    }
}

/// Groups multiple Liquid Glass controls inside a native iOS 27 `GlassEffectContainer`
/// so sibling chrome controls coordinate cleanly while respecting Reduce Transparency.
public struct VelaGlassControlGroup<Content: View>: View {
    @ScaledMetric private var spacing: CGFloat

    private let content: Content

    public init(
        spacing: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self._spacing = ScaledMetric(wrappedValue: spacing, relativeTo: .body)
        self.content = content()
    }

    public var body: some View {
        GlassEffectContainer(spacing: spacing) {
            content
        }
    }
}

/// Calm neutral grouped card backed by system grouped surface colors and an
/// explicit separator border (never shadow-only boundaries).
public struct VelaGroupedCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric private var contentPadding: CGFloat

    private let cornerRadius: CGFloat
    private let borderTint: Color?
    private let content: Content

    public init(
        cornerRadius: CGFloat = 16,
        borderTint: Color? = nil,
        padding: CGFloat = 16,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.borderTint = borderTint
        self._contentPadding = ScaledMetric(wrappedValue: padding, relativeTo: .body)
        self.content = content()
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let cardShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let strokeColor = borderTint ?? palette.borderColor(for: colorSchemeContrast)

        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(contentPadding)
            .background(palette.groupedSurface, in: cardShape)
            .overlay {
                cardShape.strokeBorder(
                    strokeColor,
                    lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
                )
            }
    }
}

/// Single consequential issue banner pairing an SF Symbol, concise text, and an
/// optional single action button.
///
/// Adapts automatically from a horizontal layout at standard text sizes to a
/// stacked layout at narrow widths or Accessibility Dynamic Type sizes so copy
/// is never truncated.
public struct VelaStatusBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var contentSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var cardPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) private var buttonHorizontalPadding: CGFloat = 12

    private let title: Text
    private let message: Text?
    private let systemImage: String
    private let tone: VelaStatusTone
    private let actionTitle: Text?
    private let actionRole: ButtonRole?
    private let action: (@MainActor () -> Void)?

    public init(
        _ title: LocalizedStringResource,
        message: LocalizedStringResource? = nil,
        systemImage: String? = nil,
        tone: VelaStatusTone = .attention,
        actionTitle: LocalizedStringResource? = nil,
        actionRole: ButtonRole? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        self.title = Text(title)
        self.message = message.map { Text($0) }
        self.systemImage = systemImage ?? tone.defaultSymbolName
        self.tone = tone
        self.actionTitle = actionTitle.map { Text($0) }
        self.actionRole = actionRole
        self.action = action
    }

    public init(
        verbatim title: String,
        message: String? = nil,
        systemImage: String? = nil,
        tone: VelaStatusTone = .attention,
        actionTitle: LocalizedStringResource? = nil,
        actionRole: ButtonRole? = nil,
        action: (@MainActor () -> Void)? = nil
    ) {
        self.title = Text(verbatim: title)
        self.message = message.map { Text(verbatim: $0) }
        self.systemImage = systemImage ?? tone.defaultSymbolName
        self.tone = tone
        self.actionTitle = actionTitle.map { Text($0) }
        self.actionRole = actionRole
        self.action = action
    }

    public init(
        verbatim title: String,
        message: String? = nil,
        systemImage: String? = nil,
        tone: VelaStatusTone = .attention,
        verbatimActionTitle: String,
        actionRole: ButtonRole? = nil,
        action: @escaping @MainActor () -> Void
    ) {
        self.title = Text(verbatim: title)
        self.message = message.map { Text(verbatim: $0) }
        self.systemImage = systemImage ?? tone.defaultSymbolName
        self.tone = tone
        self.actionTitle = Text(verbatim: verbatimActionTitle)
        self.actionRole = actionRole
        self.action = action
    }

    public var body: some View {
        let palette = VelaPalette.resolved(for: colorScheme, mode: appearanceMode, contrast: colorSchemeContrast, reduceTransparency: reduceTransparency)
        let toneColor = palette.foregroundColor(for: tone)
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stackedLayout(palette: palette, toneColor: toneColor)
            } else {
                ViewThatFits(in: .horizontal) {
                    inlineLayout(palette: palette, toneColor: toneColor)
                    stackedLayout(palette: palette, toneColor: toneColor)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(cardPadding)
        .background(palette.groupedSurface, in: cardShape)
        .overlay {
            cardShape.strokeBorder(
                colorSchemeContrast == .increased
                    ? toneColor
                    : palette.borderColor(for: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
            )
        }
    }

    private func inlineLayout(palette: VelaPalette, toneColor: Color) -> some View {
        HStack(alignment: .center, spacing: contentSpacing) {
            symbolBadge(palette: palette, toneColor: toneColor)
            textStack(palette: palette)
            if actionTitle != nil && action != nil {
                Spacer(minLength: 8)
                actionButton(palette: palette, toneColor: toneColor)
            }
        }
    }

    private func stackedLayout(palette: VelaPalette, toneColor: Color) -> some View {
        VStack(alignment: .leading, spacing: contentSpacing) {
            HStack(alignment: .top, spacing: contentSpacing) {
                symbolBadge(palette: palette, toneColor: toneColor)
                textStack(palette: palette)
            }
            actionButton(palette: palette, toneColor: toneColor)
        }
    }

    private func symbolBadge(palette: VelaPalette, toneColor: Color) -> some View {
        Image(systemName: systemImage)
            .font(.headline)
            .foregroundStyle(toneColor)
            .padding(8)
            .background(palette.surfaceTint(for: tone), in: Circle())
            .accessibilityHidden(true)
    }

    private func textStack(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            title
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryForeground)
                .fixedSize(horizontal: false, vertical: true)

            if let message {
                message
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func actionButton(palette: VelaPalette, toneColor: Color) -> some View {
        if let actionTitle, let action {
            Button(role: actionRole, action: action) {
                actionTitle
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(actionRole == .destructive ? palette.criticalForeground : palette.primaryForeground)
                    .padding(.horizontal, buttonHorizontalPadding)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(palette.controlFill, in: Capsule(style: .continuous))
                    .overlay {
                        Capsule(style: .continuous).strokeBorder(
                            colorSchemeContrast == .increased ? toneColor : palette.hairlineSeparator,
                            lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
                        )
                    }
            }
            .buttonStyle(.plain)
            .accessibilityShowsLargeContentViewer {
                Label {
                    actionTitle
                } icon: {
                    Image(systemName: systemImage)
                }
            }
        }
    }
}
