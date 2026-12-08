import AppKit
import CoreText
import SwiftUI

/// Geometric speaker: cabinet, horn, and two sound arcs.
struct SpeakerMark: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * side, y: origin.y + y * side)
        }

        var path = Path()
        path.addRoundedRect(
            in: CGRect(
                x: origin.x + 0.08 * side,
                y: origin.y + 0.30 * side,
                width: 0.20 * side,
                height: 0.40 * side
            ),
            cornerSize: CGSize(width: 0.045 * side, height: 0.045 * side)
        )
        path.addEllipse(in: CGRect(
            x: origin.x + 0.125 * side,
            y: origin.y + 0.445 * side,
            width: 0.11 * side,
            height: 0.11 * side
        ))
        path.move(to: point(0.26, 0.38))
        path.addLine(to: point(0.26, 0.62))
        path.addLine(to: point(0.54, 0.78))
        path.addLine(to: point(0.54, 0.22))
        path.closeSubpath()
        path.addPath(arcBand(
            center: point(0.54, 0.50),
            inner: 0.10 * side,
            outer: 0.155 * side,
            start: .degrees(-48),
            end: .degrees(48)
        ))
        path.addPath(arcBand(
            center: point(0.54, 0.50),
            inner: 0.20 * side,
            outer: 0.255 * side,
            start: .degrees(-48),
            end: .degrees(48)
        ))
        return path
    }

    private func arcBand(center: CGPoint, inner: CGFloat, outer: CGFloat, start: Angle, end: Angle) -> Path {
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

struct SpeakerAppIcon: View {
    var side: CGFloat

    var body: some View {
        BrandMark()
            .frame(width: side, height: side)
    }
}

/// Dark tile and meter bars in the same white and fader orange as the mixer.
struct BrandMark: View {
    var tile: Bool = true

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
            let rect = CGRect(origin: origin, size: CGSize(width: side, height: side))
            if tile {
                let plate = Path(roundedRect: rect, cornerRadius: side * 0.28, style: .continuous)
                context.fill(plate, with: .color(Color(red: 0.18, green: 0.17, blue: 0.155)))
                context.stroke(plate, with: .color(Color.white.opacity(0.14)), lineWidth: max(1, side * 0.03))
            }

            let heights: [CGFloat] = [0.42, 0.68, 0.92, 0.68, 0.42]
            let barWidth = side * 0.11
            let gap = side * 0.05
            let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
            var x = origin.x + (side - total) / 2
            for (index, ratio) in heights.enumerated() {
                let height = side * ratio
                let bar = Path(
                    roundedRect: CGRect(
                        x: x,
                        y: origin.y + (side - height) / 2,
                        width: barWidth,
                        height: height
                    ),
                    cornerRadius: barWidth / 2,
                    style: .continuous
                )
                let color: Color = index == 2
                    ? Color(red: 0.78, green: 0.62, blue: 0.44)
                    : Color(red: 0.93, green: 0.90, blue: 0.84)
                context.fill(bar, with: .color(color))
                x += barWidth + gap
            }
        }
    }
}

@MainActor
public enum SpeakerIconFile {
    public static func writeIconSet(to directory: URL) throws -> URL {
        let iconset = directory.appendingPathComponent("AppIcon.iconset")
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: iconset)
        try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)

        let sizes = [
            (16, "icon_16x16.png"),
            (32, "icon_16x16@2x.png"),
            (32, "icon_32x32.png"),
            (64, "icon_32x32@2x.png"),
            (128, "icon_128x128.png"),
            (256, "icon_128x128@2x.png"),
            (256, "icon_256x256.png"),
            (512, "icon_256x256@2x.png"),
            (512, "icon_512x512.png"),
            (1024, "icon_512x512@2x.png")
        ]
        for (pixels, name) in sizes {
            guard let data = png(side: pixels) else {
                throw SpeakerIconError.renderFailed
            }
            try data.write(to: iconset.appendingPathComponent(name))
        }

        let icns = directory.appendingPathComponent("AppIcon.icns")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        process.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SpeakerIconError.iconutilFailed
        }
        try? fileManager.removeItem(at: iconset)
        return icns
    }

    static func applicationImage() -> NSImage? {
        let renderer = ImageRenderer(content: SpeakerAppIcon(side: 512))
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: 512, height: 512)
        return renderer.nsImage
    }

    private static func png(side: Int) -> Data? {
        let length = CGFloat(side)
        let renderer = ImageRenderer(content: SpeakerAppIcon(side: length))
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: length, height: length)
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }
}

enum BrandFont {
    static let postScriptName = "ProtestGuerrilla-Regular"

    static func register() {
        let bundled = Bundle.main.url(
            forResource: "ProtestGuerrilla-Regular",
            withExtension: "ttf",
            subdirectory: "Fonts"
        )
        guard let bundled else { return }
        CTFontManagerRegisterFontsForURL(bundled as CFURL, .process, nil)
    }
}

public enum SpeakerIconError: Error {
    case renderFailed
    case iconutilFailed
}
