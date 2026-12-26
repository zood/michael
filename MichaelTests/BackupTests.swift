import XCTest
@testable import Michael

/// Offline tests of BackupScheduler check that a backup that hasn't gone out
/// is remembered across launches, uploaded when the app leaves or comes back,
/// and taken before signing out.
@MainActor
final class BackupTests: XCTestCase {
    private var database: Database!
    private var accountStore: AccountStore!
    private var avatarStore: AvatarStore!
    private var preferences: Preferences!
    private var scheduler: BackupScheduler!
    private let server = StubServer.serverConfig()

    override func setUp() async throws {
        try Sodium.initialize()
        StubServer.reset()
        database = try Database(path: ":memory:")
        let keys = Sodium.generateKeyPair()
        let me = Account(userID: Data(repeating: 0x01, count: 16), username: "myself", accessToken: "test-token",
                         publicKey: keys.publicKey, secretKey: keys.secretKey,
                         passwordSalt: Data(count: 16), symmetricKey: Sodium.randomBytes(count: 32))
        accountStore = temporaryAccountStore()
        try accountStore.save(me)
        let avatarDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: avatarDirectory, withIntermediateDirectories: true)
        avatarStore = AvatarStore(directory: avatarDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "backup-tests"))
        defaults.removePersistentDomain(forName: "backup-tests")
        preferences = Preferences(defaults: defaults)
        scheduler = makeScheduler()
    }

    override func tearDown() async throws {
        try accountStore.delete()
        StubServer.reset()
    }

    /// MakeScheduler returns a scheduler sharing the test's preferences, as
    /// the app after a relaunch would.
    private func makeScheduler() -> BackupScheduler {
        let made = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore,
                                   preferences: preferences, server: server)
        made.delay = .milliseconds(50)
        made.retryDelay = .milliseconds(50)
        return made
    }

    private func backupUploads() -> Int {
        var count = 0
        for request in StubServer.requests {
            if request.method == "PUT" && request.path == "users/me/backup" {
                count += 1
            }
        }
        return count
    }

    /// WaitUntil polls condition every 20 ms for up to a second.
    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        var waited = 0
        while waited < 50 {
            if condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(20))
            waited += 1
        }
        return condition()
    }

    func testScheduleRemembersTheBackupUntilItIsUploaded() async throws {
        StubServer.respond = { request in
            return .ok()
        }
        scheduler.schedule()
        XCTAssertTrue(preferences.backupNeeded)
        let uploaded = try await waitUntil {
            return backupUploads() == 1 && !preferences.backupNeeded
        }
        XCTAssertTrue(uploaded)
        XCTAssertEqual(StubServer.requests.first?.headers["X-Oscar-Access-Token"], "test-token")
    }

    func testABackupLeftOverFromTheLastLaunchIsUploadedAtOnce() async throws {
        // The last launch scheduled a backup but ended before it went out.
        preferences.backupNeeded = true
        StubServer.respond = { request in
            return .ok()
        }
        let relaunched = makeScheduler()
        relaunched.delay = .seconds(3600)
        relaunched.resumeIfNeeded()
        let uploaded = try await waitUntil {
            return backupUploads() == 1 && !preferences.backupNeeded
        }
        XCTAssertTrue(uploaded, "the backup should go out without waiting for the delay")
    }

    func testResumeDoesNothingWithoutAPendingBackup() async throws {
        scheduler.resumeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(StubServer.requests.count, 0)
    }

    func testFailedUploadOnLeavingKeepsTheBackupNeeded() async throws {
        StubServer.respond = { request in
            return .networkFailure
        }
        scheduler.delay = .seconds(3600)
        scheduler.schedule()
        await scheduler.uploadIfNeeded()
        XCTAssertEqual(backupUploads(), 1)
        XCTAssertTrue(preferences.backupNeeded, "it's tried again when the app comes back")
    }

    func testAChangeDuringTheUploadStillNeedsABackup() async throws {
        StubServer.respond = { request in
            Thread.sleep(forTimeInterval: 0.2)
            return .ok()
        }
        scheduler.delay = .seconds(3600)
        scheduler.schedule()
        let scheduler: BackupScheduler = self.scheduler
        let upload = Task {
            await scheduler.uploadIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(50))
        // A change arrives while the snapshot is being uploaded.
        scheduler.schedule()
        await upload.value
        XCTAssertEqual(backupUploads(), 1)
        XCTAssertTrue(preferences.backupNeeded, "the upload didn't include the newer change")
    }

    func testFinalBackupBeforeSigningOut() async throws {
        XCTAssertNil(scheduler.takeFinalBackup(), "no backup is needed yet")

        StubServer.respond = { request in
            return .ok()
        }
        scheduler.delay = .seconds(3600)
        scheduler.schedule()
        let finalBackup = try XCTUnwrap(scheduler.takeFinalBackup())
        XCTAssertFalse(preferences.backupNeeded)
        XCTAssertEqual(finalBackup.accessToken, "test-token")

        // The data is gone by the time it's uploaded.
        try accountStore.delete()
        await scheduler.upload(finalBackup)
        XCTAssertEqual(backupUploads(), 1)
        XCTAssertEqual(StubServer.requests.first?.headers["X-Oscar-Access-Token"], "test-token")
    }

    func testDiscardPendingStopsTheUpload() async throws {
        StubServer.respond = { request in
            return .ok()
        }
        scheduler.schedule()
        scheduler.discardPending()
        XCTAssertFalse(preferences.backupNeeded)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(StubServer.requests.count, 0)
    }
}
