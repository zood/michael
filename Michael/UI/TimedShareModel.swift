import Foundation
import Observation

/// TimedShareModel runs the timed share. A timed share is a link that lets
/// someone without Zood watch the user's location for a limited time.
@Observable
final class TimedShareModel {
    private(set) var share: TimedShare?
    /// NowMillis is updated every second while a share runs, so the time
    /// left and the ring redraw.
    private(set) var nowMillis = currentTimeMillis()

    private let store: TimedShareStore
    private let database: Database
    private let preferences: Preferences
    private let map: MapModel
    private var ticker: Task<Void, Never>?

    /// A new share lasts 30 minutes and 30 seconds, so the time shows "30m"
    /// for the first 30 seconds.
    static let initialDurationMillis: Int64 = 30 * 60_000 + 30_000

    init(store: TimedShareStore, database: Database, preferences: Preferences, map: MapModel) {
        self.store = store
        self.database = database
        self.preferences = preferences
        self.map = map

        // A share that was running when the app last quit continues, unless
        // it has ended since.
        let saved: TimedShare?
        do {
            saved = try store.load()
        } catch {
            saved = nil
        }
        if let saved = saved, saved.endMillis > currentTimeMillis() {
            share = saved
            resume()
        } else if saved != nil {
            stop()
        }
    }

    var isRunning: Bool {
        return share != nil
    }

    var remainingMillis: Int64 {
        guard let share = share else {
            return 0
        }
        return max(0, share.endMillis - nowMillis)
    }

    /// RemainingFraction returns the part of the current duration that is
    /// left, for the ring.
    var remainingFraction: Double {
        guard let share = share else {
            return 0
        }
        let duration = share.endMillis - share.startMillis
        if duration <= 0 {
            return 0
        }
        return min(1, Double(remainingMillis) / Double(duration))
    }

    /// RemainingText returns the time left in its largest unit ("2h", "30m",
    /// "45s"), or "Off".
    var remainingText: String {
        if !isRunning {
            return String(localized: "Off")
        }
        let seconds = Int(remainingMillis / 1000)
        if seconds >= 3600 {
            return String(localized: "\(seconds / 3600)h")
        }
        if seconds >= 60 {
            return String(localized: "\(seconds / 60)m")
        }
        return String(localized: "\(seconds)s")
    }

    func link(account: Account) -> String? {
        guard let share = share else {
            return nil
        }
        return share.link(username: account.username, userID: account.userID)
    }

    // MARK: - Starting and stopping

    func start() throws {
        let now = currentTimeMillis()
        let newShare = TimedShare.new(nowMillis: now, durationMillis: TimedShareModel.initialDurationMillis)
        try store.save(newShare)
        try database.addLimitedShare(publicKey: newShare.publicKey, sendingBoxID: newShare.boxID)
        share = newShare
        nowMillis = now
        DebugLog.write("timed share: started")
        resume()
    }

    func stop() {
        if let ticker = ticker {
            ticker.cancel()
        }
        ticker = nil
        if share != nil {
            DebugLog.write("timed share: stopped")
        }
        share = nil
        preferences.timedShareEndMillis = 0
        // Each step runs even if another fails. A leftover row or file is
        // removed at the next launch, because its end time has passed.
        try? store.delete()
        try? database.deleteLimitedShares()
        map.setContinuousLocation(false)
    }

    /// AddTime extends the share by the + button's step.
    func addTime() {
        let remaining = remainingMillis
        setRemaining(remaining + TimedShare.addedTime(remainingMillis: remaining))
    }

    /// RemoveTime shortens the share by the - button's step, or stops it
    /// when a minute or less is left.
    func removeTime() {
        let remaining = remainingMillis
        guard let removed = TimedShare.removedTime(remainingMillis: remaining) else {
            stop()
            return
        }
        setRemaining(remaining - removed)
    }

    /// SetRemaining restarts the duration from now, so the ring is full
    /// again after + or -.
    private func setRemaining(_ remaining: Int64) {
        guard var updated = share else {
            return
        }
        let now = currentTimeMillis()
        updated.startMillis = now
        updated.endMillis = now + remaining
        do {
            try store.save(updated)
        } catch {
            return
        }
        share = updated
        nowMillis = now
        preferences.timedShareEndMillis = updated.endMillis
    }

    private func resume() {
        guard let share = share else {
            return
        }
        preferences.timedShareEndMillis = share.endMillis
        map.setContinuousLocation(true)

        if let ticker = ticker {
            ticker.cancel()
        }
        ticker = Task {
            while !Task.isCancelled {
                nowMillis = currentTimeMillis()
                if remainingMillis <= 0 {
                    stop()
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
            }
        }
    }
}
