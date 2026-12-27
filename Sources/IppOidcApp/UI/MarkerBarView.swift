import IppOidcCore
import SwiftUI

/// Compact supply/ink level indicator supporting single-color and multi-color cartridges.
struct MarkerBarView: View {
    let marker: PrinterMarker

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(marker.name)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(levelLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(marker.isLow ? .orange : .secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                    if let percent = marker.percent {
                        let fillWidth = max(geo.size.width * CGFloat(percent) / 100.0, percent > 0 ? 4 : 0)
                        Capsule()
                            .fill(fillStyle)
                            .frame(width: fillWidth)
                    }
                }
            }
            .frame(height: 6)
        }
    }

    //#region Helpers
    private var levelLabel: String {
        if let percent = marker.percent {
            return "\(percent)%"
        }
        return "?"
    }

    private var fillStyle: AnyShapeStyle {
        let colors = marker.colorARGBValues.map(colorFromARGB)
        if colors.count >= 2 {
            return AnyShapeStyle(
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            )
        }
        if let single = colors.first {
            return AnyShapeStyle(single)
        }
        return AnyShapeStyle(Color.accentColor)
    }

    private func colorFromARGB(_ argb: UInt32) -> Color {
        let r = Double((argb >> 16) & 0xff) / 255.0
        let g = Double((argb >> 8) & 0xff) / 255.0
        let b = Double(argb & 0xff) / 255.0
        return Color(red: r, green: g, blue: b)
    }
    //#endregion
}
