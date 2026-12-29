#if os(iOS)
import SwiftUI
import UIKit

/// The OSRA Kids mark on its light tile, for the home page and the block screen. The picture is the exported app icon
/// (`docs/design/brand/export/kids/ios/Icon-App-60x60@3x.png`), never redrawn (docs/design/BRAND.md §4).
enum OsraMark {
    /// Nil when the picture is missing: the block screen then keeps iOS's own hourglass and still blocks.
    static let tile: UIImage? = {
        guard let path = Bundle.module.path(forResource: "OsraKidsMark@3x", ofType: "png"),
              let icon = UIImage(contentsOfFile: path) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = icon.scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: icon.size, format: format).image { _ in
            let bounds = CGRect(origin: .zero, size: icon.size)
            UIBezierPath(roundedRect: bounds, cornerRadius: icon.size.width * 0.225).addClip()
            icon.draw(in: bounds)
        }
    }()
}

/// The mark beside the page's title. It is a picture, not a button, so iOS 26 must not put it on a glass button.
struct OsraMarkToolbarItem: ToolbarContent {
    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .navigationBarTrailing) { mark }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigationBarTrailing) { mark }
        }
    }

    @ViewBuilder private var mark: some View {
        if let tile = OsraMark.tile {
            Image(uiImage: tile)
                .resizable()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true) // the title says OSRA Kids
        }
    }
}
#endif
