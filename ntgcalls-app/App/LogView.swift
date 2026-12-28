import SwiftUI

/// The log in plain words, with a button to save it or send it on. In a call, the live numbers are on a second page.
struct LogView: View {
    private enum Page {
        case log
        case diagnostics
    }

    var session: CallSession?

    @Environment(\.dismiss) private var dismiss

    @State private var page = Page.log
    @State private var entries: [CallLog.Entry] = []
    @State private var showsEverything = false
    @State private var hasCopied = false

    var body: some View {
        NavigationStack {
            Group {
                if let session = self.session, self.page == .diagnostics {
                    DiagnosticsView(session: session)
                } else {
                    self.log
                }
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if self.session != nil {
                    ToolbarItem(placement: .principal) {
                        Picker("Page", selection: self.$page) {
                            Text("Log").tag(Page.log)
                            Text("Diagnostics").tag(Page.diagnostics)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        self.dismiss()
                    }
                }
            }
        }
        .task(id: self.showsEverything) {
            while !Task.isCancelled {
                let entries = CallLog.shared.entries(includingTechnical: self.showsEverything)
                if entries.first?.id != self.entries.first?.id || entries.count != self.entries.count {
                    self.entries = entries
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var log: some View {
        List {
            Section {
                ShareLink(item: CallLog.shared.file) {
                    Label("Save or send the log", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = CallLog.shared.text
                    self.hasCopied = true
                } label: {
                    Label(self.hasCopied ? "Copied" : "Copy everything", systemImage: self.hasCopied ? "checkmark" : "doc.on.doc")
                }
                if !CallLog.shared.earlierFiles.isEmpty {
                    NavigationLink {
                        EarlierLogsView()
                    } label: {
                        Label("Earlier logs", systemImage: "clock.arrow.circlepath")
                    }
                }
                Toggle("Show technical lines", isOn: self.$showsEverything)
            } footer: {
                Text("The log has no names, messages or keys. The saved file always has the technical lines. You also find it in the Files app under On My iPhone > Glasses Call > Logs.")
            }
            Section("Newest first") {
                ForEach(self.entries) { entry in
                    LogRow(entry: entry)
                }
            }
        }
    }
}

private struct LogRow: View {
    let entry: CallLog.Entry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: self.symbol)
                .foregroundStyle(self.color)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(self.entry.text)
                    .font(self.entry.area == .technical ? .caption.monospaced() : .subheadline)
                    .textSelection(.enabled)
                Text("\(self.entry.area.rawValue), \(self.entry.date.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var symbol: String {
        switch self.entry.level {
        case .info:
            return "info.circle"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .error:
            return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch self.entry.level {
        case .info:
            return .secondary
        case .warning:
            return .orange
        case .error:
            return .red
        }
    }
}

/// For when the app had to be closed because it was stuck.
private struct EarlierLogsView: View {
    var body: some View {
        List(CallLog.shared.earlierFiles, id: \.self) { file in
            ShareLink(item: file) {
                Label(file.deletingPathExtension().lastPathComponent, systemImage: "square.and.arrow.up")
            }
        }
        .navigationTitle("Earlier logs")
    }
}
