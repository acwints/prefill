import AppKit
import SwiftUI

/// One silhouette for the app, its agent, and the menu bar. Eyes are transparent cutouts.
struct PrefillMark: Shape {
    func path(in rect: CGRect) -> Path {
        let transform = CGAffineTransform(scaleX: rect.width / 180, y: rect.height / 180)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        let headTop = 28.0
        let bottom = 155.0
        let headBottom = headTop + (bottom - headTop) * 0.60
        let headMiddle = (headTop + headBottom) / 2
        let curveX = 53.0 * 0.55228475
        let curveY = (headBottom - headTop) / 2 * 0.55228475
        var path = Path()
        path.move(to: CGPoint(x: 43, y: bottom))
        path.addLine(to: CGPoint(x: 43, y: 47))
        path.addQuadCurve(to: CGPoint(x: 62, y: headTop), control: CGPoint(x: 43, y: headTop))
        path.addLine(to: CGPoint(x: 100, y: headTop))
        path.addCurve(to: CGPoint(x: 153, y: headMiddle),
                      control1: CGPoint(x: 100 + curveX, y: headTop),
                      control2: CGPoint(x: 153, y: headMiddle - curveY))
        path.addCurve(to: CGPoint(x: 100, y: headBottom),
                      control1: CGPoint(x: 153, y: headMiddle + curveY),
                      control2: CGPoint(x: 100 + curveX, y: headBottom))
        path.addLine(to: CGPoint(x: 78, y: headBottom))
        path.addLine(to: CGPoint(x: 78, y: bottom))
        path.closeSubpath()
        let eyeWidth = 17.0
        let gap = (153.0 - 43.0 - 2 * eyeWidth) / 3
        for x in [43 + gap, 43 + 2 * gap + eyeWidth] {
            path.addRoundedRect(in: CGRect(x: x, y: (headTop + headBottom - 23) / 2, width: eyeWidth, height: 23), cornerSize: CGSize(width: eyeWidth / 2, height: eyeWidth / 2))
        }
        return path.applying(transform)
    }
}

struct AgentAvatar: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.184, style: .continuous)
                .fill(Color(red: 0.70, green: 0.98, blue: 0.30))
            PrefillMark()
                .fill(Color(red: 0.09, green: 0.12, blue: 0.16), style: FillStyle(eoFill: true))
        }
        .padding(size * 0.065)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
enum PrefillIdentity {
    static func menuBarIcon(unread: Bool) -> NSImage {
        let content = ZStack(alignment: .topTrailing) {
            PrefillMark().fill(.black, style: FillStyle(eoFill: true))
            if unread { Circle().fill(.black).frame(width: 3, height: 3).offset(x: -1, y: 1) }
        }.frame(width: 20, height: 20)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(size: NSSize(width: 20, height: 20))
        image.isTemplate = true
        image.accessibilityDescription = unread ? "Prefill, unread chat message" : "Prefill"
        return image
    }
}
