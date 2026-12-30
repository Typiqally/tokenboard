import AppKit
import SwiftUI
import TokenboardAppLogic

/// The maker's mark beside a model name. Decorative for VoiceOver: the row speaks the full name.
struct ModelLogoView: View {
    static let size: CGFloat = 14

    let maker: ModelMaker

    var body: some View {
        Group {
            if let image = Self.image(for: maker) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().padding(1.5).foregroundStyle(.secondary)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }

    /// `nil` for a maker without a mark here, which gets a neutral outline.
    static func image(for maker: ModelMaker) -> NSImage? {
        switch maker {
        case .claude: claude
        case .openAI: openAI
        case .other: nil
        }
    }

    private static let claude = ModelMark(.claude).flatMap(image)
    private static let openAI = ModelMark(.openAI).flatMap(image)

    private nonisolated static func image(_ mark: ModelMark) -> NSImage? {
        let side = ModelMark.side
        let fill = String(format: "#%06X", mark.color ?? 0)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(side)" height="\(side)" viewBox="0 0 \(side) \(side)">\
        <path fill="\(fill)" fill-rule="evenodd" d="\(mark.path)"/></svg>
        """
        let image = NSImage(data: Data(svg.utf8))
        image?.isTemplate = mark.color == nil
        return image
    }
}
