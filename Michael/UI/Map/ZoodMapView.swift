import MapLibre
import SwiftUI

/// A MapMarker is an image drawn at a location on the map, with an optional
/// accuracy circle under it.
struct MapMarker: Equatable {
    var id: String
    var latitude: Double
    var longitude: Double
    var accuracyMeters: Double
    var showsAccuracy: Bool
    var accuracyOpacity: Double     // 0.19 for a friend, 0.5 for the user
    var imageName: String           // changes when the image changes
    var image: UIImage
}

/// ZoodMapView shows the Zood map style (light or dark, following the color
/// scheme), markers, and carries out camera commands.
struct ZoodMapView: UIViewRepresentable {
    var markers: [MapMarker]
    var cameraCommand: CameraCommand?
    var initialCamera: MapModel.SavedCamera?
    var onMarkerTap: (String) -> Void
    var onMapTap: () -> Void
    var onUserGesture: () -> Void
    var onCameraIdle: (MapModel.SavedCamera) -> Void

    @Environment(\.colorScheme) private var colorScheme

    static let lightStyleURL = URL(string: "https://www.zood.xyz/static/map-style.json")!
    static let darkStyleURL = URL(string: "https://www.zood.xyz/static/map-style-dark.json")!

    private var styleURL: URL {
        if colorScheme == .dark {
            return ZoodMapView.darkStyleURL
        }
        return ZoodMapView.lightStyleURL
    }

    func makeCoordinator() -> MapCoordinator {
        return MapCoordinator()
    }

    func makeUIView(context: Context) -> MLNMapView {
        let mapView = MLNMapView(frame: CGRect.zero, styleURL: styleURL)
        mapView.delegate = context.coordinator
        mapView.compassViewPosition = .bottomLeft
        mapView.compassViewMargins = CGPoint(x: 12, y: 160)
        if let camera = initialCamera {
            mapView.setCenter(CLLocationCoordinate2D(latitude: camera.latitude, longitude: camera.longitude),
                              zoomLevel: camera.zoom, direction: camera.bearing, animated: false)
        }

        // A single tap selects a marker or clears the selection. It waits
        // for MapLibre's double tap (zoom) to fail.
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(MapCoordinator.handleTap(_:)))
        for recognizer in mapView.gestureRecognizers ?? [] {
            if let doubleTap = recognizer as? UITapGestureRecognizer, doubleTap.numberOfTapsRequired == 2 {
                tap.require(toFail: doubleTap)
            }
        }
        mapView.addGestureRecognizer(tap)
        context.coordinator.mapView = mapView
        return mapView
    }

    func updateUIView(_ mapView: MLNMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onMarkerTap = onMarkerTap
        coordinator.onMapTap = onMapTap
        coordinator.onUserGesture = onUserGesture
        coordinator.onCameraIdle = onCameraIdle

        if mapView.styleURL != styleURL {
            mapView.styleURL = styleURL
        }
        coordinator.setMarkers(markers)
        if let command = cameraCommand {
            coordinator.perform(command)
        }
    }
}

/// MapCoordinator keeps the MapLibre sources and layers that draw markers,
/// animates marker movement, and reports taps and camera changes.
///
/// A style change discards every source, layer and image, so they are added
/// again each time a style finishes loading.
final class MapCoordinator: NSObject, MLNMapViewDelegate {
    private static let markerSourceID = "zood-markers"
    private static let markerLayerID = "zood-markers"
    private static let accuracySourceID = "zood-accuracy"
    private static let accuracyLayerID = "zood-accuracy"

    weak var mapView: MLNMapView?
    var onMarkerTap: ((String) -> Void)?
    var onMapTap: (() -> Void)?
    var onUserGesture: (() -> Void)?
    var onCameraIdle: ((MapModel.SavedCamera) -> Void)?

    private var markers: [MapMarker] = []
    /// The positions markers are drawn at, which trail their targets while
    /// a movement animation runs.
    private var drawnPositions: [String: CLLocationCoordinate2D] = [:]
    private var animation: Task<Void, Never>?
    private var lastCommandID = 0
    private var isFlying = false
    /// Flight counts fly-tos, so the end of one that a newer fly-to
    /// interrupted isn't taken as the end of the newer one.
    private var flight = 0
    /// FollowAfterFlying is the latest follow position that arrived during
    /// a fly-to, which it would have cut short.
    private var followAfterFlying: CLLocationCoordinate2D?

