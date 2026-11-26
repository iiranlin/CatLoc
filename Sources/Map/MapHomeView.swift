import MapKit
import SwiftUI

struct MapHomeView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var feedback: CatLocFeedback

    let mode: LocationMode
    let focus: MapFocus?
    let openCoordinates: () -> Void

    @StateObject private var search = PlaceSearchCompleter()
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var routeStart: CLLocationCoordinate2D?
    @State private var routeEnd: CLLocationCoordinate2D?
    @State private var routeCoords: [CLLocationCoordinate2D] = []
    @State private var isRouting = false
    @State private var showRouteSheet = false
    @State private var drawnPath: [CLLocationCoordinate2D] = []
    @State private var drawMode = false
    @State private var pinSelected = false
    @State private var isDraggingPin = false
    @State private var suppressNextMapTap = false
    @State private var dragCoordinate: CLLocationCoordinate2D?
    @State private var searchTask: Task<Void, Never>?
    /// Set when the pin comes from search / a named place so starring keeps the title.
    @State private var pinPlaceName: String?

    private var mapStyle: MapStyle {
        switch accessory.mapStyle {
        case .hybrid: return .hybrid(elevation: .realistic)
        case .satellite: return .imagery(elevation: .realistic)
        case .standard: return .standard(elevation: .realistic)
        }
    }

    private var pin: CLLocationCoordinate2D? {
        if let dragCoordinate { return dragCoordinate }
        if mode == .virtual { return session.pin }
        return accessory.pendingMapCoordinate ?? (accessory.snapshot.isRunning ? nil : accessory.activeMapCoordinate)
    }

    private var activePosition: CLLocationCoordinate2D? {
        if mode == .virtual { return session.simulated }
        return accessory.snapshot.isRunning ? accessory.activeMapCoordinate : nil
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
                                selected: pinSelected && (mode == .virtual || accessory.pendingLocation != nil),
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
                                        if mode == .virtual {
                                            session.pin = nil
                                        } else {
                                            accessory.clearPendingSelection()
                                        }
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
                        Annotation("定位会话坐标", coordinate: sim) {
                            ZStack {
                                Circle().fill(mode.accent.opacity(0.25)).frame(width: 44, height: 44)
                                Circle().fill(mode.accent).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(.white, lineWidth: 2))
                            }
                        }
                    }
                    if mode == .virtual, routeCoords.count > 1 {
                        MapPolyline(coordinates: routeCoords)
                            .stroke(LocusTheme.accent, lineWidth: 5)
                    }
                    if mode == .virtual, drawnPath.count > 1 {
                        MapPolyline(coordinates: drawnPath)
                            .stroke(LocusTheme.accentSecondary, style: StrokeStyle(lineWidth: 4, dash: [6, 4]))
                    }
                }
                .mapStyle(mapStyle)
                .mapControlVisibility(.hidden)
                .onTapGesture { point in
                    searchFocused = false
                    guard !suppressNextMapTap, !isDraggingPin else { return }
                    pinSelected = false
                    placePin(at: point, proxy: proxy)
                }
            }
            .background(Color(uiColor: .systemBackground))

            topChrome
        }
        .onAppear {
            session.startLocationUpdates()
            if mode == .accessory { centerMap(on: accessory.activeMapCoordinate, meters: 1_200) }
        }
        .onChange(of: focus?.id) { _, _ in
            if let focus { centerMap(on: focus.coordinate, meters: 1_200) }
        }
        .onChange(of: mode) { _, newMode in
            searchTask?.cancel()
            pinSelected = false
            dragCoordinate = nil
            isDraggingPin = false
            suppressNextMapTap = false
            if newMode == .accessory {
                centerMap(on: accessory.activeMapCoordinate, meters: 1_200)
            } else if let coordinate = session.pin {
                centerMap(on: coordinate, meters: 1_200)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .catLocImportGPX)) { note in
            guard let url = note.object as? URL else { return }
            importGPX(url)
        }
        .sheet(isPresented: $showRouteSheet) {
            RoutePlannerSheet(
                start: $routeStart,
                end: $routeEnd,
                isRouting: $isRouting,
                onBuild: buildRoadRoute,
                onPlay: playRoute,
                onImportGPX: importGPX,
                exportGPX: makeGPX,
                onUseDrawn: {
                    routeCoords = RouteBuilder.sample(coordinates: drawnPath, every: 10)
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
        if drawMode {
            drawnPath.append(coord)
        } else {
            selectMapCoordinate(coord)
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
            chromeIconButton("square.3.layers.3d", title: "切换地图样式") {
                switch accessory.mapStyle {
                case .standard: accessory.mapStyle = .hybrid
                case .hybrid: accessory.mapStyle = .satellite
                case .satellite: accessory.mapStyle = .standard
                }
            }
            chromeIconButton("number", title: "输入坐标", action: openCoordinates)
            if mode == .virtual {
                chromeIconButton("point.topleft.down.to.point.bottomright.curvepath", title: "路线与 GPX") {
                    showRouteSheet = true
                }
                chromeIconButton(
                    drawMode ? "pencil.tip.crop.circle.badge.minus" : "pencil.tip.crop.circle",
                    title: drawMode ? "取消绘制路线" : "绘制路线"
                ) {
                    drawMode.toggle()
                    if !drawMode { drawnPath.removeAll() }
                }
            }

            if let pin = pin ?? activePosition {
                chromeIconButton("star.circle", title: "收藏当前位置") {
                    let coordinate = mode == .accessory ? accessory.inspectedLocation.coordinate : pin
                    let fallback = mode == .accessory ? accessory.selectedPlaceName : pinPlaceName
                    let name = session.suggestedFavoriteName(for: coordinate, fallback: fallback)
                    session.addFavorite(name: name, coordinate: coordinate, altitude: mode == .accessory ? accessory.inspectedLocation.altitude : nil)
                    feedback.show("当前位置已加入收藏。")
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
            if let coordinate = activePosition ?? session.realCoordinate {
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
        if mode == .accessory {
            accessory.selectLocationFromMap(coordinate, name: name)
        } else {
            session.pin = coordinate
            pinPlaceName = name
        }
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
                if !Task.isCancelled { feedback.show("无法加载这个地点。") }
            }
        }
    }

    private func buildRoadRoute() {
        guard let start = routeStart ?? session.simulated ?? session.pin,
              let end = routeEnd else {
            feedback.show("请设置路线起点和终点。")
            return
        }
        isRouting = true
        Task {
            do {
                let coords = try await RouteBuilder.roadRoute(from: start, to: end, mode: session.travelMode)
                await MainActor.run {
                    routeCoords = coords
                    isRouting = false
                }
            } catch {
                await MainActor.run {
                    isRouting = false
                    session.lastError = error.localizedDescription
                }
            }
        }
    }

    private func playRoute() {
        let path = routeCoords.isEmpty ? drawnPath : routeCoords
        guard path.count >= 2 else {
            feedback.show("请先规划、绘制或导入路线。")
            return
        }
        showRouteSheet = false
        session.followRoute(path, pairing: pairing)
    }

    private func importGPX(_ url: URL) {
        do {
            let coords = try GPXCodec.parse(url)
            routeCoords = RouteBuilder.sample(coordinates: coords, every: 10)
            if let first = coords.first {
                session.pin = first
                position = .region(MKCoordinateRegion(center: first, latitudinalMeters: 2000, longitudinalMeters: 2000))
            }
        } catch {
            session.lastError = error.localizedDescription
        }
    }

    private func makeGPX() -> GPXDocument? {
        let path = routeCoords.isEmpty ? drawnPath : routeCoords
        guard !path.isEmpty else {
            feedback.show("当前没有可以导出的路线。")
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
