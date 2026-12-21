import AppKit
import RoonKit

/// The experimental menu bar title settings, as `Player` needs them; nil
/// in `Player.menuBarTitle` means the setting is off.
struct MenuBarTitleOptions: Equatable {
    var content: MenuBarTitleContent
    var width: MenuBarTitleWidth
    /// Text only while a title shows; the icon comes back without one.
    var hideIcon = false
    var paused = MenuBarTitlePaused.dim
}

/// The experimental text beside the menu bar glyph: the playing track's
/// title and/or artist, static and cut to a width cap. It changes only
/// when the track (or the setting) does: on macOS 26+ every status-item
/// change is re-rendered by MenuBarAgent, so the text never scrolls.
struct MenuBarTitle: Equatable {
    /// With the "Fixed" width: the text's slot, in points (the glyph comes
    /// on top). Every track fills it, padded or cut.
    static let fixedTextWidth: CGFloat = 140
    /// With "Fit the text": the most text the item grows to, in points.
    /// Wide enough for a whole title and artist in most cases (about 45–50
    /// characters of the menu bar font), yet a bound: macOS hides status
    /// items that don't fit beside the notch or the app menus, and an
    /// unbounded title could push Centipede itself out of the menu bar.
    static let fitTextLimit: CGFloat = 320
    /// With both shown, the title's share of the width when both are long,
    /// so the artist always shows.
    static let primaryShare: CGFloat = 0.6
    static let separator = " — "
    static let ellipsis = "…"
    /// Item alpha while the track is paused or stopped.
    static let pausedOpacity = 0.55

    /// The title, or the artist when only the artist is asked for.
    let primary: String
    /// The artist, when both are asked for and the track has one.
    let secondary: String?
    /// The status item keeps the full width instead of fitting the text.
    let fixedWidth: Bool

    /// nil unless the zone has now-playing text. Title and artist come from
    /// Roon's two-line form, else three-line; the one-line form (Roon's own
    /// "Title - Artist") counts as a title.
    init?(zone: Zone, content: MenuBarTitleContent, width: MenuBarTitleWidth) {
        guard let np = zone.nowPlaying else { return nil }
        let title: String
        let artist: String?
        if let two = np.twoLine {
            (title, artist) = (two.line1, two.line2)
        } else if let three = np.threeLine {
            (title, artist) = (three.line1, three.line2)
        } else if let one = np.oneLine {
            (title, artist) = (one.line1, nil)
        } else {
            return nil
        }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArtist = !(a ?? "").isEmpty
        guard !t.isEmpty || hasArtist else { return nil }

        switch content {
        case .titleAndArtist:
            primary = t.isEmpty ? a! : t
            secondary = hasArtist && !t.isEmpty ? a : nil
        case .title:
            primary = t.isEmpty ? a! : t
            secondary = nil
        case .artist:
            primary = hasArtist ? a! : t
            secondary = nil
        }
        fixedWidth = width == .fixed
    }

    /// The most text this title shows, in points: the fixed slot or the
    /// fit limit.
    var textWidth: CGFloat { fixedWidth ? Self.fixedTextWidth : Self.fitTextLimit }

    /// Everything, uncut: for the tooltip and VoiceOver.
    var fullText: String {
        secondary.map { primary + Self.separator + $0 } ?? primary
    }

    /// The text to show, at most `width` (default `textWidth`) wide in
    /// `font`. With an artist, the title gets what the artist leaves, but
    /// never less than `primaryShare` of the room.
    func fitted(font: NSFont, width: CGFloat? = nil) -> String {
        let width = width ?? textWidth
        let full = fullText
        if Self.measure(full, font) <= width { return full }
        guard let secondary else { return Self.truncate(primary, font: font, width: width) }

        let room = width - Self.measure(Self.separator, font)
        let primaryBudget = max(Self.primaryShare * room, room - Self.measure(secondary, font))
        let p = Self.truncate(primary, font: font, width: primaryBudget)
        var secondaryBudget = room - Self.measure(p, font)
        var result = p + Self.separator + Self.truncate(secondary, font: font, width: secondaryBudget)
        // Kerning across the joins can add a fraction of a point.
        while Self.measure(result, font) > width, secondaryBudget > 0 {
            secondaryBudget -= 1
            result = p + Self.separator + Self.truncate(secondary, font: font, width: secondaryBudget)
        }
        return result
    }

    /// What the button shows: `fitted`, and with the "Fixed" width padded
    /// with figure spaces to the cap. AppKit centres the content of a
    /// fixed-length status item, so content that always fills the slot keeps
    /// the glyph in place from track to track.
    func displayText(font: NSFont) -> String {
        var text = fitted(font: font)
        guard fixedWidth else { return text }
        let pad = "\u{2007}"
        while Self.measure(text + pad, font) <= Self.fixedTextWidth { text += pad }
        return text
    }

    /// `s` cut on whole characters (grapheme clusters, so emoji and
    /// accents stay intact) to fit `width` with a trailing "…"; `s` itself
    /// when it already fits.
    static func truncate(_ s: String, font: NSFont, width: CGFloat) -> String {
        if measure(s, font) <= width { return s }
        var kept = Substring(s)
        while !kept.isEmpty {
            kept = kept.dropLast()
            let candidate = kept.trimmingTrailingWhitespace() + ellipsis
            if measure(candidate, font) <= width { return candidate }
        }
        return ellipsis
    }

    static func measure(_ s: String, _ font: NSFont) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: font]).width
    }
}

private extension Substring {
    func trimmingTrailingWhitespace() -> String {
        var s = self
        while let last = s.last, last.isWhitespace { s = s.dropLast() }
        return String(s)
    }
}
