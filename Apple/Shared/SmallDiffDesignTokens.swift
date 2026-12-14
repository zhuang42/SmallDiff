import SwiftUI

/// Single source of truth for spacing, corner radii, and surface dimensions
/// shared across macOS (popover + control center) and iOS (companion + keyboard).
enum SmallDiffTokens {
    enum Radius {
        static let panel: CGFloat = 14
        static let card: CGFloat = 11
        static let insetWell: CGFloat = 10
        static let control: CGFloat = 7
        static let keycap: CGFloat = 4
    }

    enum Spacing {
        static let pagePadding: CGFloat = 16
        static let sectionGap: CGFloat = 11
        static let cardPadding: CGFloat = 13
        static let popoverPadding: CGFloat = 14
        static let popoverSectionGap: CGFloat = 10
        static let wellPadding: CGFloat = 11
    }

    enum Popover {
        static let width: CGFloat = 392
        static let headerHeight: CGFloat = 24
        /// Unified minimum body height so `.loading`, `.looksGood`, `.error`, and short `.refined`
        /// states share an identical card footprint with zero vertical layout jump.
        static let bodyMinHeight: CGFloat = 78
        static let bodyScrollHeight: CGFloat = 216
        static let footerHeight: CGFloat = 28
        static let buttonHeight: CGFloat = 26
        static let shadowPadding: CGFloat = 12
    }

    enum Keyboard {
        static let topBarHeight: CGFloat = 38
        static let previewContainerMinHeight: CGFloat = 196
        static let wellHeight: CGFloat = 134
        static let footerHeight: CGFloat = 32
    }
}
