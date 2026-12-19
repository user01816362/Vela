import Foundation
import SwiftUI
import Testing
import VelaDesignSystem

@Suite("ArtworkTintResolver WCAG Contrast")
struct ArtworkTintResolverTests {
    private let resolver = ArtworkTintResolver()

    @Test("Black vs white achieves exact 21:1 WCAG contrast ratio")
    func blackAndWhiteContrast() {
        let black = VelaRGBColor(red: 0, green: 0, blue: 0)
        let white = VelaRGBColor(red: 1, green: 1, blue: 1)

        #expect(abs(black.relativeLuminance - 0.0) < 0.0001)
        #expect(abs(white.relativeLuminance - 1.0) < 0.0001)
        #expect(abs(ArtworkTintResolver.contrastRatio(black, white) - 21.0) < 0.001)
        #expect(abs(ArtworkTintResolver.contrastRatio(white, white) - 1.0) < 0.001)
    }

    @Test("Hex parser supports #RGB, #RRGGBB, #RRGGBBAA, and rejects invalid inputs")
    func hexParsing() {
        let shortWhite = VelaRGBColor(hex: "#FFF")
        #expect(shortWhite == VelaRGBColor(red: 1, green: 1, blue: 1))

        let deepTeal = VelaRGBColor(hex: "0F6259")
        #expect(deepTeal?.hexString == "#0F6259")

        let withAlpha = VelaRGBColor(hex: " #0F6259CC ")
        #expect(withAlpha?.hexString == "#0F6259")

        #expect(VelaRGBColor(hex: "") == nil)
        #expect(VelaRGBColor(hex: "#12345") == nil)
        #expect(VelaRGBColor(hex: "#GGGGGG") == nil)
        #expect(VelaRGBColor(hex: "#0F6259ZZ") == nil)
    }

    @Test("Low-contrast icon colors fall back to semantic neutral foreground in Light appearance")
    func lightModeLowContrastFallsBack() {
        let brightYellow = VelaRGBColor(hex: "#FFEE55")
        let paleGray = VelaRGBColor(hex: "#D8D8DC")

        let yellowResolved = resolver.resolve(artworkColor: brightYellow, colorScheme: .light)
        #expect(yellowResolved.usedFallback)
        #expect(yellowResolved.resolvedRGB == nil)
        #expect(yellowResolved.color == Color.primary)
        #expect(!yellowResolved.wasAdjusted)

        let grayResolved = resolver.resolve(artworkColor: paleGray, colorScheme: .light)
        #expect(grayResolved.usedFallback)
        #expect(grayResolved.resolvedRGB == nil)

        let nilResolved = resolver.resolve(hex: nil, colorScheme: .light)
        #expect(nilResolved.usedFallback)
        #expect(nilResolved.resolvedRGB == nil)
    }

    @Test("Low-contrast icon colors fall back to semantic neutral foreground in Dark appearance")
    func darkModeLowContrastFallsBack() {
        let darkNavy = VelaRGBColor(hex: "#121C38")
        let darkCharcoal = VelaRGBColor(hex: "#242428")

        let navyResolved = resolver.resolve(artworkColor: darkNavy, colorScheme: .dark)
        #expect(navyResolved.usedFallback)
        #expect(navyResolved.resolvedRGB == nil)
        #expect(navyResolved.color == Color.primary)

        let charcoalResolved = resolver.resolve(artworkColor: darkCharcoal, colorScheme: .dark)
        #expect(charcoalResolved.usedFallback)
        #expect(charcoalResolved.resolvedRGB == nil)
    }

