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
/// Prevents the Zeus-audit mid-gesture race where a finger pressing **Cancel** or
/// **Stop** accidentally triggers a newly substituted **Open** or **Run** action
/// when a job finishes mid-tap. Maintains a single stable `Button` identity so
/// VoiceOver focus survives state transitions, enforces a 44x44pt minimum hit
/// target, and supports Large Content Viewer at accessibility text sizes.
public struct GestureLockedActionButton<ActionID: Hashable & Sendable>: View {
    @Environment(\.colorScheme) private var colorScheme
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
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )
        let effectiveTint = tint ?? palette.neutralAccent

        Button(role: role, action: handleTrigger) {
            buttonLabel
        }
        .buttonStyle(
            GestureTrackingButtonStyle(
                prominence: prominence,
                resolvedTint: effectiveTint,
                palette: palette,
                colorScheme: colorScheme,
                contrast: colorSchemeContrast,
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
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.medium)
                    .accessibilityHidden(true)
            }
            title
                .font(.subheadline.weight(.semibold))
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
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let isInteractionLocked: Bool
    let reduceMotion: Bool
    let onPressedChanged: @MainActor (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        GestureTrackingButtonBody(
            configuration: configuration,
            prominence: prominence,
            resolvedTint: resolvedTint,
            palette: palette,
            colorScheme: colorScheme,
            contrast: contrast,
            isInteractionLocked: isInteractionLocked,
            reduceMotion: reduceMotion,
            onPressedChanged: onPressedChanged
        )
    }
}

private struct GestureTrackingButtonBody: View {
    @ScaledMetric(relativeTo: .subheadline) private var horizontalPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var verticalPadding: CGFloat = 8

    let configuration: ButtonStyleConfiguration
    let prominence: VelaActionProminence
    let resolvedTint: Color
    let palette: VelaPalette
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let isInteractionLocked: Bool
    let reduceMotion: Bool
    let onPressedChanged: @MainActor (Bool) -> Void

    var body: some View {
        let shape = Capsule(style: .continuous)

        configuration.label
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, prominence == .quiet ? 10 : horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minWidth: 44, minHeight: 44)
            .background(backgroundColor, in: shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: borderWidth)
            }
            .contentShape(shape)
            .opacity(effectiveOpacity)
            .scaleEffect(effectiveScale)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.14),
                value: configuration.isPressed
            )
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.16),
                value: isInteractionLocked
            )
            .onChange(of: configuration.isPressed) { _, newValue in
                onPressedChanged(newValue)
            }
    }

    private var foregroundColor: Color {
        switch prominence {
        case .standard:
            palette.primaryForeground
        case .prominent:
            colorScheme == .dark ? Color.black : Color.white
        case .quiet:
            resolvedTint
        case .destructive:
            palette.criticalForeground
        }
    }

    private var backgroundColor: Color {
        switch prominence {
        case .standard:
            palette.controlFill
        case .prominent:
            resolvedTint
        case .quiet:
            Color.clear
        case .destructive:
            palette.criticalSurfaceTint
        }
    }

    private var borderColor: Color {
        switch prominence {
        case .standard:
            palette.borderColor(for: contrast)
        case .prominent:
            contrast == .increased ? palette.primaryForeground : Color.clear
        case .quiet:
            contrast == .increased ? palette.borderColor(for: contrast) : Color.clear
        case .destructive:
            contrast == .increased ? palette.criticalForeground : palette.hairlineSeparator
        }
    }

    private var borderWidth: CGFloat {
        switch prominence {
        case .prominent:
            contrast == .increased ? 1.0 : 0.0
        case .quiet:
            contrast == .increased ? 1.0 : 0.0
        case .standard, .destructive:
            palette.borderLineWidth(for: contrast)
        }
    }

    private var effectiveOpacity: Double {
        if isInteractionLocked {
            return 0.55
        }
        return configuration.isPressed ? 0.76 : 1.0
    }

    private var effectiveScale: CGFloat {
        if reduceMotion || isInteractionLocked {
            return 1.0
        }
        return configuration.isPressed ? 0.97 : 1.0
    }
}
