import SwiftUI
import UIKit

struct MitmLogView: View {
    @ObservedObject var coordinator: MitmSessionCoordinator
    @State private var logText = L("加载中…")
    @State private var filterText = ""
    @State private var copied = false

    private var filteredLines: [String] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lines = logText.components(separatedBy: .newlines)
        guard !q.isEmpty else { return lines }
        return lines.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .foregroundStyle(LocusTheme.ink)
                    Text(coordinator.tunnel.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(filteredLines.count) 行")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground))

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(filteredLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(line.contains("ERROR") || line.contains("error") ? LocusTheme.danger : .primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                    // Log lines stay left-to-right inside an RTL interface.
                    .environment(\.layoutDirection, .leftToRight)
                }
                .background(Color(.systemGroupedBackground))
            }
            .navigationTitle("MITM 代理日志")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filterText, prompt: "筛选日志")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        coordinator.tunnel.fetchLog { text in logText = text }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    Button {
                        UIPasteboard.general.string = logText
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(logText.isEmpty)
                    Button(role: .destructive) {
                        coordinator.tunnel.clearLog()
                        logText = ""
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
            .onAppear {
                coordinator.tunnel.fetchLog { text in logText = text }
            }
        }
    }
}
