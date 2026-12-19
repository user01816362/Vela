import SwiftUI
import UniformTypeIdentifiers
import VelaCore
import VelaDesignSystem
#if canImport(UIKit)
import UIKit
#endif

private enum OnboardingStep: Int, CaseIterable, Hashable {
    case welcome = 0, appearance = 1, ready = 2

    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }
}

public struct OnboardingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var currentStep: OnboardingStep = .welcome
    @State private var isAdvancing = true
    @State private var isImportingIPA = false

    public let coordinator: VelaAppCoordinator

    public init(coordinator: VelaAppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme, mode: appearanceMode,
            contrast: contrast, reduceTransparency: reduceTransparency
        )

        ZStack {
            ambientCanvas(palette: palette)

            VStack(spacing: 0) {
                topChrome(palette: palette)
                    .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)

                ScrollView {
                    stepContent(palette: palette)
                        .frame(maxWidth: 540).frame(maxWidth: .infinity)
                        .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 28)
                }
                .scrollIndicators(.hidden)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomCTABar }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: currentStep)
        .fileImporter(isPresented: $isImportingIPA, allowedContentTypes: Self.importableIPATypes) { handleFileImport($0) }
    }

    @ViewBuilder
    private func ambientCanvas(palette: VelaPalette) -> some View {
        ZStack(alignment: .top) {
            palette.canvasBackground.ignoresSafeArea()
            if !reduceTransparency {
                let isDark = (appearanceMode.colorScheme ?? colorScheme) == .dark
                let primaryAlpha = palette.isOLEDBlack ? 0.18 : (isDark ? 0.24 : 0.11)
                let secondaryAlpha = palette.isOLEDBlack ? 0.10 : (isDark ? 0.14 : 0.06)

                RadialGradient(
                    colors: [Color.blue.opacity(primaryAlpha), Color.indigo.opacity(secondaryAlpha), Color.clear],
                    center: .top, startRadius: 12, endRadius: 360
                )
                .frame(height: 420)
                .ignoresSafeArea()
                .backgroundExtensionEffect()
                .allowsHitTesting(false)
            }
        }
    }

    private func topChrome(palette: VelaPalette) -> some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button { goBack() } label: {
                    Image(systemName: "chevron.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 20, minHeight: 20)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
                .opacity(currentStep == .welcome ? 0 : 1)
                .allowsHitTesting(currentStep != .welcome)
                .accessibilityHidden(currentStep == .welcome)
                .accessibilityLabel(Text("Back", comment: "Back button returning to the previous onboarding step."))

                OnboardingProgressBar(currentStep: currentStep.rawValue, totalSteps: OnboardingStep.allCases.count, palette: palette)

                Button { coordinator.router.completeOnboarding() } label: {
                    Text("Skip", comment: "Button in onboarding top bar to skip directly into Vela.")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
        .frame(maxWidth: 540).frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func stepContent(palette: VelaPalette) -> some View {
        Group {
            switch currentStep {
            case .welcome:
                OnboardingWelcomeStepView(palette: palette)
            case .appearance:
                OnboardingAppearanceStepView(coordinator: coordinator, palette: palette)
            case .ready:
                OnboardingQuickStartStepView(
                    palette: palette,
                    onImportIPA: { isImportingIPA = true },
                    onAddSource: {
                        coordinator.router.selectedDestination = .store
                        finishAndRun { coordinator.router.presentSheet(.storeSources) }
                    },
                    onRestoreBackup: {
                        finishAndRun {
                            coordinator.router.open(.settings(section: SettingsSectionKind.backups.rawValue))
                        }
                    }
                )
            }
        }
        .id(currentStep)
        .transition(stepTransition)
    }

    private var bottomCTABar: some View {
        Button { advanceOrComplete() } label: {
            Text(currentStep == .ready
                ? LocalizedStringResource("Start Using Vela", comment: "Final onboarding button entering the main app.")
                : LocalizedStringResource("Continue", comment: "Primary onboarding button advancing to the next step."))
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: 540)
        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .move(edge: isAdvancing ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: isAdvancing ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func advanceOrComplete() {
        guard let nextStep = currentStep.next else { coordinator.router.completeOnboarding(); return }
        isAdvancing = true
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.34)) { currentStep = nextStep }
    }

    private func goBack() {
        guard let previousStep = currentStep.previous else { return }
        isAdvancing = false
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.34)) { currentStep = previousStep }
    }

    private func finishAndRun(_ followUp: @escaping @MainActor () -> Void) {
        coordinator.router.completeOnboarding()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            followUp()
        }
    }

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            coordinator.router.selectedDestination = .library
            finishAndRun { Task { await coordinator.importLocalIPA(from: url) } }
        case .failure(let error):
            coordinator.activity.lastError = VelaError(
                category: .archiveUnsafe, stage: "file_picker",
                userSummary: "Vela could not open the selected file.",
                correctiveAction: "Try selecting the IPA file again from Files.",
                technicalCode: error.localizedDescription, isRetryable: true
            )
        }
    }

    private static var importableIPATypes: [UTType] {
        [UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .zip, .zip]
    }
}

private struct OnboardingProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let currentStep: Int
    let totalSteps: Int
    let palette: VelaPalette

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<totalSteps, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(index <= currentStep ? Color.accentColor : palette.controlFill)
                    .frame(height: 4)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: currentStep)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Step \(currentStep + 1) of \(totalSteps)", comment: "VoiceOver progress readout in onboarding — first variable is current step, second is total steps."))
    }
}

