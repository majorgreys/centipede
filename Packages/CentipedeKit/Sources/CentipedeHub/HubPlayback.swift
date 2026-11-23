import Foundation
import RoonKit

/// What the app's `PlaybackCoordinator` needs from Roon: the same signatures
/// as the app's `PlaybackService` (Centipede/PlaybackCoordinator.swift), which
/// Task 10a replaces with this protocol. `Hub` conforms by forwarding to its
/// Roon client.
public protocol HubPlayback: Sendable {
    func queue(for zone: ZoneID, maxItemCount: Int) async throws -> AsyncThrowingStream<[QueueItem], Error>
    func albumTracks(title: String, artist: String?, imageKey: ImageKey?) async throws -> AlbumTrackList?
    /// CHANGES PLAYBACK.
    func playAlbum(title: String, artist: String?, imageKey: ImageKey?, zone: ZoneID) async throws
    func playFromQueue(queueItemId: Int, in zone: ZoneID) async throws
    func image(_ key: ImageKey, scale: ImageScale) async throws -> Data
}
