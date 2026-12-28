import SwiftUI

/// Everyone in the call, one below the other. A tap on someone opens their volume and mute button.
struct ParticipantsView: View {
    let session: CallSession

    @Environment(\.dismiss) private var dismiss
    @State private var openId: Int64?

    var body: some View {
        @Bindable var session = self.session

        NavigationStack {
            List {
                Section {
                    ForEach(session.sortedParticipants) { participant in
                        ParticipantRow(session: session, participant: participant, isOpen: self.openId == participant.id) {
                            withAnimation {
                                self.openId = self.openId == participant.id ? nil : participant.id
                            }
                        }
                    }
                } footer: {
                    if let footer = self.footer {
                        Text(footer)
                    }
                }
            }
            .navigationTitle(session.peopleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") {
                    self.dismiss()
                }
            }
            .alert("Something went wrong", isPresented: Binding(get: { session.problem != nil }, set: { _ in session.problem = nil })) {
                Button("OK") {}
            } message: {
                Text(session.problem ?? "")
            }
        }
        .task {
            await session.loadAllParticipants()
        }
    }

    private var footer: String? {
        var lines: [String] = []
        if self.session.canManage {
            lines.append("You manage this call: if you mute someone or change their volume, Telegram does it for everyone.")
        }
        let missing = self.session.participantCount - self.session.participants.count
        if self.session.hasEveryParticipant, missing > 0 {
            lines.append("\(missing) more are only listening. Telegram does not say who they are.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n\n")
    }
}

extension CallSession {
    var peopleText: String {
        let count = max(self.participantCount, self.participants.count)
        return count == 1 ? "1 person" : "\(count) people"
    }
}

private struct ParticipantRow: View {
    let session: CallSession
    let participant: Participant
    let isOpen: Bool
    let toggle: () -> Void

    /// What the slider shows while it is being moved.
    @State private var volume: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: self.toggle) {
                HStack(spacing: 12) {
                    self.picture
                    VStack(alignment: .leading, spacing: 2) {
                        Text(self.name)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(self.status)
                            .font(.subheadline)
                            .foregroundStyle(self.isSpeaking ? .green : .secondary)
                    }
                    Spacer(minLength: 8)
                    if self.participant.camera != nil {
                        Image(systemName: "video.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Camera on")
                    }
                    if self.participant.screen != nil {
                        Image(systemName: "rectangle.on.rectangle")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Shares the screen")
                    }
                    Image(systemName: self.participant.isMuted ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(self.isSpeaking ? .green : self.participant.isMuted ? .red : .secondary)
                        .accessibilityLabel(self.participant.isMuted ? "Muted" : "Microphone on")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(self.participant.isMe)

            if self.isOpen, !self.participant.isMe {
                self.controls
            }
        }
        .padding(.vertical, 2)
    }

    private var picture: some View {
        Text(self.name.prefix(1).uppercased())
            .font(.headline)
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(Color.accentColor.gradient, in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(.green, lineWidth: self.isSpeaking ? 3 : 0)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { self.shownVolume }, set: { volume in
                self.volume = volume
                self.session.preview(volume: Int(volume), of: self.participant)
            }), in: 0 ... 200, step: 5) {
                Text("Volume")
            } onEditingChanged: { isEditing in
                if !isEditing {
                    self.save()
                }
            }
            Text("\(Int(self.shownVolume)) %")
                .monospacedDigit()
                .frame(width: 56, alignment: .trailing)
        }
        HStack(spacing: 10) {
            if self.participant.canBeMutedForEveryone {
                self.muteButton("Mute for everyone", image: "mic.slash", isMuted: true)
            } else if self.participant.canBeUnmutedForEveryone {
                self.muteButton("Allow to speak", image: "mic", isMuted: false)
            }
            if self.participant.isMutedForMe, self.participant.canBeUnmutedForMe {
                self.muteButton("Unmute for me", image: "speaker.wave.2", isMuted: false)
            } else if self.participant.canBeMutedForMe {
                self.muteButton("Mute for me", image: "speaker.slash", isMuted: true)
            }
            if Int(self.shownVolume) != 100 {
                Button("Reset to 100 %") {
                    self.volume = 100
                    self.save()
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.subheadline)
    }

    private func muteButton(_ title: String, image: String, isMuted: Bool) -> some View {
        Button {
            Task {
                await self.session.setMuted(isMuted, self.participant)
            }
        } label: {
            Label(title, systemImage: image)
        }
        .buttonStyle(.bordered)
        .tint(isMuted ? .red : .accentColor)
    }

    private func save() {
        guard let volume = self.volume else {
            return
        }
        Task {
            await self.session.setVolume(Int(volume), of: self.participant)
            // From here on, what Telegram says counts again, unless the slider has moved on.
            if self.volume == volume {
                self.volume = nil
            }
        }
    }

    private var shownVolume: Double {
        return self.volume ?? Double(min(self.participant.volume, 200))
    }

    private var isSpeaking: Bool {
        return self.session.speakers.contains(self.participant.id)
    }

    private var name: String {
        let name = self.session.names[self.participant.id] ?? ""
        return name.isEmpty ? "…" : name
    }

    private var status: String {
        if self.participant.isMe {
            return self.isSpeaking ? "You, speaking" : "You"
        }
        if self.participant.isMutedForMe {
            return "Muted for you"
        }
        var status = "Microphone on"
        if self.isSpeaking {
            status = "Speaking"
        } else if self.participant.isMuted {
            status = self.participant.canUnmuteSelf ? "Muted" : "Muted by an admin"
        }
        return self.participant.volume == 100 ? status : "\(status), volume \(self.participant.volume) %"
    }
}
