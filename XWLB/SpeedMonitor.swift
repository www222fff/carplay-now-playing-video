import CoreLocation

/// 只用来读速度。播放期间在后台（锁屏）也持续更新，否则行驶时无法自动停画面。
final class SpeedMonitor: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var running = false
    var onSpeed: ((_ speed: Double, _ accuracy: Double, _ time: Date) -> Void)?
    var onAuthorization: ((Bool) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    func start() {
        running = true
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        beginIfAllowed()
    }

    private func beginIfAllowed() {
        guard running, authorized else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthorization?(authorized)
        beginIfAllowed()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for location in locations where location.speed >= 0 && -location.timestamp.timeIntervalSinceNow < 10 {
            onSpeed?(location.speed, location.speedAccuracy, location.timestamp)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
