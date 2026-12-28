import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

struct RoutePlannerSheet: View {
    let mode: LocationMode
    let selectedCoordinate: CLLocationCoordinate2D?
    let currentCoordinate: CLLocationCoordinate2D?
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var waypoints: [CLLocationCoordinate2D]
    @Binding var isRouting: Bool
    @Binding var options: AccessoryRouteOptions
    let hasRoute: Bool
    let hasDrawnRoute: Bool
    var onBuild: () -> Void
    var onPlay: () -> Void
    var onImportGPX: (URL) -> Void
    var exportGPX: () -> GPXDocument?
    var onSave: (String) -> Void
    var onUseDrawn: () -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var feedback: CatLocFeedback
    @State private var importing = false
    @State private var exporting = false
    @State private var document: GPXDocument?
    @State private var namingRoute = false
    @State private var routeName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("道路路线") {
                    Button("使用当前位置或图钉作为起点") {
                        start = currentCoordinate ?? selectedCoordinate
                    }
                    .disabled(currentCoordinate == nil && selectedCoordinate == nil)
                    Button("使用当前图钉作为终点") {
                        end = selectedCoordinate
                    }
                    .disabled(selectedCoordinate == nil)
                    LabeledContent("起点") {
                        Text(coordText(start)).font(.caption.monospaced())
                    }
                    LabeledContent("终点") {
                        Text(coordText(end)).font(.caption.monospaced())
                    }
                    if mode == .accessory {
                        Button("添加当前图钉为途经点") {
                            if let selectedCoordinate { waypoints.append(selectedCoordinate) }
                        }
                        .disabled(selectedCoordinate == nil || waypoints.count >= 12)
                        ForEach(waypoints.indices, id: \.self) { index in
                            LabeledContent("途经点 \(index + 1)") {
                                Text(coordText(waypoints[index])).font(.caption.monospaced())
                            }
                        }
                        .onDelete { waypoints.remove(atOffsets: $0) }
                    }
                    Button {
                        onBuild()
                    } label: {
                        if isRouting {
                            ProgressView()
                        } else {
                            Label("规划路线", systemImage: "road.lanes")
                        }
                    }
                    .disabled(isRouting)
                }

                if mode == .accessory {
                    Section("外设路线播放") {
                        Picker("循环方式", selection: $options.loop) {
                            ForEach(AccessoryRouteLoop.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        LabeledContent("从路线的 \(Int(options.startFraction * 100))% 开始") {
                            Slider(value: $options.startFraction, in: 0...1, step: 0.01)
                                .accessibilityLabel("路线起跑进度")
                                .accessibilityValue(Text(options.startFraction, format: .percent))
                        }
                        Stepper(value: $options.distanceLimitKM, in: 0...100, step: 0.5) {
                            if options.distanceLimitKM == 0 {
                                Text("目标里程 · 不限")
                            } else {
                                Text(String(format: L("目标里程 · %@ 公里"), (options.distanceLimitKM).formatted()))
                            }
                        }
                        if options.loop != .once {
                            Stepper(value: $options.lapLimit, in: 0...100) {
                                Text(options.lapLimit == 0 ? L("完成圈数 · 不限") : String(format: L("完成圈数 · %lld 圈"), options.lapLimit))
                            }
                        }
                    }
                }

                Section("播放、绘制与 GPX") {
                    if mode == .virtual {
                        Button {
                            onUseDrawn()
                        } label: {
                            Label("使用地图手绘路线", systemImage: "pencil.tip")
                        }
                        .disabled(!hasDrawnRoute)
                    }
                    Button(action: onPlay) {
                        Label("开始沿路线移动", systemImage: "play.fill")
                    }
                    .disabled(!hasRoute)
                    Button("收藏这条路线", systemImage: "star") {
                        routeName = ""
                        namingRoute = true
                    }
                    .disabled(!hasRoute)
                    Button { importing = true } label: {
                        Label("导入 GPX", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        document = exportGPX()
                        exporting = document != nil
                    } label: {
                        Label("导出 GPX", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!hasRoute)
                }

                Section {
                    Text("根据当前出行方式使用 Apple 地图规划道路或步道。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("路线与 GPX")
            .alert("收藏路线", isPresented: $namingRoute) {
                TextField("路线名称", text: $routeName)
                Button("取消", role: .cancel) {}
                Button("保存") { onSave(routeName) }
                    .disabled(routeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [GPXDocument.contentType, .xml, .data]) { result in
                switch result {
                case .success(let url): onImportGPX(url)
                case .failure(let error): feedback.show(error.localizedDescription)
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: GPXDocument.contentType, defaultFilename: "CatLoc-Route") { result in
                if case .failure(let error) = result { feedback.show(error.localizedDescription) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func coordText(_ c: CLLocationCoordinate2D?) -> String {
        guard let c else { return "—" }
        return String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}

struct GPXDocument: FileDocument {
    static let contentType = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
    static var readableContentTypes: [UTType] { [contentType] }

    let contents: Data

    init(contents: Data) {
        self.contents = contents
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.contents = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: contents)
    }
}
