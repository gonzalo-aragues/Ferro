import SwiftUI

/// Island outline: flat top that flares outward into the menu bar, rounded bottom.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let tr = topRadius, br = min(bottomRadius, (r.height - tr) , (r.width - 2 * tr) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + tr, y: r.minY + tr), control: CGPoint(x: r.minX + tr, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + tr, y: r.maxY - br))
        p.addQuadCurve(to: CGPoint(x: r.minX + tr + br, y: r.maxY), control: CGPoint(x: r.minX + tr, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - tr - br, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - tr, y: r.maxY - br), control: CGPoint(x: r.maxX - tr, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY + tr))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - tr, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Glossy black body with a living ferrofluid pool along the bottom edge.
struct FerroSurface: View {
    var expanded: Bool
    var energy: Double
    var accent: Color
    var inset: CGFloat
    /// Fraction of the height that stays solid black so the island blends into the notch.
    var solidTop: CGFloat = 0.12
    /// 0 = dark glass (most tabs). 1 = clear dark-grey glass that lets the desktop glow through (Music).
    var clarity: Double = 0
    /// Bottom corner radius of the island, so the pool follows its shape.
    var corner: CGFloat = 36

    var body: some View {
        ZStack {
            // Expanded: black under the notch, melting into the Liquid Glass below.
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: solidTop),
                .init(color: .black.opacity(0.62), location: solidTop + 0.14),
                .init(color: .black.opacity(0.3), location: 0.62),
                .init(color: .black.opacity(0.42), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .opacity(1 - clarity)
            // Clear variant: still black under the notch, then only a thin dark-grey veil over the blur.
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: solidTop),
                .init(color: Color(white: 0.05).opacity(0.22), location: solidTop + 0.1),
                .init(color: Color(white: 0.1).opacity(0.05), location: 0.55),
                .init(color: Color(white: 0.04).opacity(0.14), location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .opacity(clarity)
            // Collapsed: solid black, indistinguishable from the hardware notch.
            Color.black.opacity(expanded ? 0 : 1)
            if expanded {
                ZStack(alignment: .bottom) {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
                        gloss(tl.date.timeIntervalSinceReferenceDate)
                    }
                    // Real-looking ferrofluid, rendered on the GPU.
                    FerroLiquid(energy: energy, accent: accent, magnetOffset: 0, corner: corner)   // pool x == island body x
                        .frame(height: 84)
                        .padding(.horizontal, inset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .transition(.opacity)
            }
        }
    }

    /// Slow drifting reflection, like light rolling across black glass.
    private func gloss(_ t: Double) -> some View {
        let x = sin(t * 0.22) * 0.32 + 0.5
        return ZStack {
            // Light leaking through the clear glass: a broad accent bloom and a soft white haze.
            if clarity > 0 {
                RadialGradient(colors: [accent.opacity(0.32 * clarity), .clear],
                               center: UnitPoint(x: 0.2 + 0.12 * sin(t * 0.3), y: 0.62), startRadius: 0, endRadius: 300)
                    .blendMode(.plusLighter)
                RadialGradient(colors: [.white.opacity(0.1 * clarity), .clear],
                               center: UnitPoint(x: 0.85, y: 0.3), startRadius: 0, endRadius: 280)
                    .blendMode(.plusLighter)
            }
            RadialGradient(colors: [accent.opacity(0.14), .clear],
                           center: UnitPoint(x: x, y: 0.05), startRadius: 0, endRadius: 340)
            // Caustic-like highlight drifting the other way, for a wetter glass look.
            RadialGradient(colors: [.white.opacity(0.06), .clear],
                           center: UnitPoint(x: 1 - x, y: 0.75), startRadius: 0, endRadius: 260)
            LinearGradient(colors: [.white.opacity(0.04), .clear], startPoint: .top, endPoint: .center)
        }
    }
}

/// Tiny animated equalizer for the collapsed pill.
struct EQBars: View {
    var playing: Bool
    var color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !playing)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    let v = playing ? (sin(t * (5 + Double(i) * 1.7) + Double(i)) * 0.5 + 0.5) : 0.15
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: 3, height: 4 + 12 * v)
                }
            }
            .frame(height: 16)
        }
    }
}
