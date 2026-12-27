import SwiftUI

/// Follows the sound step by step, from the microphone to Telegram, so that a screenshot shows where it gets lost.
struct DiagnosticsView: View {
    let session: CallSession

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                List {
                    ForEach(self.blocks) { block in
                        Section(block.title) {
                            ForEach(block.rows) { row in
                                LabeledContent(row.id, value: row.value)
                            }
                        }
                    }
                    Section {
                        ShareLink("Share the log", item: self.report)
                    } footer: {
                        Text("The log has no names, messages or keys. It stays on this phone unless you share it.")
                    }
                }
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") {
                    self.dismiss()
                }
            }
        }
    }

    private struct Block: Identifiable {
        let title: String
        let rows: [Row]

        var id: String { return self.title }
    }

    private struct Row: Identifiable {
        let id: String
        let value: String

        init(_ name: String, _ value: String) {
            self.id = name
            self.value = value
        }
    }

    private var blocks: [Block] {
        let audio = self.session.audioStatus
        let traffic = self.session.traffic.read()
        let me = self.session.participants.values.first(where: { $0.isMe })
        return [
            Block(title: "1. Microphone", rows: [
                Row("Microphone", audio.input.isEmpty ? "none" : audio.input),
                Row("Loudspeaker", audio.output.isEmpty ? "none" : audio.output),
                Row("Sample rate", "\(audio.sampleRate) Hz"),
                Row("Echo removal", audio.removesEcho ? "on" : "off"),
                Row("Pieces recorded", "\(audio.pieces)"),
                Row("Level (speak!)", "\(Int(audio.level * 100)) %"),
                Row("Starts", "\(audio.restarts)"),
                Row("Problem", audio.problem ?? "none"),
            ]),
            Block(title: "2. ntgcalls", rows: [
                Row("Pieces sent", "\(traffic.sent)"),
                Row("Pieces refused", "\(traffic.refused)"),
                Row("Last error", traffic.error ?? "none"),
                Row("Pieces from the others", "\(traffic.received)"),
                Row("Pictures sent", "\(traffic.pictures)"),
                Row("Muted here", self.session.isMuted ? "yes" : "no"),
            ]),
            Block(title: "3. Telegram", rows: [
                Row("In the list", me == nil ? "no" : "yes"),
                Row("Muted", me.map { $0.isMuted ? "yes" : "no" } ?? "unknown"),
                Row("May speak", me.map { !$0.isMuted || $0.canUnmuteSelf ? "yes" : "no, muted by an admin" } ?? "unknown"),
                Row("Sound source matches", me.map { $0.audioSource == self.session.audioSource ? "yes" : "no" } ?? "unknown"),
            ]),
        ]
    }

    private var report: String {
        let summary = self.blocks.map { block in
            ([block.title] + block.rows.map { "  \($0.id): \($0.value)" }).joined(separator: "\n")
        }.joined(separator: "\n")
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        return "Glasses Call, iOS \(version)\n\(summary)\n\n\(CallLog.shared.text)"
    }
}