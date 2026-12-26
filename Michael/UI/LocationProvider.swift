import CoreLocation

/// LocationProvider delivers location fixes while the map is on screen.
///
/// Background monitoring (significant changes and visits) is in
/// BackgroundLocation; this provider runs only while started.
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    /// OnLocation is called with every new fix.
    var onLocation: ((CLLocation) -> Void)?
    /// OnAuthorizationChange is called when the user grants or denies
    /// location access.
    var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
    }

    var authorizationStatus: CLAuthorizationStatus {
        return manager.authorizationStatus
    }

    /// Start asks for permission the first time, then starts updates.
    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    private var backgroundSession: CLBackgroundActivitySession?

    /// SetContinuous turns continuous location on or off. While it is on
    /// (during a timed share), updates keep coming in the background, even
    /// when the device doesn't move, and iOS shows the location indicator.
    func setContinuous(_ continuous: Bool) {
        if continuous {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            manager.distanceFilter = kCLDistanceFilterNone
            // iOS would otherwise pause updates while the device is still,
            // and paused updates don't resume by themselves.
            manager.pausesLocationUpdatesAutomatically = false
            if backgroundSession == nil {
                backgroundSession = CLBackgroundActivitySession()
            }
            manager.startUpdatingLocation()
        } else {
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            manager.pausesLocationUpdatesAutomatically = true
            manager.distanceFilter = 5
            if let backgroundSession = backgroundSession {
                backgroundSession.invalidate()
            }
            backgroundSession = nil
        }
    }

    /// RequestAlways asks to upgrade When In Use access to Always. iOS shows
    /// this prompt only once; after that the user must use Settings.
    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let onLocation = onLocation else {
            return
        }
        for location in locations {
            onLocation(location)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Errors such as a temporary loss of signal are reported here; the
        // manager keeps trying, so there is nothing to do.
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if let onAuthorizationChange = onAuthorizationChange {
            onAuthorizationChange(manager.authorizationStatus)
        }
    }
}