    func setMarkers(_ newMarkers: [MapMarker]) {
        if newMarkers == markers {
            return
        }
        markers = newMarkers

        // Markers that moved slide to their new position over 500 ms. New
        // markers appear in place.
        var moved = false
        for marker in newMarkers {
            if let drawn = drawnPositions[marker.id] {
                if drawn.latitude != marker.latitude || drawn.longitude != marker.longitude {
                    moved = true
                }
            } else {
                drawnPositions[marker.id] = CLLocationCoordinate2D(latitude: marker.latitude, longitude: marker.longitude)
            }
        }
        if moved {
            animateMovement()
        } else {
            draw()
        }
    }

    private func animateMovement() {
        if let animation = animation {
            animation.cancel()
        }
        let starts = drawnPositions
        animation = Task {
            let steps = 30
            for step in 1...steps {
                do {
                    try await Task.sleep(for: .milliseconds(16))
                } catch {
                    return
                }
                let fraction = easeInOut(Double(step) / Double(steps))
                for marker in markers {
                    guard let start = starts[marker.id] else {
                        continue
                    }
                    let latitude = start.latitude + (marker.latitude - start.latitude) * fraction
                    let longitude = start.longitude + (marker.longitude - start.longitude) * fraction
                    drawnPositions[marker.id] = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                }
                draw()
            }
        }
    }

    func perform(_ command: CameraCommand) {
        guard let mapView = mapView, command.id != lastCommandID else {
            return
        }
        lastCommandID = command.id
        let center = CLLocationCoordinate2D(latitude: command.latitude, longitude: command.longitude)
        switch command.kind {
        case .flyTo:
            flight += 1
            let thisFlight = flight
            isFlying = true
            followAfterFlying = nil
            mapView.setCenter(center, zoomLevel: max(mapView.zoomLevel, 15), direction: 0, animated: true) { [weak self] in
                self?.flyToEnded(thisFlight)
            }
        case .follow:
            if isFlying {
                followAfterFlying = center
            } else {
                follow(center)
            }
        }
    }

    private func flyToEnded(_ endedFlight: Int) {
        if endedFlight != flight {
            return
        }
        isFlying = false
        if let center = followAfterFlying {
            followAfterFlying = nil
            follow(center)
        }
    }

    private func follow(_ center: CLLocationCoordinate2D) {
        guard let mapView = mapView else {
            return
        }
        let camera = mapView.camera
        camera.centerCoordinate = center
        mapView.setCamera(camera, withDuration: 0.1, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
    }

    // MARK: - MLNMapViewDelegate

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        let accuracySource = MLNShapeSource(identifier: MapCoordinator.accuracySourceID, shape: nil, options: nil)
        style.addSource(accuracySource)
        let accuracyLayer = MLNFillStyleLayer(identifier: MapCoordinator.accuracyLayerID, source: accuracySource)
        accuracyLayer.fillColor = NSExpression(forConstantValue: UIColor(red: 0x32 / 255.0, green: 0xb6 / 255.0, blue: 0xf4 / 255.0, alpha: 1))
        accuracyLayer.fillOpacity = NSExpression(forKeyPath: "opacity")
        style.addLayer(accuracyLayer)

        let markerSource = MLNShapeSource(identifier: MapCoordinator.markerSourceID, shape: nil, options: nil)
        style.addSource(markerSource)
        let markerLayer = MLNSymbolStyleLayer(identifier: MapCoordinator.markerLayerID, source: markerSource)
        markerLayer.iconImageName = NSExpression(forKeyPath: "image")
        markerLayer.iconAllowsOverlap = NSExpression(forConstantValue: true)
        markerLayer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        style.addLayer(markerLayer)

        draw()
    }

