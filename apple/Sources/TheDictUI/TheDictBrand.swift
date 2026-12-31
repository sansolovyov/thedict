import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Signature brand tokens for thedict / the dïct, derived from the `ї` icon palette
/// (warm archival paper, charcoal ink, and vermilion-terracotta dots).
public enum TheDictBrand {
    /// Editorial display wordmark used in Welcome, About, and promotional UI.
    public static let wordmark = "the dïct"

    /// Adaptive vermilion-terracotta accent:
    /// - Light: `#C4432C` (rich editorial vermilion, legible on white & sepia paper)
    /// - Dark: `#DF5E46` (luminous warm terracotta, legible on dark charcoal surfaces)
    public static var accent: Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.875, green: 0.369, blue: 0.275, alpha: 1.0) // #DF5E46
            }
            return UIColor(red: 0.769, green: 0.263, blue: 0.173, alpha: 1.0) // #C4432C
        })
        #elseif canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.875, green: 0.369, blue: 0.275, alpha: 1.0) // #DF5E46
            }
            return NSColor(srgbRed: 0.769, green: 0.263, blue: 0.173, alpha: 1.0) // #C4432C
        })
        #else
        Color(red: 0.769, green: 0.263, blue: 0.173)
        #endif
    }
}
