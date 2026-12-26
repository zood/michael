import Foundation
@testable import Michael

/// TemporaryAccountStore returns an AccountStore whose file is in a new
/// temporary directory, so tests never touch the app's signed-in account.
func temporaryAccountStore() -> AccountStore {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    // If the directory can't be created, saving fails and so does the test.
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return AccountStore(fileURL: directory.appendingPathComponent("account.json"))
}
