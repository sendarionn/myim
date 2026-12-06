@preconcurrency import AppKit
import MapKit
import MyIMECore

/// The map panel of ⌥M: the search text, an `MKMapView`, and the point
/// chosen. It never becomes the key window, so the keys stay with the input
/// target and the input method; the map takes the mouse and the trackpad.
/// A click on the map, not the end of a drag or a pinch, chooses a point.
/// Nothing of a search, its places or the point is kept after it closes;
/// only the region shown is remembered in memory for the next time
final class MapPanelController: NSObject, MKMapViewDelegate, NSGestureRecognizerDelegate {
    static let size = NSSize(width: 400, height: 400)
    /// All of Japan, the first time
    private static let japan = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 36.5, longitude: 137.5),
        span: MKCoordinateSpan(latitudeDelta: 17, longitudeDelta: 19)
    )
    private static var lastRegion: MKCoordinateRegion?

    private let panel: PassiveInputPanel
    private let mapView = MKMapView()
    private let searchLabel = NSTextField(labelWithString: "")
    private let selectionLabel = NSTextField(labelWithString: "")
    private let selectionPin = MKPointAnnotation()
    private var placeAnnotations: [MKPointAnnotation] = []
    private var search: MKLocalSearch?
    private var outsideMonitor: Any?

    /// A point clicked on the map
    var onSelectPoint: ((MapCoordinate) -> Void)?
    /// The pin of a place found, by its position in the places shown
    var onSelectPlace: ((Int) -> Void)?
    var onOutsideClick: (() -> Void)?

    override init() {
        panel = PassiveInputPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.applyInputPanelStyle()
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary]

        mapView.delegate = self
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.showsZoomControls = true
        let click = NSClickGestureRecognizer(target: self, action: #selector(mapClicked(_:)))
        click.delegate = self
        mapView.addGestureRecognizer(click)

        for label in [searchLabel, selectionLabel] {
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        selectionLabel.textColor = .secondaryLabelColor
        mapView.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        content.addSubview(searchLabel)
        content.addSubview(mapView)
        content.addSubview(selectionLabel)
        let padding = InputPanelPositioning.outerPadding
        NSLayoutConstraint.activate([
            searchLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: padding),
            searchLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            searchLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            searchLabel.heightAnchor.constraint(equalToConstant: 18),
            mapView.topAnchor.constraint(equalTo: searchLabel.bottomAnchor, constant: 6),
            mapView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            selectionLabel.topAnchor.constraint(equalTo: mapView.bottomAnchor, constant: 6),
            selectionLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            selectionLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            selectionLabel.heightAnchor.constraint(equalToConstant: 18),
            selectionLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -padding)
        ])
        panel.contentView = content
    }

    var isVisible: Bool { panel.isVisible }
    var visibleFrame: NSRect? { panel.isVisible ? panel.frame : nil }

    /// Coordinates shown for a point without a name
    static func label(for coordinate: MapCoordinate) -> String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"),
               coordinate.latitude, coordinate.longitude)
    }

    /// Opens near the input position, where the other panels open
    func show(near anchorFrame: NSRect, avoiding avoidedFrames: [NSRect]) {
        place(near: anchorFrame, avoiding: avoidedFrames)
        mapView.setRegion(Self.lastRegion ?? Self.japan, animated: false)
        panel.orderFrontRegardless()
        startOutsideClickMonitoring()
    }

    /// Moves it off the conversion panels opened while the text is typed
    func place(near anchorFrame: NSRect, avoiding avoidedFrames: [NSRect]) {
        let frame = InputPanelPositioning.placement(
            anchorFrame: anchorFrame,
            avoidedFrames: avoidedFrames,
            panelSize: Self.size
        ).frame
        if frame != panel.frame {
            panel.setFrame(frame, display: panel.isVisible)
        }
    }

    /// The search text, and the point chosen as its name or coordinates,
    /// or how the search went
    func update(searchText: String, selection: MapCoordinate?, status: String) {
        searchLabel.stringValue = searchText
        selectionLabel.stringValue = status
        if let selection {
            selectionPin.coordinate = CLLocationCoordinate2D(
                latitude: selection.latitude,
                longitude: selection.longitude
            )
            if !mapView.annotations.contains(where: { $0 === selectionPin }) {
                mapView.addAnnotation(selectionPin)
            }
        } else {
            mapView.removeAnnotation(selectionPin)
        }
    }

    /// The places of a search, shown together
    func showPlaces(_ places: [MapPlace]) {
        mapView.removeAnnotations(placeAnnotations)
        placeAnnotations = places.map { place in
            let annotation = MKPointAnnotation()
            annotation.coordinate = CLLocationCoordinate2D(
                latitude: place.coordinate.latitude,
                longitude: place.coordinate.longitude
            )
            annotation.title = place.name
            return annotation
        }
        mapView.addAnnotations(placeAnnotations)
        if !placeAnnotations.isEmpty {
            mapView.showAnnotations(placeAnnotations, animated: false)
        }
    }

    /// Searches Apple's map service for the text, near the region shown;
    /// sent only when Return asks for it. The earlier search is cancelled
    func search(
        _ text: String,
        completion: @escaping (Result<[MapPlace], Error>) -> Void
    ) {
        search?.cancel()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = mapView.region
        let search = MKLocalSearch(request: request)
        self.search = search
        search.start { response, error in
            if let error {
                completion(.failure(error))
                return
            }
            let places = (response?.mapItems ?? []).compactMap { item -> MapPlace? in
                let coordinate = item.placemark.coordinate
                guard let point = MapCoordinate(
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                ) else { return nil }
                return MapPlace(name: item.name ?? "", address: Self.address(of: item),
                                coordinate: point)
            }
            completion(.success(places))
        }
    }

    /// The address as the map service gives it on one line, with nothing
    /// asked of it again
    private static func address(of item: MKMapItem) -> String? {
        if #available(macOS 26, *) {
            return item.address?.fullAddress
        }
        return item.placemark.title
    }

    func hide() {
        search?.cancel()
        search = nil
        stopOutsideClickMonitoring()
        if panel.isVisible {
            Self.lastRegion = mapView.region
        }
        mapView.removeAnnotations(mapView.annotations)
        placeAnnotations = []
        searchLabel.stringValue = ""
        selectionLabel.stringValue = ""
        panel.orderOut(nil)
    }

    // MARK: Choosing

    /// A click on an annotation selects it through the delegate instead
    func gestureRecognizer(
        _ gestureRecognizer: NSGestureRecognizer,
        shouldAttemptToRecognizeWith event: NSEvent
    ) -> Bool {
        let point = mapView.convert(event.locationInWindow, from: nil)
        var view = mapView.hitTest(mapView.convert(point, to: mapView.superview))
        while let current = view, current !== mapView {
            if current is MKAnnotationView { return false }
            view = current.superview
        }
        return true
    }

    @objc private func mapClicked(_ recognizer: NSClickGestureRecognizer) {
        let point = recognizer.location(in: mapView)
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        guard let chosen = MapCoordinate(
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        ) else { return }
        onSelectPoint?(chosen)
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation as? MKPointAnnotation,
              annotation !== selectionPin else { return }
        mapView.deselectAnnotation(annotation, animated: false)
        // The pin itself, not its point, so places at one point stay apart
        guard let index = placeAnnotations.firstIndex(where: { $0 === annotation })
        else { return }
        onSelectPlace?(index)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard annotation === selectionPin else {
            guard annotation is MKPointAnnotation else { return nil }
            // A place found stays shown, also over the map's own landmark of
            // the same place, so it can be chosen again
            let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            view.displayPriority = .required
            return view
        }
        let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
        view.markerTintColor = .controlAccentColor
        // Over the place's own pin when a place found is chosen
        view.displayPriority = .required
        view.zPriority = .max
        return view
    }

    // MARK: Closing

    /// A click in another application closes the panel; clicks on myim's
    /// own panels are not seen here
    private func startOutsideClickMonitoring() {
        stopOutsideClickMonitoring()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.onOutsideClick?() }
        }
    }

    private func stopOutsideClickMonitoring() {
        if let outsideMonitor {
            NSEvent.removeMonitor(outsideMonitor)
            self.outsideMonitor = nil
        }
    }
}
