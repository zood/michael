import CoreLocation

/// LocationRefresher takes a single location fix in the background, for
/// background app refresh (AppModel.refreshLocation).
final class LocationRefresher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Fix returns the current location, or nil when there's no Always
    /// permission or no fix could be had. Cancelling the calling task gives
    /// up on the fix.
    func fix() async -> CLLocation? {
        if manager.authorizationStatus != .authorizedAlways || waiting != nil {
            return nil
        }
        return await withTaskCancellationHandler {
            return await withCheckedContinuation { continuation in
                waiting = continuation
                manager.allowsBackgroundLocationUpdates = true
                manager.requestLocation()
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(nil)
            }
        }
    }

    private func finish(_ location: CLLocation?) {
        guard let waiting = waiting else {
            return
        }
        self.waiting = nil
        manager.allowsBackgroundLocationUpdates = false
        waiting.resume(returning: location)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}