    @Test("High-contrast icon colors resolve directly without fallback")
    func highContrastArtworkPasses() {
        let deepForest = VelaRGBColor(hex: "#0F5E38")
        let warmAmber = VelaRGBColor(hex: "#F5B942")

        let lightResult = resolver.resolve(artworkColor: deepForest, colorScheme: .light)
        #expect(!lightResult.usedFallback)
        #expect(!lightResult.wasAdjusted)
        #expect(lightResult.resolvedRGB == deepForest)
        #expect(lightResult.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)

        let darkResult = resolver.resolve(artworkColor: warmAmber, colorScheme: .dark)
        #expect(!darkResult.usedFallback)
        #expect(!darkResult.wasAdjusted)
        #expect(darkResult.resolvedRGB == warmAmber)
        #expect(darkResult.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)
    }

    @Test("Increased Contrast enforces stricter 7:1 threshold")
    func increasedContrastThreshold() {
        // #2E7D32 has ~5.1:1 contrast against white: passes AA (4.5), fails AAA (7.0).
        let mediumGreen = VelaRGBColor(hex: "#2E7D32")

        let standard = resolver.resolve(
            artworkColor: mediumGreen,
            colorScheme: .light,
            contrast: .standard
        )
        #expect(!standard.usedFallback)
        #expect(standard.contrastRatio >= 4.5)
        #expect(standard.contrastRatio < 7.0)

        let increased = resolver.resolve(
            artworkColor: mediumGreen,
            colorScheme: .light,
            contrast: .increased
        )
        #expect(increased.usedFallback)
        #expect(increased.resolvedRGB == nil)
    }

    @Test("Adapted tint lifts saturated dark-icon color for Dark mode but rejects low-chroma gray")
    func adaptedTintBehavior() {
        let richForest = VelaRGBColor(hex: "#1E6B3A")
        let adapted = resolver.resolveAdapted(artworkColor: richForest, colorScheme: .dark)
        #expect(!adapted.usedFallback)
        #expect(adapted.wasAdjusted)
        #expect(adapted.contrastRatio >= ArtworkTintResolver.standardMinimumContrast)

        let dullGray = VelaRGBColor(hex: "#323236")
        let grayAdapted = resolver.resolveAdapted(artworkColor: dullGray, colorScheme: .dark)
        #expect(grayAdapted.usedFallback)
        #expect(grayAdapted.resolvedRGB == nil)
    }
}

