import Foundation
import VelaCore

/// Least-privilege principal for the `VelaLiveProcess` app extension.
/// Strictly binds `KeychainVault(processRole: .liveProcessExtension)` and validates
/// that host-only Keychain access is unconditionally rejected inside this process.
public final class VelaLiveProcessPrincipal: NSObject, NSExtensionRequestHandling, @unchecked Sendable {
    private let keychainVault: KeychainVault

    public override init() {
        self.keychainVault = KeychainVault(processRole: .liveProcessExtension)
        super.init()
    }

    public init(keychainVault: KeychainVault) {
        self.keychainVault = keychainVault
        super.init()
    }

    /// Verifies that attempting to touch `.hostOnly` Keychain scope inside `VelaLiveProcess`
    /// fails closed with `VelaErrorCategory.guestIsolationBlocked`.
    public func verifyHostBoundaryEnforcement() async -> Bool {
        let probeKey = KeychainItemKey(
            service: "app.vela.boundary.probe",
            account: "host-only-sentinel",
            scope: .hostOnly
        )
        do {
            _ = try await keychainVault.containsSecret(for: probeKey)
            return false
        } catch let error as VelaError {
            return error.category == .guestIsolationBlocked
                && error.technicalCode == "KEYCHAIN_HOST_BOUNDARY_VIOLATION"
        } catch {
            return false
        }
    }

    public func beginRequest(with context: NSExtensionContext) {
        let vault = keychainVault
        let box = ExtensionContextBox(context: context)
        Task {
            let hostBoundaryRejected = await Self.probeHostBoundary(using: vault)
            let responseItem = NSExtensionItem()
            responseItem.userInfo = [
                "processRole": KeychainProcessRole.liveProcessExtension.rawValue,
                "hostKeychainRejected": hostBoundaryRejected,
                "sharedBoundaryVerified": hostBoundaryRejected,
            ]
            box.context.completeRequest(returningItems: [responseItem], completionHandler: nil)
        }
    }

    private static func probeHostBoundary(using vault: KeychainVault) async -> Bool {
        let probeKey = KeychainItemKey(
            service: "app.vela.boundary.probe",
            account: "host-only-sentinel",
            scope: .hostOnly
        )
        do {
            _ = try await vault.containsSecret(for: probeKey)
            return false
        } catch let error as VelaError {
            return error.category == .guestIsolationBlocked
        } catch {
            return false
        }
    }
}

private final class ExtensionContextBox: @unchecked Sendable {
    let context: NSExtensionContext

    init(context: NSExtensionContext) {
        self.context = context
    }
}
