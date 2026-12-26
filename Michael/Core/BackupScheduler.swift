import Foundation

/// A FinalBackup is a backup taken just before signing out, to upload once
/// the account's data has been deleted from the device.
nonisolated struct FinalBackup {
    var backup: EncryptedData
    var accessToken: String
}

/// BackupScheduler uploads the account's backup (a Snapshot) after the
/// friends or users change.
///
/// Changes often come in bursts, so an upload starts 10 seconds after the
/// last call to schedule. A failed upload is tried again after a minute, as
/// long as the app is running. The newest data is always uploaded eventually.
///
/// A backup that hasn't gone out is recorded in Preferences.backupNeeded, so
/// it isn't lost when iOS suspends or ends the app first. The app uploads it
/// at once when it goes to the background (uploadIfNeeded), resumes it at
/// launch and on return (resumeIfNeeded), and takes a last one before
/// signing out (takeFinalBackup). Otherwise the server would keep the older
/// backup, and the next sign-in would restore it, so a friend removed or no
/// longer shared with would come back.
final class BackupScheduler {
    private let database: Database
    private let accountStore: AccountStore
    private let avatarStore: AvatarStore
    private let preferences: Preferences
    private let server: ServerConfig
    private var pendingUpload: Task<Void, Never>?
    /// ChangeNumber counts the calls to schedule. An upload clears
    /// backupNeeded only if no change came in while it ran.
    private var changeNumber = 0

    /// The delay before an upload starts. Tests shorten it.
    var delay: Duration = .seconds(10)
    var retryDelay: Duration = .seconds(60)

    init(database: Database, accountStore: AccountStore, avatarStore: AvatarStore, preferences: Preferences,
         server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.avatarStore = avatarStore
        self.preferences = preferences
        self.server = server
    }

    /// Schedule starts an upload after the delay, replacing any upload that
    /// hasn't finished. Call it after every change to friends or users, once
    /// the change is in the database.
    func schedule() {
        changeNumber += 1
        preferences.backupNeeded = true
        startUpload(after: delay)
    }

    /// ResumeIfNeeded starts uploading at once, retrying until it succeeds,
    /// when a backup is still needed because the app didn't get to upload it
    /// before iOS suspended or ended it. Call it at launch and when the app
    /// comes back to the foreground.
    func resumeIfNeeded() {
        if !preferences.backupNeeded {
            return
        }
        startUpload(after: nil)
    }

    /// UploadIfNeeded uploads at once, trying once, when a backup is needed.
    /// The app calls it when it goes to the background, inside a background
    /// task, so a change made just before leaving the app isn't left waiting
    /// for the delay. A failed upload is resumed when the app comes back.
    func uploadIfNeeded() async {
        if !preferences.backupNeeded {
            return
        }
        cancelPendingUpload()
        do {
            try await uploadClearingFlag()
        } catch {
            DebugLog.write("backup: upload on leaving the app failed: \(error)")
        }
    }

    /// TakeFinalBackup returns the backup to upload before signing out, or
    /// nil when none is needed. It's taken and encrypted now, while the data
    /// is still on the device; the caller signs out and then uploads it with
    /// upload(_:). This stops pending uploads and clears backupNeeded, which
    /// belongs to the account being signed out.
    func takeFinalBackup() -> FinalBackup? {
        let needed = preferences.backupNeeded
        discardPending()
        if !needed {
            return nil
        }
        do {
            guard let account = try accountStore.load() else {
                return nil
            }
            let snapshot = try database.snapshot(avatar: avatarStore.loadMine(), timestampMillis: currentTimeMillis())
            let backup = try snapshot.encrypt(symmetricKey: account.symmetricKey)
            return FinalBackup(backup: backup, accessToken: account.accessToken)
        } catch {
            DebugLog.write("backup: couldn't take the backup before signing out: \(error)")
            return nil
        }
    }

    /// Upload sends a backup taken by takeFinalBackup, trying once.
    func upload(_ finalBackup: FinalBackup) async {
        do {
            try await OscarClient(accessToken: finalBackup.accessToken, server: server).saveBackup(finalBackup.backup)
        } catch {
            DebugLog.write("backup: upload before signing out failed: \(error)")
        }
    }

    /// DiscardPending stops any pending upload and clears backupNeeded, for
    /// signing out without a final backup, such as after the session expired.
    func discardPending() {
        cancelPendingUpload()
        preferences.backupNeeded = false
    }

    private func cancelPendingUpload() {
        if let pendingUpload = pendingUpload {
            pendingUpload.cancel()
        }
        pendingUpload = nil
    }

    private func startUpload(after wait: Duration?) {
        cancelPendingUpload()
        pendingUpload = Task {
            if let wait = wait {
                do {
                    try await Task.sleep(for: wait)
                } catch {
                    // Cancelled by a newer call.
                    return
                }
            }
            await uploadUntilSuccessful()
        }
    }

    private func uploadUntilSuccessful() async {
        while !Task.isCancelled {
            do {
                try await uploadClearingFlag()
                return
            } catch let error as OscarError {
                if error.code == OscarErrorCode.invalidAccessToken {
                    // Retrying can't succeed until the user signs in again,
                    // and signing in restores a backup instead.
                    return
                }
            } catch {
                // Try again after the retry delay.
            }

            do {
                try await Task.sleep(for: retryDelay)
            } catch {
                return
            }
        }
    }

    /// UploadClearingFlag uploads a backup and clears backupNeeded, unless
    /// another change came in while it ran. That one still needs a backup.
    private func uploadClearingFlag() async throws {
        let uploadedChange = changeNumber
        try await uploadNow()
        if changeNumber == uploadedChange {
            preferences.backupNeeded = false
        }
    }

    /// UploadNow uploads a snapshot of the database, encrypted with the
    /// account's symmetric key. It does nothing when no one is signed in.
    func uploadNow() async throws {
        guard let account = try accountStore.load() else {
            return
        }
        let snapshot = try database.snapshot(avatar: avatarStore.loadMine(), timestampMillis: currentTimeMillis())
        let backup = try snapshot.encrypt(symmetricKey: account.symmetricKey)
        try await OscarClient(accessToken: account.accessToken, server: server).saveBackup(backup)
    }
}
