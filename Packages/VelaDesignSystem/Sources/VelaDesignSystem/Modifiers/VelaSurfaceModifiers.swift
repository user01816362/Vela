import Accessibility
import Foundation
import SwiftUI

public extension View {
    /// Applies the user's `VelaAppearanceMode` (`.system`, `.light`, `.dark`, or `.oledBlack`)
    /// consistently across the view hierarchy, sheets, popovers, and inspectors.
    func velaAppearance(_ mode: VelaAppearanceMode) -> some View {
        self
            .preferredColorScheme(mode.colorScheme)
            .environment(\.velaAppearanceMode, mode)
    }

    /// Animates value changes while automatically replacing continuous motion with
    /// `reduced` (default `nil` for immediate transition) when Reduce Motion is active.
    func velaAdaptiveAnimation<V: Equatable>(
        _ value: V,
        standard: Animation = .easeInOut(duration: 0.2),
        reduced: Animation? = nil
    ) -> some View {
        modifier(
            VelaAdaptiveAnimationModifier(
                value: value,
                standard: standard,
                reduced: reduced
            )
        )
    }

    /// Announces a VoiceOver message once whenever `value` transitions to a new
    /// distinct value, isolated inside a dedicated `ViewModifier` so the parent
    /// view does not over-invalidate.
    func velaAnnounceOnChange<V: Equatable>(
        of value: V,
        message: @escaping @MainActor (V) -> String?
    ) -> some View {
        modifier(
            VelaAccessibilityAnnouncementModifier(
                value: value,
                message: message
            )
        )
    }

    /// Emits a native `.success` haptic feedback strictly on verified user-initiated
    /// result transitions.
    func velaSuccessFeedback<T: Equatable>(trigger: T) -> some View {
        sensoryFeedback(.success, trigger: trigger)
    }

    /// Configures iOS 27 navigation-bar scroll minimization and safe-area adjustment.
    @ViewBuilder
    func velaNavigationBarMinimization(
        _ behavior: ToolbarMinimizationBehavior = .automatic,
        safeAreaAdjustment: ToolbarMinimizationSafeAreaAdjustment = .automatic
    ) -> some View {
        #if os(iOS)
        self
            .toolbarMinimizationBehavior(behavior, for: .navigationBar)
            .toolbarMinimizationSafeAreaAdjustment(safeAreaAdjustment, for: .navigationBar)
        #else
        self
        #endif
    }

    /// Applies Apple iOS 27 soft scroll-edge fade under floating navigation and tab chrome.
    func velaScrollEdgeFade() -> some View {
        scrollEdgeEffectStyle(.soft, for: .all)
    }

    /// Marks a scrollable container (`ScrollView` + `LazyVStack`/`LazyVGrid`) so
    /// child row `.swipeActions(...)` modifiers coordinate natively on iOS 27.
    func velaSwipeableListContainer() -> some View {
        swipeActionsContainer()
    }

    /// Wraps a section in Vela's elevated iOS 27 grouped card styling.
    func velaGroupedSurface(
        cornerRadius: CGFloat = 20,
        padding: CGFloat = 16
    ) -> some View {
        VelaGroupedCard(cornerRadius: cornerRadius, padding: padding) {
            self
        }
    }
}

private struct VelaAdaptiveAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let value: V
    let standard: Animation
    let reduced: Animation?

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? reduced : standard, value: value)
    }
}

private struct VelaAccessibilityAnnouncementModifier<V: Equatable>: ViewModifier {
    let value: V
    let message: @MainActor (V) -> String?

    func body(content: Content) -> some View {
        content.onChange(of: value) { oldValue, newValue in
            guard oldValue != newValue else { return }
            guard let announcement = message(newValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !announcement.isEmpty
            else {
                return
            }
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}
