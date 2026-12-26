import UIKit

final class BackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    /// Begin starts a background task, which the caller ends with end.
    static func begin(named name: String) -> BackgroundTask {
        let task = BackgroundTask()
        task.identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            task.end()
        }
        return task
    }

    /// Run executes work inside a new background task.
    static func run(named name: String, _ work: @escaping @MainActor () async -> Void) {
        let task = begin(named: name)
        Task {
            await work()
            task.end()
        }
    }

    /// Must be called at the end of every task.
    func end() {
        if identifier == .invalid {
            return
        }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
