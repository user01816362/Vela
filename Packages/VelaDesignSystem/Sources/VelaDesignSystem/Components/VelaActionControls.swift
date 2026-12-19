import Foundation
import SwiftUI

/// Visual hierarchy level for `GestureLockedActionButton`.
public enum VelaActionProminence: String, Sendable, Codable, Hashable, CaseIterable {
    case standard
    case prominent
    case quiet
    case destructive
}

/// Primary or contextual action button protected by `GestureLockPolicy`.
///
/// Prevents mid-gesture races where a finger pressing **Cancel** or **Stop**
/// accidentally triggers a newly substituted **Open** or **Run** action when a
/// job finishes mid-tap. Maintains a single stable `Button` identity so VoiceOver
/// focus survives transitions, enforces a 44x44pt hit target, and renders sleek
/// App Store–grade capsules with iOS 27 Liquid Glass on prominent CTAs.
public struct GestureLockedActionButton<ActionID: Hashable & Sendable>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var policy = GestureLockPolicy<ActionID>()
    @State private var isInteractionLocked: Bool = false
    @State private var unlockTask: Task<Void, Never>? = nil

    private let actionID: ActionID
    private let title: Text
    private let systemImage: String?
    private let accessibilityLabelText: Text
    private let role: ButtonRole?
    private let prominence: VelaActionProminence
    private let tint: Color?
    private let completionLockDuration: TimeInterval
    private let isEnabled: Bool
    private let action: @MainActor () -> Void

    public init(
        actionID: ActionID,
        title: LocalizedStringResource,
        systemImage: String? = nil,
        accessibilityLabel: LocalizedStringResource? = nil,
        role: ButtonRole? = nil,
        prominence: VelaActionProminence = .standard,
        tint: Color? = nil,
        completionLockDuration: TimeInterval = GestureLockPolicy<ActionID>.defaultCompletionLockDuration,
        isEnabled: Bool = true,
        action: @escaping @MainActor () -> Void
    ) {
        self.actionID = actionID
        self.title = Text(title)
        self.systemImage = systemImage
        self.accessibilityLabelText = accessibilityLabel.map { Text($0) } ?? Text(title)
        self.role = role ?? (prominence == .destructive ? .destructive : nil)
        self.prominence = prominence
        self.tint = tint
        self.completionLockDuration = max(completionLockDuration, 0.0)
        self.isEnabled = isEnabled
        self.action = action
    }

    public init(
        actionID: ActionID,
        verbatimTitle: String,
        systemImage: String? = nil,
        verbatimAccessibilityLabel: String? = nil,
        role: ButtonRole? = nil,
        prominence: VelaActionProminence = .standard,
        tint: Color? = nil,
        completionLockDuration: TimeInterval = GestureLockPolicy<ActionID>.defaultCompletionLockDuration,
        isEnabled: Bool = true,
        action: @escaping @MainActor () -> Void
    ) {
        self.actionID = actionID
        self.title = Text(verbatim: verbatimTitle)
        self.systemImage = systemImage
        self.accessibilityLabelText = verbatimAccessibilityLabel.map { Text(verbatim: $0) }
            ?? Text(verbatim: verbatimTitle)
        self.role = role ?? (prominence == .destructive ? .destructive : nil)
        self.prominence = prominence
        self.tint = tint
        self.completionLockDuration = max(completionLockDuration, 0.0)
        self.isEnabled = isEnabled
        self.action = action
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let effectiveTint = tint ?? palette.brandAccent

        Button(role: role, action: handleTrigger) {
            buttonLabel
        }
        .buttonStyle(
            GestureTrackingButtonStyle(
                prominence: prominence,
                resolvedTint: effectiveTint,
                palette: palette,
                contrast: colorSchemeContrast,
                reduceTransparency: reduceTransparency,
                isInteractionLocked: isInteractionLocked,
                reduceMotion: reduceMotion,
                onPressedChanged: handlePressedChanged
            )
        )
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(
            isInteractionLocked
                ? Text(
                    "Action momentarily unavailable while status updates.",
                    bundle: Bundle.module,
                    comment: "VoiceOver accessibility hint when a button is temporarily gesture-locked after a state change."
                )
                : Text(verbatim: "")
        )
        .accessibilityShowsLargeContentViewer {
            largeContentPreview
        }
        .onChange(of: actionID) { oldID, newID in
            handleActionIDChange(from: oldID, to: newID)
        }
        .onDisappear {
            unlockTask?.cancel()
            unlockTask = nil
            policy.cancelPress()
            isInteractionLocked = false
        }
    }

    @ViewBuilder
    private var buttonLabel: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
                    .fontWeight(.semibold)
                    .accessibilityHidden(true)
            }
            title
                .font(.subheadline.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var largeContentPreview: some View {
        if let systemImage {
            Label {
                title
            } icon: {
                Image(systemName: systemImage)
            }
        } else {
            title
        }
    }

    private func handlePressedChanged(_ isPressed: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if isPressed {
            policy.beginPress(actionID: actionID, at: now)
        } else {
            policy.endPress(at: now)
        }
    }

    private func handleActionIDChange(from oldID: ActionID, to newID: ActionID) {
        guard oldID != newID else { return }

        let now = ProcessInfo.processInfo.systemUptime
        policy.actionDidChange(
            from: oldID,
            to: newID,
            at: now,
            overrideLockDuration: completionLockDuration
        )

        unlockTask?.cancel()
        let remaining = policy.remainingLockDuration(at: now)
        guard remaining > 0 else {
            isInteractionLocked = false
            return
        }

        isInteractionLocked = true
        unlockTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            let wakeTime = ProcessInfo.processInfo.systemUptime
            policy.clearExpiredLock(at: wakeTime)
            isInteractionLocked = policy.isLocked(at: wakeTime)
        }
    }

    private func handleTrigger() {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        policy.clearExpiredLock(at: now)
        isInteractionLocked = policy.isLocked(at: now)
        guard policy.shouldCommitAction(currentActionID: actionID, at: now) else {
            return
        }
        action()
    }
}

