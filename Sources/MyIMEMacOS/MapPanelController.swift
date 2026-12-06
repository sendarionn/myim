@preconcurrency import AppKit
import MapKit
import MyIMECore

/// The map panel of ⌥M: an `MKMapView` over the whole panel, with a short
/// note over it only while searching or when nothing was found; the search
/// text is seen in the input position. It never becomes the key window, so the keys stay with the input
/// target and the input method; the map takes the mouse and the trackpad.
/// The places found are there to check the search text; choosing one, or
/// clicking anywhere on the map, never changes what is inserted. Nothing of
/// a search or its places is kept after it closes; only the region shown is
/// remembered in memory for the next time
final class MapPanelController: NSObject, MKMapViewDelegate {
    static let size = NSSize(width: 400, height: 400)
    /// All of Japan, the first time
    private static let japan = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 36.5, longitude: 137.5),
        span: MKCoordinateSpan(latitudeDelta: 17, longitudeDelta: 19)
    )
    private static var lastRegion: MKCoordinateRegion?

    private let panel: PassiveInputPanel
    private let mapView = MKMapView()
    private let noteLabel = NSTextField(labelWithString: "")
    private let noteBackground = NSVisualEffectView()
    private let selectionPin = MKPointAnnotation()
    private var placeAnnotations: [MKPointAnnotation] = []
    private var search: MKLocalSearch?
    private var outsideMonitor: Any?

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

        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteBackground.material = .hudWindow
        noteBackground.blendingMode = .withinWindow
        noteBackground.state = .active
        noteBackground.wantsLayer = true
        noteBackground.layer?.cornerRadius = 6
        noteBackground.translatesAutoresizingMaskIntoConstraints = false
        noteBackground.isHidden = true
        noteBackground.addSubview(noteLabel)
        mapView.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
        content.addSubview(mapView)
        // At the top, off the attribution and the zoom buttons at the bottom
        content.addSubview(noteBackground)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: content.topAnchor),
            mapView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            mapView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            noteBackground.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            noteBackground.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            noteBackground.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -16),
            noteLabel.topAnchor.constraint(equalTo: noteBackground.topAnchor, constant: 4),
            noteLabel.bottomAnchor.constraint(equalTo: noteBackground.bottomAnchor, constant: -4),
            noteLabel.leadingAnchor.constraint(equalTo: noteBackground.leadingAnchor, constant: 8),
            noteLabel.trailingAnchor.constraint(equalTo: noteBackground.trailingAnchor, constant: -8)
        ])
        panel.contentView = content
    }

    var isVisible: Bool { panel.isVisible }
    var visibleFrame: NSRect? { panel.isVisible ? panel.frame : nil }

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

    /// The place chosen, and the note over the map; nil hides the note
    func update(selection: MapCoordinate?, note: String?) {
        noteLabel.stringValue = note ?? ""
        noteBackground.isHidden = note?.isEmpty ?? true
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

    /// Searches Apple's map service for the text, with all of Japan as the
    /// hint whatever the map shows, so earlier results or moving the map do
    /// not change what a term finds; places abroad are not shut out. The
    /// earlier search is cancelled
    func search(
        _ text: String,
        completion: @escaping (Result<[MapPlace], Error>) -> Void
    ) {
        search?.cancel()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = Self.japan
        let search = MKLocalSearch(request: request)
        self.search = search
        search.start { response, error in
            if let error {
                // Nothing found comes as an error; it is not a failure
                if (error as? MKError)?.code == .placemarkNotFound {
                    completion(.success([]))
                } else {
                    completion(.failure(error))
                }
                return
            }
            let places = (response?.mapItems ?? []).compactMap { item -> MapPlace? in
                let coordinate = item.placemark.coordinate
                guard let point = MapCoordinate(
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                ) else { return nil }
                return MapPlace(name: item.name ?? "", coordinate: point)
            }
            completion(.success(places))
        }
    }

    /// The search under way is no longer wanted
    func cancelSearch() {
        search?.cancel()
        search = nil
    }

    func hide() {
        cancelSearch()
        stopOutsideClickMonitoring()
        if panel.isVisible {
            Self.lastRegion = mapView.region
        }
        mapView.removeAnnotations(mapView.annotations)
        placeAnnotations = []
        noteLabel.stringValue = ""
        noteBackground.isHidden = true
        panel.orderOut(nil)
    }

    // MARK: Choosing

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
