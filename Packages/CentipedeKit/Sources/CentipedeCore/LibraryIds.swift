import CryptoKit
import Foundation

/// The library cache's row ids, minted from names. HistoryLogger (a play)
/// and the library walk (RoonKit's `LibraryWalkSink`) both use them, so a
/// played track and the same track walked land on one row. They mean
/// nothing to Roon and are never sent to it as an item key.
///
/// The scheme is HistoryLogger's original one, and rows already on disk
/// carry it: never change it.
public enum LibraryIds {
    public static func artist(_ name: String) -> String {
        make("artist", [name])
    }

    public static func album(artist: String, title: String) -> String {
        make("album", [artist, title])
    }

    public static func track(artist: String, album: String, title: String) -> String {
        make("track", [artist, album, title])
    }

    private static func make(_ kind: String, _ parts: [String]) -> String {
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "synth:\(kind):\(hex)"
    }
}
