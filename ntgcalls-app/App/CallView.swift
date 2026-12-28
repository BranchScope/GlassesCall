import SwiftUI

struct CallView: View {
    let session: CallSession
    let close: () -> Void

    @State private var isShowingParticipants = false
    @State private var isShowingLog = false
    @State private var isShowingSettings = false
    /// The video that has the whole screen. Counts again when it goes off and comes back.
    @State private var pinnedId: String?

    var body: some View {
        @Bindable var session = self.session

        let pinned = session.videoTiles.first { $0.id == self.pinnedId }

        ZStack {
            Color.black
                .ignoresSafeArea()
            if let pinned {
                PinnedView(session: session, tile: pinned) { tile in
                    self.pinnedId = tile?.id
                } controls: {
                    self.controls
                }
            } else {
                VStack(spacing: 12) {
                    self.header
                    PicturesView(session: session) { tile in
                        self.pinnedId = tile.id
                    }
                    self.participants
                    self.controls
                }
                .padding()
            }
        }
        .onChange(of: pinned != nil) { _, isPinned in
            ScreenRotation.isAllowed = isPinned
        }
        .onDisappear {
            ScreenRotation.isAllowed = false
        }
        .environment(\.colorScheme, .dark)
        .task {
            await session.join()
        }
        .task {
            await session.watchSpeakers()
        }
        .task {
            await session.glasses.watchBattery()
        }
        .onChange(of: session.glasses.state) {
            Task {
                await session.updateSending()
            }
        }
        .onChange(of: session.phoneCamera.state) {
            Task {
                await session.updateSending()
            }
        }
        .onChange(of: session.phase) { _, phase in
            guard case .ended = phase else {
                return
            }
            // Nothing can be said about the end while one of these covers the call.
            self.isShowingParticipants = false
            self.isShowingLog = false
            self.isShowingSettings = false
            if phase == .ended(nil) {
                self.close()
            }
        }
        .sheet(isPresented: self.$isShowingParticipants) {
            ParticipantsView(session: session)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: self.$isShowingLog) {
            LogView(session: session)
        }
        .sheet(isPresented: self.$isShowingSettings, onDismiss: {
            Task {
                await session.applySettings()
            }
        }, content: {
            SettingsView()
        })
        .alert("Call ended", isPresented: .constant(self.endReason != nil)) {
            Button("OK", action: self.close)
        } message: {
            Text(self.endReason ?? "")
        }
        .alert("Something went wrong", isPresented: Binding(get: { session.problem != nil && self.endReason == nil && !self.isShowingParticipants }, set: { _ in session.problem = nil })) {
            Button("OK") {}
        } message: {
            Text(session.problem ?? "")
        }
    }

    private var endReason: String? {
        if case let .ended(reason) = self.session.phase {
            return reason
        }
        return nil
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(self.session.call.title)
                .font(.headline)
                .lineLimit(1)
            Group {
                switch self.session.phase {
                case .joining:
                    Text("Connecting…")
                case .reconnecting:
                    Text("Reconnecting…")
                case .connected:
                    HStack(spacing: 6) {
                        Text(self.session.peopleText)
                        if self.session.isLowPower {
                            Image(systemName: "leaf.fill")
                                .foregroundStyle(.green)
                                .accessibilityLabel("Low power mode")
                        }
                    }
                case .ended:
                    Text("Ended")
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if let warning = self.warning {
                Text(warning)
                    .font(.subheadline)
                    .foregroundStyle(.yellow)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Room for the two buttons.
        .padding(.trailing, 96)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                self.headerButton("gearshape", label: "Settings") {
                    self.isShowingSettings = true
                }
                self.headerButton("list.bullet.rectangle", label: "Log") {
                    self.isShowingLog = true
                }
            }
        }
    }

    private func headerButton(_ image: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .foregroundStyle(.white)
        }
        .accessibilityLabel(label)
    }

    private var warning: String? {
        if self.session.isMutedByAdmin {
            return "An admin has muted you."
        }
        return self.session.audioProblem.map { "Microphone: \($0)" }
    }

    private var participants: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button {
                    self.isShowingParticipants = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.25), in: Capsule())
                }
                .accessibilityLabel("Everyone in the call")
                ForEach(self.session.sortedParticipants) { participant in
                    let name = self.session.names[participant.id] ?? ""
                    let isSpeaking = self.session.speakers.contains(participant.id)
                    Label(participant.isMe ? "You" : (name.isEmpty ? "…" : name), systemImage: participant.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isSpeaking ? Color.green.opacity(0.4) : Color.white.opacity(0.12), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .contentShape(Rectangle())
            .onTapGesture {
                self.isShowingParticipants = true
            }
        }
        .scrollIndicators(.hidden)
    }

    private var controls: some View {
        HStack(spacing: 28) {
            self.control(self.session.isMuted ? "mic.slash.fill" : "mic.fill", label: self.session.isMuted ? "Unmute" : "Mute", isOn: !self.session.isMuted) {
                await self.session.toggleMute()
            }
            self.cameraButton
            Button {
                Task {
                    await self.session.leave()
                }
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.title2)
                    .frame(width: 56, height: 56)
                    .background(.red, in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("Leave")
        }
    }

    /// A tap turns the camera on or off, holding it offers the others.
    private var cameraButton: some View {
        Menu {
            CameraChoices(session: self.session, turnsOn: true)
        } label: {
            Image(systemName: self.session.cameraSource.image)
                .font(.title2)
                .frame(width: 56, height: 56)
                .background(self.session.isCameraOn ? Color.white : Color.white.opacity(0.12), in: Circle())
                .foregroundStyle(self.session.isCameraOn ? .black : .white)
                .overlay(alignment: .bottomTrailing) {
                    self.battery
                }
        } primaryAction: {
            Task {
                await self.session.toggleCamera()
            }
        }
        .disabled(self.session.phase != .connected)
        .accessibilityLabel(self.cameraLabel)
        .accessibilityHint("Hold to choose another camera")
    }

    private var cameraLabel: String {
        let label = self.session.isCameraOn ? "Turn the camera off" : "Turn the camera on: \(self.session.cameraSource.title)"
        return self.session.glasses.battery.map { "\(label). Glasses' battery \($0.level) %" } ?? label
    }

    /// Small, inside the round button, below the glasses.
    @ViewBuilder
    private var battery: some View {
        if let battery = self.session.glasses.battery {
            HStack(spacing: 1) {
                if battery.isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7))
                }
                Text("\(battery.level)%")
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
            }
            .foregroundStyle(battery.level <= 15 && !battery.isCharging ? .red : self.session.isCameraOn ? .black : .white)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func control(_ image: String, label: String, isOn: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            Task {
                await action()
            }
        } label: {
            Image(systemName: image)
                .font(.title2)
                .frame(width: 56, height: 56)
                .background(isOn ? Color.white : Color.white.opacity(0.12), in: Circle())
                .foregroundStyle(isOn ? .black : .white)
        }
        .disabled(self.session.phase != .connected)
        .accessibilityLabel(label)
    }
}
