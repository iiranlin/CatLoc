import CoreLocation
import SwiftUI
import UniformTypeIdentifiers

struct RoutePlannerSheet: View {
    let selectedCoordinate: CLLocationCoordinate2D?
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var isRouting: Bool
    var onBuild: () -> Void
    var onPlay: () -> Void
    var onImportGPX: (URL) -> Void
    var exportGPX: () -> GPXDocument?
    var onUseDrawn: () -> Void

    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var feedback: CatLocFeedback
    @State private var importing = false
    @State private var exporting = false
    @State private var document: GPXDocument?

    var body: some View {
        NavigationStack {
            List {
                Section("道路路线") {
                    Button("使用当前图钉或虚拟位置作为起点") {
                        start = session.simulated ?? selectedCoordinate
                    }
                    Button("使用当前图钉作为终点") {
                        end = selectedCoordinate
                    }
                    LabeledContent("起点") {
                        Text(coordText(start)).font(.caption.monospaced())
                    }
                    LabeledContent("终点") {
                        Text(coordText(end)).font(.caption.monospaced())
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

                Section("播放、绘制与 GPX") {
                    Button {
                        onUseDrawn()
                    } label: {
                        Label("使用地图手绘路线", systemImage: "pencil.tip")
                    }
                    Button(action: onPlay) {
                        Label("开始沿路线移动", systemImage: "play.fill")
                    }
                    Button { importing = true } label: {
                        Label("导入 GPX", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        document = exportGPX()
                        exporting = document != nil
                    } label: {
                        Label("导出 GPX", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Text("根据当前出行方式使用 Apple 地图规划道路或步道。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("路线与 GPX")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .data]) { result in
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
    static let contentType = UTType(importedAs: "com.topografixix.gpx", conformingTo: .xml)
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
