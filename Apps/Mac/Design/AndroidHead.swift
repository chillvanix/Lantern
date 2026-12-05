//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import SwiftUI

/// The Android robot's head: a half disc with two antennae and two eyes. Drawn rather than
/// bundled, as SF Symbols has no Android mark. (The robot is Google's work, shared under
/// the Creative Commons Attribution 3.0 licence.)
///
/// The shape keeps its proportions inside any frame, sitting on the frame's bottom edge.
/// Nonisolated, as SwiftUI may ask a shape for its path off the main actor.
nonisolated struct AndroidHead: Shape {
    func path(in rect: CGRect) -> Path {
        // The antennae reach about 1.07 radii above the head's base.
        let radius = min(rect.width / 2, rect.height / 1.12)
        let center = CGPoint(x: rect.midX, y: rect.maxY)
        let line = radius * 0.16

        var path = Path()
        path.move(to: CGPoint(x: center.x - radius, y: center.y))
        // In SwiftUI's y-down space a positive sweep from 180° passes 270°, the top.
        path.addRelativeArc(center: center, radius: radius, startAngle: .degrees(180), delta: .degrees(180))
        path.closeSubpath()

        for angle in [235.0, 305.0] {
            var antenna = Path()
            antenna.move(to: point(at: angle, distance: radius + line, from: center))
            antenna.addLine(to: point(at: angle, distance: radius * 1.3, from: center))
            path.addPath(antenna.strokedPath(StrokeStyle(lineWidth: line, lineCap: .round)))
        }

        // Eyes are holes: drawn inside the head, they cancel out under the even-odd rule.
        let eye = radius * 0.11
        for side in [-1.0, 1.0] {
            let eyeCenter = CGPoint(x: center.x + side * radius * 0.45, y: center.y - radius * 0.45)
            path.addEllipse(in: CGRect(x: eyeCenter.x - eye, y: eyeCenter.y - eye, width: eye * 2, height: eye * 2))
        }
        return path
    }

    private func point(at degrees: Double, distance: CGFloat, from center: CGPoint) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + distance * cos(radians), y: center.y + distance * sin(radians))
    }
}

/// The mark of the platform an app runs on, sized like an SF Symbol next to caption text.
struct PlatformMark: View {
    let session: Session

    var body: some View {
        if session.isAndroid {
            AndroidHead()
                .fill(style: FillStyle(eoFill: true))
                .frame(width: 11, height: 7)
                .padding(.bottom, 1)
        } else if let route = session.route {
            Image(systemName: route.symbol)
        }
    }
}
