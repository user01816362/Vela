import Foundation
import LocalAuthentication
import Observation
import SwiftUI
import VelaDesignSystem

/// Opt-in privacy lock controller guarding Vela behind Face ID, Touch ID, Optic ID,
/// or the device passcode via `LocalAuthentication`.
@MainActor
@Observable
public final class AppBiometricLockController {
    public static let appLockEnabledDefaultsKey = "vela.privacy.appLockEnabled"

    private let userDefaults: UserDefaults
    private var isAuthenticating: Bool = false

    public var isAppLockEnabled: Bool {
        didSet {
            userDefaults.set(isAppLockEnabled, forKey: Self.appLockEnabledDefaultsKey)
            if !isAppLockEnabled {
                isLocked = false
                lastErrorMessage = nil
            }
        }
    }

    public private(set) var isLocked: Bool
    public private(set) var lastErrorMessage: String?
    public private(set) var biometryDescription: String
    public private(set) var biometrySymbolName: String

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let enabled = userDefaults.bool(forKey: Self.appLockEnabledDefaultsKey)
        self.isAppLockEnabled = enabled
        self.isLocked = enabled
        self.lastErrorMessage = nil

        let metadata = Self.inspectAuthenticationAvailability()
        self.biometryDescription = metadata.description
        self.biometrySymbolName = metadata.symbolName
    }

    /// Returns `true` when biometrics or a device passcode is configured and available.
    @discardableResult
    public func canEnableAppLock() -> Bool {
        let metadata = Self.inspectAuthenticationAvailability()
        biometryDescription = metadata.description
        biometrySymbolName = metadata.symbolName
        return metadata.canEvaluate
    }

    /// Locks Vela immediately when the user has opted into App Lock.
    public func lockIfEnabled() {
        guard isAppLockEnabled else { return }
        isLocked = true
        lastErrorMessage = nil
    }

    private struct AuthenticationOutcome: Sendable {
        let succeeded: Bool
        let biometryDescription: String
        let biometrySymbolName: String
        let errorMessage: String?
    }

    /// Prompts the OS biometric or passcode sheet honestly and unlocks only on verified success.
    @discardableResult
    public func unlock() async -> Bool {
        guard isLocked else { return true }
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        lastErrorMessage = nil
        defer { isAuthenticating = false }

        let reason = String(
            localized: "Unlock Vela to access your library, signing identities, and app data.",
            comment: "System biometric authentication prompt reason for unlocking Vela."
        )
        let outcome = await Self.evaluateDeviceOwnerAuthentication(reason: reason)
        biometryDescription = outcome.biometryDescription
        biometrySymbolName = outcome.biometrySymbolName
        if outcome.succeeded {
            isLocked = false
            lastErrorMessage = nil
        } else {
            lastErrorMessage = outcome.errorMessage
        }
        return outcome.succeeded
    }

    private nonisolated static func evaluateDeviceOwnerAuthentication(reason: String) async -> AuthenticationOutcome {
        let context = LAContext()
        var policyError: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError)
        let metadata = describeContext(context, canEvaluate: canEvaluate)

        guard canEvaluate else {
            let fallback = String(
                localized: "Device authentication is unavailable. Set up Face ID, Touch ID, or a passcode in Settings.",
                comment: "Error shown when LocalAuthentication cannot evaluate device owner authentication."
            )
            return AuthenticationOutcome(
                succeeded: false,
                biometryDescription: metadata.description,
                biometrySymbolName: metadata.symbolName,
                errorMessage: policyError?.localizedDescription ?? fallback
            )
        }

        do {
            let authenticated = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return AuthenticationOutcome(
                succeeded: authenticated,
                biometryDescription: metadata.description,
                biometrySymbolName: metadata.symbolName,
                errorMessage: nil
            )
        } catch let error as LAError {
            let message: String
            if error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
                message = String(
                    localized: "Authentication was cancelled. Tap Unlock to try again.",
                    comment: "Message shown on the lock screen when user cancels Face ID or passcode."
                )
            } else {
                message = error.localizedDescription
            }
            return AuthenticationOutcome(
                succeeded: false,
                biometryDescription: metadata.description,
                biometrySymbolName: metadata.symbolName,
                errorMessage: message
            )
        } catch {
            return AuthenticationOutcome(
                succeeded: false,
                biometryDescription: metadata.description,
                biometrySymbolName: metadata.symbolName,
                errorMessage: error.localizedDescription
            )
        }
    }

    private nonisolated static func inspectAuthenticationAvailability() -> (canEvaluate: Bool, description: String, symbolName: String) {
        let context = LAContext()
        var error: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        let described = describeContext(context, canEvaluate: canEvaluate)
        return (canEvaluate, described.description, described.symbolName)
    }

    private nonisolated static func describeContext(
        _ context: LAContext,
        canEvaluate: Bool
    ) -> (description: String, symbolName: String) {
        let biometricsReady = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        if biometricsReady {
            switch context.biometryType {
            case .faceID:
                return (
                    String(localized: "Face ID", comment: "Authentication method name for Face ID."),
                    "faceid"
                )
            case .touchID:
                return (
                    String(localized: "Touch ID", comment: "Authentication method name for Touch ID."),
                    "touchid"
                )
            case .opticID:
                return (
                    String(localized: "Optic ID", comment: "Authentication method name for Optic ID."),
                    "opticid"
                )
            case .none:
                break
            @unknown default:
                break
            }
        }
        if canEvaluate {
            return (
                String(localized: "Device Passcode", comment: "Fallback authentication method name when biometrics are unavailable."),
                "lock.fill"
            )
        }
        return (
            String(localized: "Passcode Not Set", comment: "Status label when no biometric or passcode lock is configured on the device."),
            "lock.slash"
        )
    }
}

/// Full-screen opaque privacy overlay matching Vela's neutral palette and `.oledBlack`
/// so zero library names, icons, or sensitive app previews leak while locked.
public struct AppLockOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var isUnlocking: Bool = false

    public let controller: AppBiometricLockController

    public init(controller: AppBiometricLockController) {
        self.controller = controller
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        ZStack {
            palette.canvasBackground
                .ignoresSafeArea()

            ViewThatFits(in: .vertical) {
                lockCard(palette: palette)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)

                ScrollView {
                    lockCard(palette: palette)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 32)
                }
            }
        }
        .accessibilityAddTraits(.isModal)
    }

    private func lockCard(palette: VelaPalette) -> some View {
        VelaGroupedCard {
            VStack(spacing: 16) {
                Image(systemName: "lock.shield.fill")
                    .font(.largeTitle)
                    .foregroundStyle(palette.primaryForeground)
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text("Vela is Locked", comment: "Title shown on the biometric privacy lock overlay.")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.primaryForeground)
                        .multilineTextAlignment(.center)

                    Text(
                        "Authenticate with \(controller.biometryDescription) to view your library, signing identities, and app data.",
                        comment: "Subtitle on the biometric lock overlay. Value is Face ID, Touch ID, Optic ID, or Device Passcode."
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryForeground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if let errorMessage = controller.lastErrorMessage {
                    VelaStatusBanner(
                        verbatim: errorMessage,
                        systemImage: "exclamationmark.triangle",
                        tone: .attention
                    )
                }

                Button {
                    Task {
                        guard !isUnlocking else { return }
                        isUnlocking = true
                        defer { isUnlocking = false }
                        _ = await controller.unlock()
                    }
                } label: {
                    Label {
                        Text("Unlock", comment: "Primary button to authenticate and unlock Vela.")
                    } icon: {
                        Image(systemName: controller.biometrySymbolName)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isUnlocking)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 380)
    }
}
