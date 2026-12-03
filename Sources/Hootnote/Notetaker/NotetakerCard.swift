import AppKit
import SwiftUI

/// What the notetaker's camera shows the call: the notetaker's mark, its title ("Agent C"), and who it takes
/// notes for. White like the mark's own ground, and kept to the middle of the frame, since meeting apps crop
/// tiles to fit their grids.
struct NotetakerCardView: View {
    let line: String
    let logo: NSImage?

    /// A warm near-black and a softer shade of it, so the type belongs to the mark.
    private static let ink = Color(nsColor: NSColor(hex: 0x34281C))
    private static let inkSoft = Color(nsColor: NSColor(hex: 0x6E6357))

    var body: some View {
        ZStack {
            Color.white
            VStack(spacing: 26) {
                if let logo {
                    Image(nsImage: logo)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 340)
                }
                VStack(spacing: 8) {
                    Text(AppSettings.notetakerTitle)
                        .font(.system(size: 76, weight: .bold))
                        .foregroundStyle(Self.ink)
                    Text(line)
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(Self.inkSoft)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .padding(.horizontal, 160)
        }
        .frame(width: 1280, height: 720)
    }
}

enum NotetakerCard {
    /// The card as a 1280 × 720 JPEG.
    @MainActor
    static func jpeg(line: String) -> Data? {
        let renderer = ImageRenderer(content: NotetakerCardView(line: line, logo: logo))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }

    /// The notetaker's own mark shipped in the app (Resources/NotetakerAvatar.png); Hootnote's logo, then the
    /// app icon, if it's missing.
    @MainActor
    private static var logo: NSImage? {
        Bundle.main.image(forResource: "NotetakerAvatar") ?? Bundle.main.image(forResource: "HootnoteLogo") ?? NSApp?.applicationIconImage
    }
}