@Suite("VelaAppearanceMode & VelaProgressState")
struct AppearanceAndProgressTests {
    @Test("VelaAppearanceMode maps cleanly to SwiftUI ColorScheme and round-trips via Codable")
    func appearanceModeMappingAndCoding() throws {
        #expect(VelaAppearanceMode.allCases == [.system, .light, .dark, .oledBlack])
        #expect(VelaAppearanceMode.system.colorScheme == nil)
        #expect(VelaAppearanceMode.light.colorScheme == .light)
        #expect(VelaAppearanceMode.dark.colorScheme == .dark)
        #expect(VelaAppearanceMode.oledBlack.colorScheme == .dark)
        #expect(VelaAppearanceMode.oledBlack.isOLEDBlack)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in VelaAppearanceMode.allCases {
            let encoded = try encoder.encode(mode)
            let decoded = try decoder.decode(VelaAppearanceMode.self, from: encoded)
            #expect(decoded == mode)
            #expect(!mode.symbolName.isEmpty)
        }
    }

    @Test("VelaPalette resolves cleanly across Light, Dark, Increased Contrast, and Reduce Transparency")
    func paletteResolution() {
        let lightStandard = VelaPalette.resolved(for: .light, contrast: .standard, reduceTransparency: false)
        let darkStandard = VelaPalette.resolved(for: .dark, contrast: .standard, reduceTransparency: false)
        let darkIncreased = VelaPalette.resolved(for: .dark, contrast: .increased, reduceTransparency: true)

        #expect(lightStandard != darkStandard)
        #expect(darkStandard != darkIncreased)
        #expect(lightStandard.borderLineWidth(for: .standard) < lightStandard.borderLineWidth(for: .increased))
        #expect(lightStandard.brandAccent == lightStandard.neutralAccent)
        #expect(darkStandard.brandAccent == darkStandard.neutralAccent)
        #expect(lightStandard.brandAccent != darkStandard.brandAccent)
        #expect(lightStandard.cardBorderColor(for: .standard) == .clear)
        #expect(darkStandard.cardBorderColor(for: .standard) != .clear)
        #expect(lightStandard.cardBorderColor(for: .increased) == lightStandard.highContrastBorder)
        #expect(darkStandard.cardBorderColor(for: .increased) == darkStandard.highContrastBorder)
    }

    @Test("Vela Sapphire brand accent tokens meet WCAG AA/AAA contrast requirements")
    func brandAccentWCAGContrast() {
        let lightRatio = VelaPalette.brandAccentLightRGB.contrastRatio(against: ArtworkTintResolver.standardLightSurface)
        let lightIncreasedRatio = VelaPalette.brandAccentLightIncreasedRGB.contrastRatio(against: ArtworkTintResolver.standardLightSurface)
        let darkOLEDContrast = VelaPalette.brandAccentDarkRGB.contrastRatio(against: VelaPalette.oledCanvasRGB)
        let darkSurfaceContrast = VelaPalette.brandAccentDarkRGB.contrastRatio(against: ArtworkTintResolver.standardDarkSurface)
        let darkIncreasedContrast = VelaPalette.brandAccentDarkIncreasedRGB.contrastRatio(against: ArtworkTintResolver.standardDarkSurface)

        #expect(lightRatio >= ArtworkTintResolver.standardMinimumContrast)
        #expect(lightIncreasedRatio >= ArtworkTintResolver.increasedMinimumContrast)
        #expect(darkOLEDContrast >= 6.5)
        #expect(darkSurfaceContrast >= ArtworkTintResolver.standardMinimumContrast)
        #expect(darkIncreasedContrast >= ArtworkTintResolver.increasedMinimumContrast)
    }

    @Test("VelaAppIconSize preserves Apple-proportioned base points across presets")
    func appIconSizePresets() {
        #expect(VelaAppIconSize.compact.basePoints == 36)
        #expect(VelaAppIconSize.row.basePoints == 56)
        #expect(VelaAppIconSize.card.basePoints == 64)
        #expect(VelaAppIconSize.header.basePoints == 100)
        #expect(VelaAppIconSize.custom(12).basePoints == 20)
        #expect(VelaAppIconSize.custom(84).basePoints == 84)
    }

    @Test("VelaProgressState never invents a percentage when totalBytes is unknown or zero")
    func honestTransferProgress() {
        let unknownTotal = VelaProgressState.transfer(receivedBytes: 12_500_000, totalBytes: nil)
        #expect(unknownTotal == .indeterminate(receivedBytes: 12_500_000))
        #expect(unknownTotal.clampedFraction == nil)
        #expect(!unknownTotal.hasKnownPercentage)

        let zeroTotal = VelaProgressState.transfer(receivedBytes: 512, totalBytes: 0)
        #expect(zeroTotal == .indeterminate(receivedBytes: 512))
        #expect(zeroTotal.clampedFraction == nil)

        let knownTotal = VelaProgressState.transfer(receivedBytes: 25, totalBytes: 100)
        #expect(knownTotal.hasKnownPercentage)
        #expect(knownTotal.clampedFraction == 0.25)

        let overDelivered = VelaProgressState.transfer(receivedBytes: 200, totalBytes: 100)
        #expect(overDelivered.clampedFraction == 1.0)
    }
}

@Suite("GestureLockPolicy Zeus-Audit Completion Lock")
struct GestureLockPolicyTests {
    private enum Action: String, Hashable, Sendable {
        case cancel
        case stop
        case open
        case refresh
    }

    @Test("Normal uninterrupted tap commits immediately")
    func normalTapCommits() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.beginPress(actionID: .open, at: 10.0)
        policy.endPress(at: 10.08)