    func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
        let gestures: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom, .gestureTilt]
        if reason.intersection(gestures).isEmpty {
            return
        }
        followAfterFlying = nil
        if let onUserGesture = onUserGesture {
            onUserGesture()
        }
    }

    func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
        guard let onCameraIdle = onCameraIdle else {
            return
        }
        let center = mapView.centerCoordinate
        onCameraIdle(MapModel.SavedCamera(latitude: center.latitude, longitude: center.longitude, zoom: mapView.zoomLevel, bearing: mapView.direction))
    }

    @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard let mapView = mapView else {
            return
        }
        let point = recognizer.location(in: mapView)
        let features = mapView.visibleFeatures(at: point, styleLayerIdentifiers: [MapCoordinator.markerLayerID])
        for feature in features {
            if let id = feature.attribute(forKey: "id") as? String, let onMarkerTap = onMarkerTap {
                onMarkerTap(id)
                return
            }
        }
        if let onMapTap = onMapTap {
            onMapTap()
        }
    }

    // MARK: - Drawing

    private func draw() {
        guard let style = mapView?.style,
              let markerSource = style.source(withIdentifier: MapCoordinator.markerSourceID) as? MLNShapeSource,
              let accuracySource = style.source(withIdentifier: MapCoordinator.accuracySourceID) as? MLNShapeSource else {
            return
        }

        var points: [MLNPointFeature] = []
        var circles: [MLNPolygonFeature] = []
        for marker in markers {
            if style.image(forName: marker.imageName) == nil {
                style.setImage(marker.image, forName: marker.imageName)
            }
            var position = CLLocationCoordinate2D(latitude: marker.latitude, longitude: marker.longitude)
            if let drawn = drawnPositions[marker.id] {
                position = drawn
            }

            let point = MLNPointFeature()
            point.coordinate = position
            point.attributes = ["image": marker.imageName, "id": marker.id]
            points.append(point)

            if marker.showsAccuracy && marker.accuracyMeters > 0 {
                let circle = accuracyCircle(latitude: position.latitude, longitude: position.longitude, radiusMeters: marker.accuracyMeters)
                circle.attributes = ["opacity": marker.accuracyOpacity]
                circles.append(circle)
            }
        }
        markerSource.shape = MLNShapeCollectionFeature(shapes: points)
        accuracySource.shape = MLNShapeCollectionFeature(shapes: circles)
    }
}

/// EaseInOut returns the eased progress for linear progress t in 0...1.
private func easeInOut(_ t: Double) -> Double {
    if t < 0.5 {
        return 2 * t * t
    }
    return 1 - pow(-2 * t + 2, 2) / 2
}

/// AccuracyCircle returns a 64-sided polygon that approximates a circle of
/// radiusMeters on the ground around a point. Drawing a polygon keeps the
/// circle the right size at every zoom level and latitude without
/// recomputing a pixel radius as the camera moves.
private func accuracyCircle(latitude: Double, longitude: Double, radiusMeters: Double) -> MLNPolygonFeature {
    let earthRadius = 6371008.8
    let angularDistance = radiusMeters / earthRadius
    let lat1 = latitude * Double.pi / 180
    let lon1 = longitude * Double.pi / 180

    var coordinates: [CLLocationCoordinate2D] = []
    let sides = 64
    for i in 0...sides {
        let bearing = Double(i) * 2 * Double.pi / Double(sides)
        let lat2 = asin(sin(lat1) * cos(angularDistance) + cos(lat1) * sin(angularDistance) * cos(bearing))
        let lon2 = lon1 + atan2(sin(bearing) * sin(angularDistance) * cos(lat1), cos(angularDistance) - sin(lat1) * sin(lat2))
        coordinates.append(CLLocationCoordinate2D(latitude: lat2 * 180 / Double.pi, longitude: lon2 * 180 / Double.pi))
    }
    return MLNPolygonFeature(coordinates: coordinates, count: UInt(coordinates.count))
}

/// MyLocationDot draws the user's position marker as a white circle with a
/// soft shadow and a Zood blue center.
func myLocationDot() -> UIImage {
    let size = CGSize(width: 28, height: 28)
    let renderer = UIGraphicsImageRenderer(size: size)
    return renderer.image { context in
        let cg = context.cgContext
        cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor(white: 0, alpha: 0.2).cgColor)
        UIColor.white.setFill()
        cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 24, height: 24))
        cg.setShadow(offset: CGSize.zero, blur: 0, color: nil)
        uiColor(rgb: 0x5CD1FF).setFill()
        cg.fillEllipse(in: CGRect(x: 9, y: 9, width: 10, height: 10))
    }
}
