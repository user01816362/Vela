import SwiftUI
import VelaCore
import VelaDesignSystem

/// Full-bleed horizontal preview screenshot carousel loading HTTPS images via `AsyncImage`
/// with continuous 20pt corners, 0.5pt hairline borders, view-aligned paging, and a
/// tap-to-open fullscreen zoomable viewer.
public struct ScreenshotGallerySection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ScaledMetric(relativeTo: .body) private var thumbnailWidth: CGFloat = 200
    @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 360

    @State private var selectedSelection: ScreenshotViewerSelection? = nil

    private let validURLs: [URL]
    private let showsHeading: Bool

    public init(urls: [String], showsHeading: Bool = true) {
        var seen: Set<String> = []
        var validated: [URL] = []
        for raw in urls {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed),
                  let safe = try? EndpointValidator.validateExternalHTTPS(url),
                  seen.insert(safe.url.absoluteString).inserted else {
                continue
            }
            validated.append(safe.url)
        }
        self.validURLs = validated
        self.showsHeading = showsHeading
    }

    public init(urls: [URL], showsHeading: Bool = true) {
        self.init(urls: urls.map(\.absoluteString), showsHeading: showsHeading)
    }

    public var body: some View {
        if validURLs.isEmpty {
            EmptyView()
        } else {
            let palette = VelaPalette.resolved(
                for: colorScheme,
                mode: appearanceMode,
                contrast: colorSchemeContrast,
                reduceTransparency: reduceTransparency
            )
            let clampedWidth = min(thumbnailWidth, 240)
            let clampedHeight = min(thumbnailHeight, 420)

            VStack(alignment: .leading, spacing: 12) {
                if showsHeading {
                    Text("Screenshots", comment: "Section heading above an app's preview screenshot gallery.")
                        .font(.title3.bold())
                        .foregroundStyle(palette.primaryForeground)
                        .padding(.horizontal, 16)
                        .accessibilityAddTraits(.isHeader)
                }

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(validURLs.enumerated()), id: \.element.absoluteString) { index, url in
                            Button {
                                selectedSelection = ScreenshotViewerSelection(initialIndex: index)
                            } label: {
                                thumbnailView(
                                    url: url,
                                    width: clampedWidth,
                                    height: clampedHeight,
                                    palette: palette
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                Text(
                                    "Screenshot \(index + 1) of \(validURLs.count)",
                                    comment: "VoiceOver label for a screenshot thumbnail — first variable is position, second is total."
                                )
                            )
                            .accessibilityHint(
                                Text(
                                    "Opens fullscreen screenshot viewer.",
                                    comment: "VoiceOver hint for tapping a screenshot thumbnail."
                                )
                            )
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
            }
            .sheet(item: $selectedSelection) { selection in
                ScreenshotViewerSheet(urls: validURLs, initialIndex: selection.initialIndex)
                    .velaAppearance(appearanceMode)
            }
        }
    }

    private func thumbnailView(
        url: URL,
        width: CGFloat,
        height: CGFloat,
        palette: VelaPalette
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let borderWidth: CGFloat = colorSchemeContrast == .increased ? 1.0 : 0.5
        let showsShadow = !palette.isDark && !reduceTransparency && colorSchemeContrast != .increased

        return AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            case .empty:
                ZStack {
                    palette.groupedSurface
                    ProgressView()
                        .controlSize(.small)
                }
            case .failure:
                ZStack {
                    palette.groupedSurface
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(palette.tertiaryForeground)
                        .accessibilityHidden(true)
                }
            @unknown default:
                palette.groupedSurface
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(palette.cardBorderColor(for: colorSchemeContrast), lineWidth: borderWidth)
        }
        .shadow(
            color: showsShadow ? Color(.sRGB, white: 0.0, opacity: 0.07) : .clear,
            radius: 10,
            x: 0,
            y: 4
        )
    }
}

private struct ScreenshotViewerSelection: Identifiable, Hashable {
    let initialIndex: Int
    var id: Int { initialIndex }
}

private struct ScreenshotViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.velaAppearanceMode) private var appearanceMode
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var currentIndex: Int = 0

    let urls: [URL]
    let initialIndex: Int

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            mode: appearanceMode,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        NavigationStack {
            TabView(selection: $currentIndex) {
                ForEach(Array(urls.enumerated()), id: \.element.absoluteString) { index, url in
                    ZoomableScreenshotPage(url: url, palette: palette)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .background(palette.canvasBackground.ignoresSafeArea())
            .onAppear {
                currentIndex = min(max(0, initialIndex), max(0, urls.count - 1))
            }
            .navigationTitle(
                Text(
                    "Screenshot \(currentIndex + 1) of \(urls.count)",
                    comment: "Fullscreen screenshot viewer title — first variable is current screenshot number, second is total."
                )
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ZoomableScreenshotPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var steadyScale: CGFloat = 1.0
    @State private var liveMagnification: CGFloat = 1.0
    @State private var steadyOffset: CGSize = .zero
    @State private var liveDragOffset: CGSize = .zero

    let url: URL
    let palette: VelaPalette

    private var effectiveScale: CGFloat {
        min(max(steadyScale * liveMagnification, 1.0), 4.0)
    }

    private var effectiveOffset: CGSize {
        CGSize(
            width: steadyOffset.width + liveDragOffset.width,
            height: steadyOffset.height + liveDragOffset.height
        )
    }

    var body: some View {
        ZStack {
            palette.canvasBackground
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .scaleEffect(effectiveScale)
                        .offset(effectiveOffset)
                        .gesture(magnificationGesture)
                        .simultaneousGesture(panGesture, isEnabled: effectiveScale > 1.01)
                        .onTapGesture(count: 2) {
                            toggleDoubleTapZoom()
                        }
                case .empty:
                    ProgressView()
                case .failure:
                    VelaEmptyStateView(
                        "Preview Unavailable",
                        systemImage: "photo",
                        description: "This screenshot could not be loaded right now."
                    )
                @unknown default:
                    EmptyView()
                }
            }
            .padding()
        }
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                liveMagnification = value.magnification
            }
            .onEnded { value in
                let nextScale = min(max(steadyScale * value.magnification, 1.0), 4.0)
                steadyScale = nextScale
                liveMagnification = 1.0
                if nextScale <= 1.01 {
                    steadyOffset = .zero
                    liveDragOffset = .zero
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                liveDragOffset = value.translation
            }
            .onEnded { value in
                steadyOffset = CGSize(
                    width: steadyOffset.width + value.translation.width,
                    height: steadyOffset.height + value.translation.height
                )
                liveDragOffset = .zero
            }
    }

    private func toggleDoubleTapZoom() {
        let action = {
            if steadyScale > 1.1 {
                steadyScale = 1.0
                steadyOffset = .zero
                liveDragOffset = .zero
            } else {
                steadyScale = 2.25
            }
        }
        if reduceMotion {
            action()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { action() }
        }
    }
}