private struct OnboardingWelcomeStepView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var hasAppeared = false

    let palette: VelaPalette

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 16) {
                OnboardingBrandEmblem(colorScheme: colorScheme, contrast: contrast)
                    .opacity(hasAppeared ? 1 : 0).offset(y: entranceOffset)
                    .animation(entranceAnimation(delay: 0.0), value: hasAppeared)

                VStack(spacing: 8) {
                    Text("Welcome to Vela", comment: "Onboarding Step 1 main headline.")
                        .font(.largeTitle.bold()).foregroundStyle(palette.primaryForeground).multilineTextAlignment(.center)
                    Text("Sign, organize, and manage your apps with Apple-native clarity.", comment: "Onboarding Step 1 subtitle below the headline.")
                        .font(.body).foregroundStyle(palette.secondaryForeground).multilineTextAlignment(.center)
                }
                .opacity(hasAppeared ? 1 : 0).offset(y: entranceOffset)
                .animation(entranceAnimation(delay: 0.06), value: hasAppeared)
            }
            .padding(.top, 10)

            VStack(alignment: .leading, spacing: 22) {
                capabilityRow("checkmark.seal.fill", .blue, delay: 0.12,
                    title: LocalizedStringResource("Pure-Swift On-Device Signing", comment: "Onboarding Step 1 feature title for on-device IPA signing."),
                    detail: LocalizedStringResource("Import an IPA, pair your certificate and profile, customize, and export cleanly.", comment: "Onboarding Step 1 feature description for on-device IPA signing."))
                capabilityRow("bag.fill", .indigo, delay: 0.18,
                    title: LocalizedStringResource("Sources & 177-Region Store", comment: "Onboarding Step 1 feature title for AltStore sources and App Store browsing."),
                    detail: LocalizedStringResource("Subscribe to HTTPS AltStore sources, browse App Store regions, and verify downloads.", comment: "Onboarding Step 1 feature description for sources and Store browsing."))
                capabilityRow("lock.shield.fill", .teal, delay: 0.24,
                    title: LocalizedStringResource("Isolated Data & Encrypted Backups", comment: "Onboarding Step 1 feature title for Keychain isolation and encrypted backups."),
                    detail: LocalizedStringResource("Keep signing keys in host-only Keychain, manage guest data sets, and back up safely.", comment: "Onboarding Step 1 feature description for Keychain isolation and backups."))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { hasAppeared = true }
    }

    private func capabilityRow(_ symbol: String, _ tint: Color, delay: Double, title: LocalizedStringResource, detail: LocalizedStringResource) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(palette.isOLEDBlack ? 0.22 : 0.14)) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(palette.primaryForeground).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.subheadline).foregroundStyle(palette.secondaryForeground).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .opacity(hasAppeared ? 1 : 0).offset(y: entranceOffset)
        .animation(entranceAnimation(delay: delay), value: hasAppeared)
    }

    private var entranceOffset: CGFloat { (hasAppeared || reduceMotion) ? 0 : 10 }
    private func entranceAnimation(delay: Double) -> Animation {
        reduceMotion ? .easeOut(duration: 0.22).delay(delay * 0.5) : .snappy(duration: 0.44, extraBounce: 0.04).delay(delay)
    }
}

private struct OnboardingBrandEmblem: View {
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast

    var body: some View {
        let squircle = RoundedRectangle(cornerRadius: 96 * 0.2237, style: .continuous)
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color.blue.opacity(colorScheme == .dark ? 0.34 : 0.20), Color.indigo.opacity(0.12), Color.clear], center: .center, startRadius: 8, endRadius: 68))
                .frame(width: 136, height: 136)
            emblemArtwork
                .frame(width: 96, height: 96).clipShape(squircle)
                .overlay {
                    squircle.stroke(LinearGradient(colors: [Color.white.opacity(contrast == .increased ? 0.55 : 0.38), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: contrast == .increased ? 1.0 : 0.5)
                }
                .shadow(color: Color.blue.opacity(colorScheme == .dark ? 0.32 : 0.18), radius: 18, y: 10)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var emblemArtwork: some View {
        #if canImport(UIKit)
        if let appIcon = UIImage(named: "AppIcon") {
            Image(uiImage: appIcon).resizable().scaledToFill()
        } else {
            sculptedSailFallback
        }
        #else
        sculptedSailFallback
        #endif
    }

    private var sculptedSailFallback: some View {
        ZStack {
            LinearGradient(colors: [Color(.sRGB, red: 0.06, green: 0.09, blue: 0.18, opacity: 1), Color(.sRGB, red: 0.09, green: 0.22, blue: 0.48, opacity: 1), Color(.sRGB, red: 0.04, green: 0.05, blue: 0.10, opacity: 1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VelaSailGlyph()
                .fill(LinearGradient(colors: [Color.white.opacity(0.96), Color(.sRGB, red: 0.68, green: 0.84, blue: 1.0, opacity: 0.88)], startPoint: .top, endPoint: .bottom))
                .padding(22)
        }
    }
}

private struct VelaSailGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        path.move(to: CGPoint(x: rect.minX + w * 0.16, y: rect.minY + h * 0.12))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.48, y: rect.minY + h * 0.88))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.84, y: rect.minY + h * 0.12))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.65, y: rect.minY + h * 0.12))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.48, y: rect.minY + h * 0.56))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.35, y: rect.minY + h * 0.12))
        path.closeSubpath()
        return path
    }
}
