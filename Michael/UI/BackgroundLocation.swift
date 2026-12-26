import CoreLocation

/// BackgroundLocation shares the user's location while the app isn't on
/// screen.
///
/// With Always permission it monitors significant location changes (about
/// 500 meters) and visits (arriving at and leaving places). iOS delivers
/// these to the app even after it was terminated, relaunching it in the
/// background, so monitoring starts again at every launch.
///
/// Monitoring runs only between start and stop, which the app calls while
/// someone is signed in, and only with Always permission.
final class BackgroundLocation: NSObject, CLLocationManagerDelegate {
    private let uploader: LocationUploader
    private let manager = CLLocationManager()
    /// IsWanted is true between start and stop.
    private var isWanted = false
    private var isMonitoring = false

    /// OnLocationPushToken receives the token oscar uses to wake the location
    /// push extension, each time monitoring starts.
    var onLocationPushToken: ((Data) -> Void)?

    init(uploader: LocationUploader) {
        self.uploader = uploader
        super.init()
        manager.delegate = self
    }

    /// Start begins monitoring for the signed-in user, once they allow
    /// Always.
    func start() {
        isWanted = true
        startIfAllowed()
    }

    /// Stop ends monitoring, for signing out. It tells CoreLocation even
    /// when this launch didn't start monitoring, because monitoring started
    /// by an earlier launch keeps running after the app quits.
    func stop() {
        isWanted = false
        stopMonitoring()
    }

    private func startIfAllowed() {
        if !isWanted || isMonitoring || manager.authorizationStatus != .authorizedAlways {
            return
        }
        isMonitoring = true
        manager.startMonitoringSignificantLocationChanges()
        manager.startMonitoringVisits()
        manager.startMonitoringLocationPushes { @Sendable [weak self] token, error in
            Task { @MainActor in
                self?.locationPushesStarted(token: token, error: error)
            }
        }
        DebugLog.write("background: monitoring significant changes and visits")
    }

    private func stopMonitoring() {
        isMonitoring = false
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopMonitoringVisits()
        manager.stopMonitoringLocationPushes()
    }

    private func locationPushesStarted(token: Data?, error: Error?) {
        guard let token = token else {
            DebugLog.write("location push: not available: \(String(describing: error))")
            return
        }
        if let onLocationPushToken = onLocationPushToken {
            onLocationPushToken(token)
        }
    }

    /// LocationManagerDidChangeAuthorization runs when the permission
    /// changes, and also whenever the manager is created, which is at every
    /// launch, signed in or not.
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedAlways {
            startIfAllowed()
        } else if isMonitoring {
            stopMonitoring()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else {
            return
        }
        DebugLog.write("background: significant change")
        upload(makeFix(location))
    }

    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        // A visit's coordinate is the place; its time is the arrival, or
        // the departure when the user left.
        var date = visit.arrivalDate
        if visit.departureDate != Date.distantFuture {
            date = visit.departureDate
        }
        if date == Date.distantPast {
            date = Date()
        }
        DebugLog.write("background: visit")
        let fix = LocationFix(latitude: visit.coordinate.latitude, longitude: visit.coordinate.longitude,
                              timeMillis: Int64(date.timeIntervalSince1970 * 1000),
                              accuracy: visit.horizontalAccuracy, speed: nil, bearing: nil)
        upload(fix)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Monitoring continues; nothing to do.
    }

    /// Upload sends a fix inside a background task, so the request finishes
    /// even though iOS woke the app only for this event.
    private func upload(_ fix: LocationFix) {
        let uploader = self.uploader
        let battery = currentBatteryState()
        BackgroundTask.run(named: "location upload") {
            let uploaded = await uploader.upload(fix, battery: battery)
            if uploaded {
                DebugLog.write("background: location uploaded")
            }
        }
    }
}