private struct GestureTrackingButtonStyle: ButtonStyle {
    let prominence: VelaActionProminence
    let resolvedTint: Color
    let palette: VelaPalette
    let contrast: ColorSchemeContrast
    let reduceTransparency: Bool
    let isInteractionLocked: Bool
    let reduceMotion: Bool
    let onPressedChanged: @MainActor (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        GestureTrackingButtonBody(
            configuration: configuration,
            prominence: prominence,
            resolvedTint: resolvedTint,
            palette: palette,
            contrast: contrast,
            reduceTransparency: reduceTransparency,
            isInteractionLocked: isInteractionLocked,
            reduceMotion: reduceMotion,
            onPressedChanged: onPressedChanged
        )
    }
}

private struct GestureTrackingButtonBody: View {
    @ScaledMetric(relativeTo: .subheadline) private var compactHorizontalPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var prominentHorizontalPadding: CGFloat = 18
    @ScaledMetric(relativeTo: .subheadline) private var compactVerticalPadding: CGFloat = 6
    @ScaledMetric(relativeTo: .subheadline) private var prominentVerticalPadding: CGFloat = 10

    let configuration: ButtonStyleConfiguration
    let prominence: VelaActionProminence
    let resolvedTint: Color
    let palette: VelaPalette
    let contrast: ColorSchemeContrast
    let reduceTransparency: Bool
    let isInteractionLocked: Bool
    let reduceMotion: Bool
    let onPressedChanged: @MainActor (Bool) -> Void

    var body: some View {
        let shape = Capsule(style: .continuous)
        let usesProminentGlass = prominence == .prominent && !reduceTransparency

        configuration.label
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minWidth: visualMinWidth, minHeight: visualMinHeight)
            .background(usesProminentGlass ? Color.clear : backgroundColor, in: shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: borderWidth)
            }
            .glassEffect(
                usesProminentGlass ? .regular.tint(resolvedTint).interactive() : .identity,
                in: shape
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(effectiveOpacity)
            .scaleEffect(effectiveScale)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isInteractionLocked)
            .onChange(of: configuration.isPressed) { _, newValue in
                onPressedChanged(newValue)
            }
    }

    private var horizontalPadding: CGFloat {
        switch prominence {
        case .prominent: prominentHorizontalPadding
        case .standard, .destructive: compactHorizontalPadding
        case .quiet: 10
        }
    }

    private var verticalPadding: CGFloat {
        prominence == .prominent ? prominentVerticalPadding : compactVerticalPadding
    }

    private var visualMinWidth: CGFloat {
        switch prominence {
        case .standard, .destructive: 74
        case .prominent: 88
        case .quiet: 44
        }
    }

    private var visualMinHeight: CGFloat {
        prominence == .prominent ? 44 : 32
    }

    private var foregroundColor: Color {
        switch prominence {
        case .standard, .quiet: resolvedTint
        case .prominent: Color.white
        case .destructive: palette.criticalForeground
        }
    }

    private var backgroundColor: Color {
        switch prominence {
        case .standard: resolvedTint.opacity(palette.isDark ? 0.22 : 0.14)
        case .prominent: resolvedTint
        case .quiet: Color.clear
        case .destructive: palette.criticalSurfaceTint
        }
    }

    private var borderColor: Color {
        guard contrast == .increased else { return .clear }
        switch prominence {
        case .standard, .quiet: return resolvedTint
        case .prominent: return palette.primaryForeground
        case .destructive: return palette.criticalForeground
        }
    }

    private var borderWidth: CGFloat {
        contrast == .increased ? 1.0 : 0.0
    }

    private var effectiveOpacity: Double {
        if isInteractionLocked { return 0.55 }
        return configuration.isPressed ? 0.82 : 1.0
    }

    private var effectiveScale: CGFloat {
        if reduceMotion || isInteractionLocked { return 1.0 }
        return configuration.isPressed ? 0.96 : 1.0
    }
}
