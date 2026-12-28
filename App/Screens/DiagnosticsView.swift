import SwiftUI

/// Live numbers, next to the log. Follows the sound step by step, from the microphone to Telegram, so that a screenshot
/// shows where it gets lost.
struct DiagnosticsView: View {
    let session: CallSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            List {
                ForEach(self.blocks) { block in
                    Section(block.title) {
                        ForEach(block.rows) { row in
                            LabeledContent(row.id, value: row.value)
                        }
                    }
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
        let video = self.session.videoStatistics.read()
        let me = self.session.participants.values.first(where: { $0.isMe })
        return [
            Block(title: "1. Microphone", rows: [
                Row("Microphone", audio.input.isEmpty ? "none" : audio.input),
                Row("Loudspeaker", audio.output.isEmpty ? "none" : audio.output),
                Row("Sample rate", "\(audio.sampleRate) Hz"),
                Row("Delivered every", "\(audio.delivery) ms"),
                Row("Echo removal", audio.removesEcho ? "on" : "off"),
                Row("Echo comes after", audio.echoDelay < 0 ? "unknown" : "\(audio.echoDelay) ms"),
                Row("Echo quieter by", String(format: "%.0f dB", audio.echoReduction)),
                Row("Pieces recorded", "\(audio.pieces)"),
                Row("Level (speak!)", "\(Int(audio.level * 100)) %"),
                Row("Boost", String(format: "%.1f x", audio.gain)),
                Row("Starts", "\(audio.restarts)"),
                Row("Problem", audio.problem ?? "none"),
            ]),
            Block(title: "2. ntgcalls", rows: [
                Row("Pieces sent", "\(traffic.sent)"),
                Row("Sound sent", "\(audio.sentBitrate) of \(audio.allowedBitrate) kbps"),
                Row("Pieces refused", "\(traffic.refused)"),
                Row("Last error", traffic.error ?? "none"),
                Row("Pieces from the others", "\(traffic.received)"),
                Row("Gaps in your ears", "\(audio.gaps)"),
                Row("Kept in reserve", "\(audio.reserve) ms"),
                Row("Pictures sent", "\(traffic.pictures)"),
                Row("Muted here", self.session.isMuted ? "yes" : "no"),
            ]),
            Block(title: "Our video", rows: [
                Row("Camera", self.session.cameraSource.title),
                Row("Low power mode", self.session.isLowPower ? "on" : "off"),
                Row("Asked of the glasses", "\(self.session.glasses.size.width) x \(self.session.glasses.size.height) at \(self.session.glasses.size.rate)"),
                Row("Glasses' battery", self.session.glasses.battery.map { "\($0.level) %\($0.isCharging ? ", charging" : "")" } ?? "unknown"),
                Row("Size", video.size),
                Row("Pictures a second", String(format: "%.1f", video.arrived)),
                Row("Longest pause", "\(video.longestGap) ms"),
                Row("Behind", "\(video.delay) ms"),
                Row("Shown a second", String(format: "%.1f", video.shown)),
                Row("Sent a second", String(format: "%.1f", video.sent)),
                Row("Skipped a second", String(format: "%.1f", video.skipped)),
                Row("Processor", "\(video.processor) %"),
                Row("Encoder", video.encoder),
            ]),
            Block(title: "3. Telegram", rows: [
                Row("In the list", me == nil ? "no" : "yes"),
                Row("Muted", me.map { $0.isMuted ? "yes" : "no" } ?? "unknown"),
                Row("May speak", me.map { !$0.isMuted || $0.canUnmuteSelf ? "yes" : "no, muted by an admin" } ?? "unknown"),
                Row("Sound source matches", me.map { $0.audioSource == self.session.audioSource ? "yes" : "no" } ?? "unknown"),
            ]),
        ]
    }
}
