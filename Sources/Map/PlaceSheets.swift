import CoreLocation
import SwiftUI

extension TargetLocation {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct CatLocPlaces: View {
    @EnvironmentObject private var virtual: SpoofSession
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SavedPlace?
    @State private var name = ""

    let select: (SavedPlace) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("收藏") {
                    if virtual.favorites.isEmpty {
                        Text("可在地图上收藏选中的地点。").foregroundStyle(.secondary)
                    }
                    ForEach(virtual.favorites) { place in
                        row(place)
                            .swipeActions {
                                Button("删除", role: .destructive) { virtual.removeFavorite(place) }
                                Button("重命名") {
                                    name = place.name
                                    editing = place
                                }
                            }
                    }
                }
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
            .navigationTitle("收藏与最近使用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .alert(
                "重命名收藏",
                isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
                presenting: editing
            ) { place in
                TextField("名称", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") { virtual.renameFavorite(place, to: name) }
            }
        }
    }

    private func row(_ place: SavedPlace) -> some View {
        Button { select(place) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name).foregroundStyle(.primary)
                Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                    field("纬度（−90 至 90）", text: $latitude)
                    field("经度（−180 至 180）", text: $longitude)
                    if mode == .accessory { field("海拔（米）", text: $altitude) }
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
            feedback.show("请输入有效的经纬度。")
            return
        }
        let height = parse(altitude)
        if mode == .accessory, height == nil {
            feedback.show("请输入有效的海拔。")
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
