import Foundation
import os
import CentipedeCore
import RoonKit

private let log = Logger(subsystem: CentipedeLog.subsystem, category: "hub-queue")

/// An in-process follower of the hub's queue follow (`Hub.shareQueueFollow`).
struct QueueFollower {
    let limit: Int
    let continuation: AsyncThrowingStream<[QueueItem], Error>.Continuation
}

// `GET /queue` and the live `queue` event for the default zone.

extension Hub {
    public func queue(zone: String?, limit: Int) async throws -> QueueList {
        guard limit > 0 else { throw HubError(.badRequest, "limit must be > 0") }
        let id = try resolveZone(zone).id
        let items = try await upstream { try await roon.getQueue(for: id, maxItemCount: limit) }
        return QueueList(items: items.map(Self.queueEntry))
    }

    static func queueEntry(_ item: QueueItem) -> QueueEntry {
        QueueEntry(
            queueItemId: item.queueItemId,
            lengthSec: item.length,
            imageKey: item.imageKey?.rawValue,
            track: item.threeLine?.line1,
            artist: item.threeLine?.line2,
            album: item.threeLine?.line3
        )
    }

    // MARK: live queue events

    /// Keeps one queue subscription on the default zone (selected, else the
    /// first) while connected, publishing a `queue` event per snapshot.
    /// No-op when already following that zone.
    ///
    /// - A subscription that ends on its own after delivering data (RoonKit
    ///   gives up after repeated undecodable frames) is not restarted for the
    ///   same zone until the selection or the session changes, so a bad Core
    ///   can't cause a resubscribe loop.
    /// - One that fails before delivering anything (typically right after
    ///   connecting) is retried by a timer after `timing.queueRetry`, without
    ///   waiting for a zones update (a paused system sends none). Until then
    ///   only that zone is held back; following another zone, a session change
    ///   or a successful snapshot clears the window.
    func followQueueOfDefaultZone() {
        guard case .connected = roonState else { return }
        guard let zone = selectedZone() ?? zoneList.first else {
            stopQueueFollow()
            return
        }
        guard zone.id != queueZone else { return }
        if let retry = queueRetry, retry.zone == zone.id, timing.now() < retry.after { return }
        stopQueueFollow()
        let id = zone.id
        let client = roon
        queueZone = id
        queueFollowGeneration &+= 1
        queueFollowActive = true
        let gen = queueFollowGeneration
        queueTask = Task { [weak self] in
            var delivered = false
            do {
                let stream = try await client.queue(for: id, maxItemCount: Routes.defaultQueueLimit)
                for try await items in stream {
                    guard let self else { return }
                    delivered = true
                    await self.publishQueue(items, zone: id)
                }
                await self?.queueFollowEnded(gen, error: nil)
            } catch {
                if Task.isCancelled { return }
                log.error("queue follow for \(id.rawValue, privacy: .public) ended: \(error.localizedDescription, privacy: .public)")
                await self?.queueFollowEnded(gen, error: error)
                if !delivered { await self?.queueFollowFailedEarly(zone: id) }
            }
        }
    }

    /// Ends the follow and any pending retry, and clears the retry window.
    func stopQueueFollow() {
        queueTask?.cancel()
        queueTask = nil
        queueZone = nil
        queueRetryTask?.cancel()
        queueRetryTask = nil
        queueRetry = nil
        queueFollowGeneration &+= 1
        endQueueFollowers(error: nil)
    }

    /// The follow's stream ended (Roon gave up, or the subscription failed):
    /// its in-process followers end too, as their own Roon stream would have.
    private func queueFollowEnded(_ gen: UInt64, error: Error?) {
        guard gen == queueFollowGeneration else { return }
        endQueueFollowers(error: error)
    }

    private func endQueueFollowers(error: Error?) {
        queueFollowActive = false
        queueSnapshot = nil
        let followers = queueFollowers.values
        queueFollowers.removeAll()
        for f in followers { f.continuation.finish(throwing: error) }
    }

    /// A stream of the followed zone's queue (at most `limit` items), fed by
    /// the hub's own subscription: the latest snapshot at once, then every
    /// update, until the follow stops.
    func shareQueueFollow(limit: Int) -> AsyncThrowingStream<[QueueItem], Error> {
        let (stream, continuation) = AsyncThrowingStream<[QueueItem], Error>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let id = nextQueueFollowerId
        nextQueueFollowerId &+= 1
        queueFollowers[id] = QueueFollower(limit: limit, continuation: continuation)
        if let snapshot = queueSnapshot { continuation.yield(Array(snapshot.prefix(limit))) }
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeQueueFollower(id) }
        }
        return stream
    }

    private func removeQueueFollower(_ id: UInt64) {
        queueFollowers[id] = nil
    }

    /// Forget the zone, hold it back for `queueRetry`, then try again.
    private func queueFollowFailedEarly(zone: ZoneID) {
        guard zone == queueZone else { return }
        queueTask = nil
        queueZone = nil
        queueRetry = (zone, timing.now() + timing.queueRetry)
        queueRetryTask?.cancel()
        let delay = timing.queueRetry
        queueRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            await self?.retryQueueFollow(zone: zone)
        }
    }

    private func retryQueueFollow(zone: ZoneID) {
        guard queueRetry?.zone == zone else { return }
        queueRetryTask = nil
        queueRetry = nil
        followQueueOfDefaultZone()
    }

    private func publishQueue(_ items: [QueueItem], zone: ZoneID) {
        guard zone == queueZone, !Task.isCancelled else { return }
        if queueRetry?.zone == zone { queueRetry = nil }
        queueSnapshot = items
        for f in queueFollowers.values { f.continuation.yield(Array(items.prefix(f.limit))) }
        events.publish(.queue(zone: zone.rawValue, items: items.map(Self.queueEntry)))
    }
}
