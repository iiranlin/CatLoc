import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

extension TargetLocation {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct CatLocPlaces: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var feedback: CatLocFeedback
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SavedPlace?
    @State private var search = ""
    @State private var importing = false
    @State private var exporting = false
    @State private var document: LocationBackupDocument?

    let select: (SavedPlace) -> Void
    let selectRoute: (SavedRoute) -> Void

    private var favoriteGroups: [String: [SavedPlace]] {
        Dictionary(grouping: virtual.favorites.filter { place in
            search.isEmpty || [place.name, place.group, place.note].compactMap { $0 }
                .contains(where: { $0.localizedCaseInsensitiveContains(search) })
        }, by: { $0.group ?? "" })
    }

    var body: some View {
        NavigationStack {
            List {
                let groups = favoriteGroups
                if virtual.favorites.isEmpty {
                    Section("收藏") {
                        Text("可在地图上收藏选中的地点。").foregroundStyle(.secondary)
                    }
                }
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Section(group.isEmpty ? L("收藏") : group) {
                        ForEach(groups[group, default: []]) { place in
                            row(place)
                                .swipeActions {
                                    Button("删除", role: .destructive) { virtual.removeFavorite(place) }
                                    Button("编辑") { editing = place }
                                }
                        }
                    }
                }
                Section("收藏路线") {
                    ForEach(virtual.savedRoutes.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { route in
                        Button { selectRoute(route) } label: {
                            Label(route.name, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) { virtual.removeRoute(route) }
                        }
                    }
                    if virtual.savedRoutes.isEmpty && search.isEmpty {
                        Text("在「路线与 GPX」中保存当前路线。").foregroundStyle(.secondary)
                    }
                }
                if search.isEmpty {
                    Section("最近使用") {
                        if virtual.recents.isEmpty {
                            Text("开始定位后，使用过的地点会显示在这里。").foregroundStyle(.secondary)
                        }
                        ForEach(virtual.recents) { place in
                            row(place)
                                .swipeActions {
                                    Button("删除", role: .destructive) { virtual.removeRecent(place) }
                                }
                        }
                    }
                }
            }
            .navigationTitle("收藏与最近使用")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索收藏地点与路线")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("备份", systemImage: "archivebox") {
                        Button("导入备份", systemImage: "square.and.arrow.down") { importing = true }
                        Button("导出备份", systemImage: "square.and.arrow.up", action: exportBackup)
                            .disabled(virtual.favorites.isEmpty && virtual.savedRoutes.isEmpty)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(item: $editing) { place in
                FavoriteEditor(place: place) { updated in
                    if virtual.updateFavorite(updated, replacing: place.id) {
                        editing = nil
                    } else {
                        feedback.show(L("该坐标已在收藏中。"))
                    }
                }
                .catLocAlert(feedback)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    try virtual.importLocationBackup(result.get())
                    feedback.show(L("收藏与路线已合并。"))
                } catch {
                    feedback.show(error.localizedDescription)
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: L("CatLoc-收藏与路线")) {
                if case .failure(let error) = $0 { feedback.show(error.localizedDescription) }
            }
        }
    }

    private func exportBackup() {
        do {
            let backup = LocationBackup(favorites: virtual.favorites, routes: virtual.savedRoutes)
            document = LocationBackupDocument(data: try JSONEncoder().encode(backup))
            exporting = true
        } catch {
            feedback.show(error.localizedDescription)
        }
    }

    private func row(_ place: SavedPlace) -> some View {
        Button { select(place) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name).foregroundStyle(.primary)
                Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let note = place.note, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LocationBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct FavoriteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var feedback: CatLocFeedback
    @State var place: SavedPlace
    let save: (SavedPlace) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $place.name)
                TextField("分组", text: optionalText($place.group))
                TextField("备注", text: optionalText($place.note), axis: .vertical)
                TextField("纬度", value: $place.latitude, format: .number.precision(.fractionLength(0...7)))
                    .keyboardType(.numbersAndPunctuation)
                TextField("经度", value: $place.longitude, format: .number.precision(.fractionLength(0...7)))
                    .keyboardType(.numbersAndPunctuation)
                TextField("海拔（米）", value: $place.altitude, format: .number)
                    .keyboardType(.numbersAndPunctuation)
            }
            .navigationTitle("编辑收藏")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        place.name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !place.name.isEmpty, CLLocationCoordinate2DIsValid(place.coordinate),
                              place.altitude?.isFinite != false else {
                            feedback.show(L("请填写名称和有效的坐标。"))
                            return
                        }
                        save(place)
                    }
                }
            }
        }
    }

    private func optionalText(_ field: Binding<String?>) -> Binding<String> {
        Binding(get: { field.wrappedValue ?? "" }, set: { value in
            field.wrappedValue = value.isEmpty ? nil : value
        })
    }
}

struct CoordinatesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var feedback: CatLocFeedback
    @State private var latitude: String
    @State private var longitude: String
    @State private var altitude: String

    let mode: LocationMode
    let select: (CLLocationCoordinate2D, Double?) -> Void

    init(mode: LocationMode, initial: TargetLocation?, select: @escaping (CLLocationCoordinate2D, Double?) -> Void) {
        self.mode = mode
        self.select = select
        _latitude = State(initialValue: initial.map { String(format: "%.6f", $0.latitude) } ?? "")
        _longitude = State(initialValue: initial.map { String(format: "%.6f", $0.longitude) } ?? "")
        _altitude = State(initialValue: initial.map { String(format: "%.1f", $0.altitude) } ?? "10")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("WGS-84") {
                    field(L("纬度（−90 至 90）"), text: $latitude)
                    field(L("经度（−180 至 180）"), text: $longitude)
                    if mode == .accessory { field(L("海拔（米）"), text: $altitude) }
                }
            }
            .navigationTitle("输入坐标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("选中") { apply() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .keyboardType(.numbersAndPunctuation)
            .monospacedDigit()
    }

    private func apply() {
        guard let lat = parse(latitude), let lon = parse(longitude),
              (-90...90).contains(lat), (-180...180).contains(lon) else {
            feedback.show(L("请输入有效的经纬度。"))
            return
        }
        let height = parse(altitude)
        if mode == .accessory, height == nil {
            feedback.show(L("请输入有效的海拔。"))
            return
        }
        select(CLLocationCoordinate2D(latitude: lat, longitude: lon), height)
    }

    private func parse(_ input: String) -> Double? {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite else { return nil }
        return value
    }
}