        let committed = policy.shouldCommitAction(currentActionID: .open, at: 10.09)
        #expect(committed)
    }

    @Test("Finger pressing Cancel cannot accidentally activate Open when job completes mid-press")
    func midPressTransitionBlocksOpen() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.beginPress(actionID: .cancel, at: 10.0)
        policy.actionDidChange(from: .cancel, to: .open, at: 10.10)
        policy.endPress(at: 10.14)

        #expect(policy.isLocked(at: 10.15))
        let committed = policy.shouldCommitAction(currentActionID: .open, at: 10.15)
        #expect(!committed)
    }

    @Test("Mid-press transition stays blocked even with zero lock duration or long hold past deadline")
    func midPressHeldPastLockWindowStillBlocks() {
        var zeroLock = GestureLockPolicy<Action>(completionLockDuration: 0.0)
        zeroLock.beginPress(actionID: .stop, at: 1.0)
        zeroLock.actionDidChange(from: .stop, to: .open, at: 1.05)
        zeroLock.endPress(at: 1.10)
        let zeroCommitted = zeroLock.shouldCommitAction(currentActionID: .open, at: 1.11)
        #expect(!zeroCommitted)

        var timedLock = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        timedLock.beginPress(actionID: .cancel, at: 5.0)
        timedLock.actionDidChange(from: .cancel, to: .open, at: 5.1)
        // Finger stays held down past the 5.75s lock window and lifts at 7.0s.
        timedLock.endPress(at: 7.0)
        #expect(!timedLock.isLocked(at: 7.01))
        let timedCommitted = timedLock.shouldCommitAction(currentActionID: .open, at: 7.01)
        #expect(!timedCommitted)
    }

    @Test("Tap starting during the post-completion lock window is blocked even if held until expiry")
    func tapDuringLockWindowBlocked() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.actionDidChange(from: .stop, to: .open, at: 20.0)

        // User's finger lands 150ms after button morphed (inside human reaction time).
        policy.beginPress(actionID: .open, at: 20.15)
        policy.endPress(at: 20.80)
        let blockedCommit = policy.shouldCommitAction(currentActionID: .open, at: 20.81)
        #expect(!blockedCommit)

        // A fresh deliberate tap after the guard window commits normally.
        policy.beginPress(actionID: .open, at: 20.90)
        policy.endPress(at: 20.98)
        let allowedCommit = policy.shouldCommitAction(currentActionID: .open, at: 20.99)
        #expect(allowedCommit)
    }

    @Test("Direct VoiceOver or keyboard activation respects the post-transition guard window")
    func directActivationRespectsGuardWindow() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.actionDidChange(from: .cancel, to: .open, at: 30.0)

        let earlyCommit = policy.shouldCommitAction(currentActionID: .open, at: 30.25)
        #expect(!earlyCommit)
        #expect(policy.remainingLockDuration(at: 30.25) > 0.39)

        policy.clearExpiredLock(at: 30.65)
        #expect(!policy.isLocked(at: 30.65))
        let lateCommit = policy.shouldCommitAction(currentActionID: .open, at: 30.65)
        #expect(lateCommit)
    }

    @Test("Metadata refresh preserving the same actionID does not lock or invalidate active press")
    func sameActionIDUpdateIsNoOp() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.beginPress(actionID: .refresh, at: 40.0)
        policy.actionDidChange(from: .refresh, to: .refresh, at: 40.05)
        policy.endPress(at: 40.10)

        #expect(!policy.isLocked(at: 40.11))
        let committed = policy.shouldCommitAction(currentActionID: .refresh, at: 40.11)
        #expect(committed)
    }

    @Test("Cancelled press clears active press state without locking")
    func cancelPressResetsState() {
        var policy = GestureLockPolicy<Action>(completionLockDuration: 0.65)
        policy.beginPress(actionID: .cancel, at: 50.0)
        #expect(policy.isPressed)
        #expect(policy.activePressActionID == .cancel)

        policy.cancelPress()
        #expect(!policy.isPressed)
        #expect(policy.activePressActionID == nil)
        #expect(!policy.isLocked(at: 50.01))
    }
}
