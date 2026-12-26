import XCTest
@testable import Michael

/// Tests of the timed share's rules and of the link Lucille reads.
final class TimedShareTests: XCTestCase {
    private let minute: Int64 = 60_000

    override func setUpWithError() throws {
        try Sodium.initialize()
    }

    func testAddedTimeSteps() {
        XCTAssertEqual(TimedShare.addedTime(remainingMillis: 30 * minute + 30_000), 10 * minute)
        XCTAssertEqual(TimedShare.addedTime(remainingMillis: 19 * minute), 5 * minute)
        XCTAssertEqual(TimedShare.addedTime(remainingMillis: 59 * minute), 10 * minute)
        XCTAssertEqual(TimedShare.addedTime(remainingMillis: 60 * minute), 60 * minute)
    }

    func testRemovedTimeSteps() {
        XCTAssertNil(TimedShare.removedTime(remainingMillis: minute))
        XCTAssertNil(TimedShare.removedTime(remainingMillis: 30_000))
        XCTAssertEqual(TimedShare.removedTime(remainingMillis: 5 * minute), minute)
        XCTAssertEqual(TimedShare.removedTime(remainingMillis: 10 * minute + 1), 5 * minute)
        XCTAssertEqual(TimedShare.removedTime(remainingMillis: 20 * minute + 1), 10 * minute)
        XCTAssertEqual(TimedShare.removedTime(remainingMillis: 60 * minute + 1), 30 * minute)
        XCTAssertEqual(TimedShare.removedTime(remainingMillis: 120 * minute + 1), 60 * minute)
    }

    func testLinkMatchesGeorgeFormat() throws {
        let share = TimedShare(publicKey: Data(repeating: 1, count: 32), secretKey: Data(repeating: 0xab, count: 32),
                               boxID: Data(repeating: 0x0c, count: 16), startMillis: 0, endMillis: 1)
        let link = share.link(username: "alice", userID: Data(repeating: 0x7f, count: 16))
        XCTAssertEqual(link, "https://locationshare.zood.xyz/#u=alice&k=" + String(repeating: "ab", count: 32)
                       + "&b=" + String(repeating: "0c", count: 16) + "&i=" + String(repeating: "7f", count: 16))
    }

    func testNewShareKeysMatch() throws {
        let share = TimedShare.new(nowMillis: 1000, durationMillis: 30 * minute)
        XCTAssertEqual(share.endMillis, 1000 + 30 * minute)
        XCTAssertEqual(share.boxID.count, 16)

        // A location boxed to the share's public key opens with the secret
        // key from the link, as Lucille does.
        let sender = Sodium.generateKeyPair()
        let sealed = try Sodium.publicKeyEncrypt(message: Data("x".utf8), receiverPublicKey: share.publicKey, senderSecretKey: sender.secretKey)
        let opened = try Sodium.publicKeyDecrypt(cipherText: sealed.cipherText, nonce: sealed.nonce, senderPublicKey: sender.publicKey, receiverSecretKey: share.secretKey)
        XCTAssertEqual(opened, Data("x".utf8))
    }

    func testStoreRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = TimedShareStore(fileURL: directory.appendingPathComponent("timed-share.json"))
        XCTAssertNil(try store.load())
        let share = TimedShare.new(nowMillis: 5, durationMillis: minute)
        try store.save(share)
        XCTAssertEqual(try store.load(), share)
        try store.delete()
        XCTAssertNil(try store.load())
    }
}
