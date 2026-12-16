import AppKit
import SwiftUI

/// A repository's color in the list and the feed's header (control room spec §12.7): one of a fixed palette of system
/// colors that no status uses (blue, orange, green, red and the compacting cyan stay out, and pink, which draws as red
/// beside the red badge), picked by FNV-1a over the name's UTF-8, so the same name has the same color on every launch
/// (`hashValue` changes per launch).
nonisolated enum RepositoryColor {
    /// In this order Workdeck is purple and api-server teal, as the design drew them.
    static let palette: [Color] = [.indigo, .brown, .teal, .gray, .purple]

    static func color(for project: String) -> Color {
        palette[index(for: project)]
    }

    /// The same colors as small text, the repository's name in Everyone's lines (the user, 2026-12-16): as the list
    /// draws them on a dark window, darkened on a light one so a name reads at 4.5:1 or better (`ControlRoomTextColor`).
    static let textPalette: [NSColor] = [NSColor.systemIndigo, .systemBrown, .systemTeal, .systemGray, .systemPurple]
        .map(ControlRoomTextColor.dynamic)

    static func textColor(for project: String) -> Color {
        Color(nsColor: textPalette[index(for: project)])
    }

    static func index(for project: String) -> Int {
        Int(hash(project) % UInt64(palette.count))
    }

    /// 64-bit FNV-1a.
    static func hash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
