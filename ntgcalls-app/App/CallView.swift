import SwiftUI

struct CallView: View {
    let session: CallSession
    let close: () -> Void

    @State private var isShowingDiagnostics = false
    @State private var isShowingLog = false

    var body: some View {
        @Bindable var session = self.session

        VStack(spacing: 12) {
            self.header
            self.pictures
            self.participants
            self.controls
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .task {
            await session.join()
        }
        .onChange(of: session.glasses.state) {
            Task {
                await session.glassesStateChanged()
            }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .ended(nil) {
                self.close()
            }
        }
        .sheet(isPresented: self.$isShowingDiagnostics) {
            DiagnosticsView(session: session)
        }
        .sheet(isPresented: self.$isShowingLog) {
            LogView()
        }
        .alert("Call ended", isPresented: .constant(self.endReason != nil)) {
            Button("OK", action: self.close)
        } message: {
            Text(self.endReason ?? "")
        }
        .alert("Something went wrong", isPresented: Binding(get: { session.problem != nil && self.endReason == nil }, set: { _ in session.problem = nil })) {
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
        VStack(spacing: 2) {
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
                    Text(self.session.participants.count == 1 ? "1 person" : "\(self.session.participants.count) people")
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
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 92)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                self.headerButton("list.bullet.rectangle", label: "Log") {
                    self.isShowingLog = true
                }
                self.headerButton("stethoscope", label: "Diagnostics") {
                    self.isShowingDiagnostics = true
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

    private var pictures: some View {
        GeometryReader { geometry in
            let count = self.session.pictures.count + (self.session.isCameraOn ? 1 : 0)
            let columns = count > 1 ? 2 : 1
            let rows = max(1, Int((Double(count) / Double(columns)).rounded(.up)))
            let visibleRows = min(rows, 3)
            let height = (geometry.size.height - CGFloat(visibleRows - 1) * 8) / CGFloat(visibleRows)

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    if self.session.isCameraOn {
                        self.glassesTile
                            .frame(height: height)
                    }
                    ForEach(self.session.pictures) { picture in
                        self.tile(feed: picture.feed, title: self.title(of: picture))
                            .frame(height: height)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if count == 0, self.session.phase == .connected {
                    Text("Nobody has video on.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var glassesTile: some View {
        self.tile(feed: self.session.glassesFeed, title: "Ray-Ban Meta (you)")
            .overlay {
                if let message = self.session.glasses.state.message {
                    ZStack {
                        Color.black.opacity(0.75)
                        VStack(spacing: 12) {
                            if case .connecting = self.session.glasses.state {
                                ProgressView()
                            }
                            Text(message)
                                .multilineTextAlignment(.center)
                            if case .failed = self.session.glasses.state {
                                Button("Try again") {
                                    self.session.glasses.start()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding()
                    }
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
    }

    private func tile(feed: VideoFeed, title: String) -> some View {
        VideoFeedSurface(feed: feed)
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func title(of picture: CallSession.RemotePicture) -> String {
        let name = self.session.names[picture.participantId] ?? ""
        return picture.isScreen ? "\(name) (screen)" : name
    }

    private var participants: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(self.session.participants.values.sorted { $0.id < $1.id }) { participant in
                    let name = self.session.names[participant.id] ?? ""
                    Label(participant.isMe ? "You" : (name.isEmpty ? "…" : name), systemImage: participant.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(participant.isSpeaking ? Color.green.opacity(0.4) : Color.white.opacity(0.12), in: Capsule())
                }
            }
            .foregroundStyle(.white)
        }
        .scrollIndicators(.hidden)
    }

    private var controls: some View {
        HStack(spacing: 28) {
            self.control(self.session.isMuted ? "mic.slash.fill" : "mic.fill", label: self.session.isMuted ? "Unmute" : "Mute", isOn: !self.session.isMuted) {
                await self.session.toggleMute()
            }
            self.control("eyeglasses", label: self.session.isCameraOn ? "Stop glasses" : "Use glasses", isOn: self.session.isCameraOn) {
                await self.session.toggleCamera()
            }
            self.settingsMenu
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

    private var settingsMenu: some View {
        Menu {
            Picker("Sound", selection: Binding(get: { self.session.sound }, set: { sound in
                Task {
                    await self.session.use(sound)
                }
            })) {
                Text("Glasses, voice (16 kHz)").tag(CallAudio.Microphone.bluetooth)
                Text("Glasses, studio (up to 48 kHz, test)").tag(CallAudio.Microphone.stream)
                Text("iPhone microphone, glasses' loudspeaker").tag(CallAudio.Microphone.phoneWithHeadset)
                Text("iPhone, most room for the video").tag(CallAudio.Microphone.phone)
            }
            .pickerStyle(.menu)
            if self.session.sound == .stream {
                Picker("Studio quality", selection: Binding(get: { self.session.soundRate }, set: { self.session.use($0) })) {
                    Text("48 kHz").tag(GlassesCamera.SoundRate.rate48000)
                    Text("44.1 kHz").tag(GlassesCamera.SoundRate.rate44100)
                    Text("16 kHz, least Bluetooth").tag(GlassesCamera.SoundRate.rate16000)
                }
                .pickerStyle(.menu)
            }
            Picker("Picture", selection: Binding(get: { self.session.glasses.size }, set: { self.session.use($0) })) {
                Text("Sharper, 504 x 896").tag(GlassesCamera.Size.sharp)
                Text("Smoother, 360 x 640").tag(GlassesCamera.Size.smooth)
            }
            .pickerStyle(.menu)
            Picker("Pictures a second", selection: Binding(get: { self.session.glasses.rate }, set: { self.session.use(rate: $0) })) {
                ForEach(self.session.glasses.possibleRates, id: \.self) { rate in
                    Text("\(rate)").tag(rate)
                }
            }
            .pickerStyle(.menu)
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.title2)
                .frame(width: 56, height: 56)
                .background(Color.white.opacity(0.12), in: Circle())
                .foregroundStyle(.white)
        }
        .disabled(self.session.phase != .connected)
        .accessibilityLabel("Sound and video settings")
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
