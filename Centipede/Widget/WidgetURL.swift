import Foundation

/// The link the Now Playing widget opens: `centipede://popover`.
enum WidgetURL {
    static let popover = URL(string: "centipede://popover")!

    static func opensPopover(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "centipede"
            && url.host?.lowercased() == "popover"
            && (url.path.isEmpty || url.path == "/")
    }
}
