import SwiftUI
import VelaDesignSystem

/// Renders a Markdown table horizontally at standard sizes and switches automatically
/// to stacked row cards with repeated column headers at Accessibility Dynamic Type sizes.
struct MarkdownTableBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let headers: [String]
    let rows: [[String]]

    var body: some View {
        let palette = VelaPalette.resolved(
            for: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        )

        if dynamicTypeSize.isAccessibilitySize {
            stackedAccessibilityTable(palette: palette)
        } else {
            horizontalScrollingTable(palette: palette)
        }
    }

    private func horizontalScrollingTable(palette: VelaPalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                        Text(verbatim: header)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.primaryForeground)
                            .accessibilityAddTraits(.isHeader)
                    }
                }

                Divider()

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    GridRow {
                        ForEach(Array(headers.indices), id: \.self) { colIndex in
                            let value = colIndex < row.count ? row[colIndex] : ""
                            let colHeader = headers[colIndex]
                            tableCellView(value: value, palette: palette)
                                .accessibilityLabel(
                                    Text(
                                        "Row \(rowIndex + 1), \(colHeader): \(value)",
                                        comment: "VoiceOver table cell announcement with row index, column header, and cell value."
                                    )
                                )
                        }
                    }
                    if rowIndex + 1 < rows.count {
                        Divider()
                    }
                }
            }
            .padding(12)
        }
        .background(palette.groupedSurface, in: shape)
        .overlay {
            shape.strokeBorder(
                palette.borderColor(for: colorSchemeContrast),
                lineWidth: palette.borderLineWidth(for: colorSchemeContrast)
            )
        }
    }

    private func stackedAccessibilityTable(palette: VelaPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                VelaGroupedCard(cornerRadius: 12, padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(headers.indices), id: \.self) { colIndex in
                            let colHeader = headers[colIndex]
                            let value = colIndex < row.count ? row[colIndex] : ""
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: colHeader)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.secondaryForeground)
                                tableCellView(value: value, palette: palette)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(
                                Text(
                                    "Row \(rowIndex + 1), \(colHeader): \(value)",
                                    comment: "VoiceOver stacked table cell announcement with row index, column header, and value."
                                )
                            )
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tableCellView(value: String, palette: VelaPalette) -> some View {
        if looksLikeTechnicalToken(value) {
            LTRIsolatedText(value, font: .footnote, isSelectable: true)
                .foregroundStyle(palette.primaryForeground)
        } else {
            Text(verbatim: value)
                .font(.footnote)
                .foregroundStyle(palette.primaryForeground)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func looksLikeTechnicalToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        return trimmed.contains(".") || trimmed.contains("://") || trimmed.contains("-")
    }
}
