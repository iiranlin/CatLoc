import MapKit
import SwiftUI

struct MapHomeView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var tunnel: TunnelController
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var mitm: MitmSessionCoordinator
    @EnvironmentObject private var feedback: CatLocFeedback

    let mode: LocationMode
    @Binding var selection: SavedPlace?
    @Binding var routeToLoad: SavedRoute?
    @Binding var importedGPX: URL?
    let focus: MapFocus?
    let openCoordinates: () -> Void

    @StateObject private var search = PlaceSearchCompleter()
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var routeStart: CLLocationCoordinate2D?
    @State private var routeEnd: CLLocationCoordinate2D?
    @State private var routeWaypoints: [CLLocationCoordinate2D] = []
    @State private var routeCoords: [CLLocationCoordinate2D] = []
    @State private var routeMapCoords: [CLLocationCoordinate2D] = []
    @State private var routeOptions = AccessoryRouteOptions()
    @State private var routeTask: Task<Void, Never>?
    @State private var isRouting = false
    @State private var showRouteSheet = false
    @State private var drawnPath: [CLLocationCoordinate2D] = []
    @State private var drawMode = false
    @State private var appendStroke = false
    @State private var cameraHeading = 0.0
    @State private var pinSelected = false
    @State private var isDraggingPin = false
    @State private var suppressNextMapTap = false
    @State private var dragCoordinate: CLLocationCoordinate2D?
    @State private var searchTask: Task<Void, Never>?
    private var mapStyle: MapStyle {
        switch accessory.mapStyle {
        case .hybrid: return .hybrid(elevation: .realistic)
        case .satellite: return .imagery(elevation: .realistic)
        case .standard: return .standard(elevation: .realistic)
        }
    }

    private var pin: CLLocationCoordinate2D? {
        if let dragCoordinate { return dragCoordinate }
        return selection.map { accessory.toMapCoordinate($0.coordinate) }
    }

    private var activePosition: CLLocationCoordinate2D? {
        if mode == .virtual { return session.simulated.map(accessory.toMapCoordinate) }
        if mode == .mitm {
            return mitm.isActive ? mitm.lastTarget.map { accessory.toMapCoordinate(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) } : nil
        }
        return accessory.snapshot.isRunning ? accessory.activeMapCoordinate : nil
    }

    private var routePath: [CLLocationCoordinate2D] {
        routeCoords.isEmpty ? drawnPath : routeCoords
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Keep Map inside the safe layout bounds so MapProxy.convert matches
            // finger position. Ignoring the safe area makes the tiles full-bleed but
            // shifts convert() upward by ~status-bar height.
            MapReader { proxy in
                Map(position: $position) {
                    UserAnnotation()

                    if let pin {
                        Annotation("", coordinate: pin, anchor: .bottom) {
                            MapDropPin(
                                selected: pinSelected,
                                isDragging: isDraggingPin,
                                onSelect: {
                                    searchFocused = false
                                    suppressNextMapTap = true
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                        pinSelected.toggle()
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        suppressNextMapTap = false
                                    }
                                },
                                onRemove: {
                                    suppressNextMapTap = true
                                    withAnimation {
                                        selection = nil
                                        pinSelected = false
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        suppressNextMapTap = false
                                    }
                                },
                                onDragBegan: {
                                    searchFocused = false
                                    suppressNextMapTap = true
                                    pinSelected = false
                                    isDraggingPin = true
                                },
                                onDragMoved: { globalPoint in
                                    if let coord = proxy.convert(globalPoint, from: .global) {
                                        dragCoordinate = coord
                                    }
                                },
                                onDragEnded: {
                                    if let dragCoordinate { selectMapCoordinate(dragCoordinate) }
                                    dragCoordinate = nil
                                    isDraggingPin = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                        suppressNextMapTap = false
                                    }
                                }
                            )
                        }
                    }
                    if let sim = activePosition {
                        Annotation(L("定位会话坐标"), coordinate: sim) {
                            ZStack {
                                Circle().fill(mode.accent.opacity(0.25)).frame(width: 44, height: 44)
                                if mode == .accessory, let location = accessory.movingLocation, location.speedKnots > 0 {
                                    Image(systemName: "location.north.fill")
                                        .font(.system(size: 21, weight: .semibold))
                                        .foregroundStyle(mode.accent)
                                        .rotationEffect(.degrees(location.courseDegrees - cameraHeading))
                                } else {
                                    Circle().fill(mode.accent).frame(width: 14, height: 14)
                                        .overlay(Circle().stroke(.white, lineWidth: 2))
                                }
                            }
                        }
                    }
                    if routeMapCoords.count > 1 {
                        MapPolyline(coordinates: routeMapCoords)
                            .stroke(mode.accent, lineWidth: 5)
                    }
                    if drawnPath.count > 1 {
                        MapPolyline(coordinates: drawnPath.map(accessory.toMapCoordinate))
                            .stroke(mode.accent.opacity(0.7), style: StrokeStyle(lineWidth: 4, dash: [6, 4]))
                    }
                }
                .mapStyle(mapStyle)
                .mapControlVisibility(.hidden)
                .onMapCameraChange { cameraHeading = $0.camera.heading }
                .onTapGesture { point in
                    searchFocused = false
                    guard !suppressNextMapTap, !isDraggingPin else { return }
                    pinSelected = false
                    placePin(at: point, proxy: proxy)
                }
                .overlay {
                    if mode == .accessory, drawMode {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { value in draw(at: value.location, proxy: proxy) }
                                .onEnded { _ in finishStroke() })
                    }
                }
            }
            .background(Color(uiColor: .systemBackground))

            topChrome
        }
        .onAppear {
            session.startLocationUpdates()
        }
        .onChange(of: focus?.id) { _, _ in
            if let focus { centerMap(on: focus.coordinate, meters: 1_200) }
        }
        .onChange(of: routeToLoad) { _, route in
            guard let route else { return }
            loadRoute(route.coordinates)
            routeOptions = route.options
            if mode == .accessory { accessory.restoreRoutePace(route) }
            routeToLoad = nil
        }
        .onChange(of: accessory.gcj02CorrectionEnabled) { _, _ in
            routeMapCoords = routeCoords.map(accessory.toMapCoordinate)
        }
        .onChange(of: mode) { _, _ in
            searchTask?.cancel()
            drawMode = false
            appendStroke = false
            drawnPath.removeAll()
            pinSelected = false
            dragCoordinate = nil
            isDraggingPin = false
            suppressNextMapTap = false

        }
        .onChange(of: importedGPX, initial: true) { _, url in
            guard let url else { return }
            importGPX(url)
            importedGPX = nil
        }
        .sheet(isPresented: $showRouteSheet) {
            RoutePlannerSheet(
                mode: mode,
                selectedCoordinate: selection?.coordinate,
                currentCoordinate: mode == .virtual ? session.simulated : (mode == .mitm ? mitm.lastTarget.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } : (accessory.snapshot.isRunning ? accessory.currentTarget.coordinate : nil)),
                start: $routeStart,
                end: $routeEnd,
                waypoints: $routeWaypoints,
                isRouting: $isRouting,
                options: $routeOptions,
                hasRoute: routePath.count > 1,
                hasDrawnRoute: drawnPath.count > 1,
                onBuild: buildRoadRoute,
                onPlay: playRoute,
                onImportGPX: importGPX,
                exportGPX: makeGPX,
                onSave: { name in
                    let travel = mode == .accessory ? accessory.travelMode : (mode == .mitm ? accessory.travelMode : session.travelMode)
                    session.saveRoute(name: name, coordinates: routePath, options: routeOptions,
                                      travelMode: travel, paceSeconds: mode == .accessory ? accessory.customPaceSeconds : nil)
                },
                onUseDrawn: {
                    cancelRouteBuild()
                    setRoute(RouteBuilder.sample(coordinates: drawnPath, every: 10))
                    drawnPath.removeAll()
                    drawMode = false
                }
            )
            .presentationDetents([.medium, .large])
            .catLocAlert(feedback)
        }
    }

    private func placePin(at point: CGPoint, proxy: MapProxy) {
        guard let coord = proxy.convert(point, from: .local) else { return }
        if mode == .virtual || mode == .mitm, drawMode {
            drawnPath.append(accessory.fromMapCoordinate(coord))
        } else {
            selectMapCoordinate(coord)
        }
    }

    private func draw(at point: CGPoint, proxy: MapProxy) {
        guard let mapCoordinate = proxy.convert(point, from: .local) else { return }
        let coordinate = accessory.fromMapCoordinate(mapCoordinate)
        if let last = drawnPath.last, MotionGeometry.distance(last, coordinate) < 2 { return }
        drawnPath.append(coordinate)
    }

    private func finishStroke() {
        defer {
            drawMode = false
            appendStroke = false
            drawnPath.removeAll()
        }
        guard drawnPath.count > 1 else { return }
        cancelRouteBuild()
        if appendStroke, let end = routeCoords.last, let first = drawnPath.first, let last = drawnPath.last {
            let beginDistance = MotionGeometry.distance(end, first)
            let endDistance = MotionGeometry.distance(end, last)
            guard min(beginDistance, endDistance) <= 50 else {
                feedback.show(L("请从现有路线终点附近开始续画。"))
                return
            }
            let extensionPoints = endDistance < beginDistance ? Array(drawnPath.reversed()) : drawnPath
            setRoute(routeCoords + extensionPoints)
        } else {
            if let first = drawnPath.first, let last = drawnPath.last,
               drawnPath.count > 8, MotionGeometry.distance(first, last) < 12 {
                drawnPath[drawnPath.count - 1] = first
            }
            setRoute(drawnPath)
        }
    }

    private var topChrome: some View {
        VStack(spacing: 10) {
            searchBar

            if !searchText.isEmpty && !search.results.isEmpty {
                searchResults
            }

            HStack(alignment: .center, spacing: 10) {
                mapChromeButtons
                Spacer(minLength: 0)
                locateButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
        .safeAreaPadding(.top, 8)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索地点", text: $searchText)
                .textInputAutocapitalization(.words)
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit {
                    searchFocused = false
                }
                .onChange(of: searchText) { _, value in
                    search.query = value
                }
            if searchFocused || !searchText.isEmpty {
                Button {
                    searchText = ""
                    search.query = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
            if searchFocused {
                Button("收起") {
                    searchFocused = false
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(mode.accent)
            }
        }
        .padding(12)
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(search.results.prefix(5), id: \.self) { item in
                Button {
                    select(completion: item)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if !item.subtitle.isEmpty {
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().opacity(0.3)
            }
        }
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var mapChromeButtons: some View {
        HStack(spacing: 1) {
            chromeIconButton("square.3.layers.3d", title: L("切换地图样式")) {
                switch accessory.mapStyle {
                case .standard: accessory.mapStyle = .hybrid
                case .hybrid: accessory.mapStyle = .satellite
                case .satellite: accessory.mapStyle = .standard
                }
            }
            chromeIconButton("number", title: L("输入坐标"), action: openCoordinates)
            chromeIconButton("point.topleft.down.to.point.bottomright.curvepath", title: L("路线与 GPX")) {
                showRouteSheet = true
            }
            if mode == .accessory, !drawMode, routeCoords.count > 1 {
                Menu {
                    Button("绘制新路线", systemImage: "pencil.tip") { drawMode = true }
                    Button("从终点续画", systemImage: "arrow.forward") {
                        appendStroke = true
                        drawMode = true
                    }
                } label: {
                    Image(systemName: "pencil.tip.crop.circle")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("绘制路线")
            } else {
                chromeIconButton(
                    drawMode ? "pencil.tip.crop.circle.badge.minus" : "pencil.tip.crop.circle",
                    title: drawMode ? L("取消绘制路线") : L("绘制路线")
                ) {
                    drawMode.toggle()
                    if !drawMode {
                        drawnPath.removeAll()
                        appendStroke = false
                    }
                }
            }

            if let selection {
                chromeIconButton("star.circle", title: L("收藏当前位置")) {
                    let name = session.suggestedFavoriteName(for: selection.coordinate, fallback: selection.name)
                    session.addFavorite(name: name, coordinate: selection.coordinate, altitude: selection.altitude)
                    feedback.show(L("当前位置已加入收藏。"))
                }
            }
        }
        .padding(3)
        .locusGlass(.regular, in: Capsule())
        .contentShape(Capsule())
    }

    private var locateButton: some View {
        Button {
            searchFocused = false
            goToCurrentLocation()
        } label: {
            Image(systemName: "location.fill")
                .font(.body.weight(.semibold))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .locusGlass(.interactive, in: Circle())
        .foregroundStyle(.primary)
        .contentShape(Circle())
        .accessibilityLabel("回到当前位置")
    }

    private func centerMap(on coordinate: CLLocationCoordinate2D, meters: CLLocationDistance) {
        position = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: meters, longitudinalMeters: meters))
    }

    private func goToCurrentLocation() {
        withAnimation(.easeInOut(duration: 0.3)) {
            if let coordinate = activePosition ?? session.realCoordinate.map(accessory.toMapCoordinate) {
                centerMap(on: coordinate, meters: 900)
            } else {
                position = .userLocation(followsHeading: false, fallback: .automatic)
            }
        }
    }

    private func chromeIconButton(_ systemName: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(title)
    }

    private func selectMapCoordinate(_ coordinate: CLLocationCoordinate2D, name: String? = nil) {
        let wgs = accessory.fromMapCoordinate(coordinate)
        selection = SavedPlace(name: name ?? "", latitude: wgs.latitude, longitude: wgs.longitude)
        pinSelected = false
    }

    private func select(completion: MKLocalSearchCompletion) {
        searchTask?.cancel()
        searchTask = Task {
            let request = MKLocalSearch.Request(completion: completion)
            do {
                let response = try await MKLocalSearch(request: request).start()
                guard !Task.isCancelled, let item = response.mapItems.first else { return }
                let coordinate = item.placemark.coordinate
                let title = item.name ?? completion.title
                selectMapCoordinate(coordinate, name: title)
                centerMap(on: coordinate, meters: 1_200)
                searchText = ""
                search.query = ""
                searchFocused = false
            } catch {
                if !Task.isCancelled { feedback.show(L("无法加载这个地点。")) }
            }
        }
    }

    private func buildRoadRoute() {
        let current = mode == .virtual ? session.simulated : (mode == .mitm ? mitm.lastTarget.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } : (accessory.snapshot.isRunning ? accessory.currentTarget.coordinate : nil))
        guard let start = routeStart ?? current ?? selection?.coordinate,
              let end = routeEnd else {
            feedback.show(L("请设置路线起点和终点。"))
            return
        }
        cancelRouteBuild()
        let points = [start] + (mode == .accessory ? routeWaypoints : []) + [end]
        let travel = mode == .virtual ? session.travelMode : accessory.travelMode
        let isAccessory = mode == .accessory || mode == .mitm
        isRouting = true
        routeTask = Task {
            defer {
                if !Task.isCancelled {
                    isRouting = false
                    routeTask = nil
                }
            }
            do {
                var coordinates: [CLLocationCoordinate2D] = []
                for (from, to) in zip(points, points.dropFirst()) {
                    try Task.checkCancellation()
                    if isAccessory {
                        let leg = try await RouteBuilder.roadRoute(
                            from: accessory.toMapCoordinate(from), to: accessory.toMapCoordinate(to), mode: travel
                        )
                        coordinates += leg.map(accessory.fromMapCoordinate)
                    } else {
                        coordinates = try await RouteBuilder.roadRoute(from: from, to: to, mode: travel)
                    }
                }
                try Task.checkCancellation()
                setRoute(coordinates)
            } catch {
                if !Task.isCancelled { feedback.show(String(format: L("无法规划路线：%@"), error.localizedDescription)) }
            }
        }
    }

    private func cancelRouteBuild() {
        routeTask?.cancel()
        routeTask = nil
        isRouting = false
    }

    private func playRoute() {
        let path = routePath
        guard path.count >= 2 else {
            feedback.show(L("请先规划、绘制或导入路线。"))
            return
        }
        showRouteSheet = false
        if mode == .accessory {
            accessory.followRoute(path, options: routeOptions)
        } else if mode == .mitm {
            guard let target = routeTarget(from: path.first) else {
                feedback.show(L("MITM 路线需要目标坐标。"))
                return
            }
            mitm.start(target: target, name: L("路线起点"))
        } else {
            session.followRoute(path, pairing: pairing, tunnel: tunnel)
        }
    }

    private func routeTarget(from coordinate: CLLocationCoordinate2D?) -> TargetLocation? {
        guard let coordinate else { return nil }
        return TargetLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    private func importGPX(_ url: URL) {
        do {
            let coords = try GPXCodec.parse(url)
            loadRoute(coords)
        } catch {
            feedback.show(error.localizedDescription)
        }
    }

    private func loadRoute(_ coordinates: [CLLocationCoordinate2D]) {
        cancelRouteBuild()
        setRoute(coordinates)
        routeOptions = AccessoryRouteOptions()
        routeWaypoints.removeAll()
        drawnPath.removeAll()
        drawMode = false
        appendStroke = false
        if let first = coordinates.first {
            routeStart = first
            routeEnd = coordinates.last
            selection = SavedPlace(name: "", latitude: first.latitude, longitude: first.longitude)
            centerMap(on: accessory.toMapCoordinate(first), meters: 2_000)
        }
    }

    private func setRoute(_ coordinates: [CLLocationCoordinate2D]) {
        routeCoords = coordinates
        routeMapCoords = coordinates.map(accessory.toMapCoordinate)
    }

    private func makeGPX() -> GPXDocument? {
        let path = routePath
        guard !path.isEmpty else {
            feedback.show(L("当前没有可以导出的路线。"))
            return nil
        }
        return GPXDocument(contents: Data(GPXCodec.export(path).utf8))
    }
}

@MainActor
final class PlaceSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    var query: String = "" {
        didSet {
            completer.queryFragment = query
        }
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results
        Task { @MainActor in self.results = items }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.results = [] }
    }
}
