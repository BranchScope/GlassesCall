import SwiftUI

/// A call. Whoever speaks has the whole screen, the other videos are small below. A tap on one of those keeps it on the
/// screen; the button at the top shows all of them in the same size.
struct CallView: View {
    let session: CallSession
    let close: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    @AppStorage("CallView.showsAllVideos") private var showsAll = false
    @State private var isShowingParticipants = false
    @State private var isShowingSettings = false
    /// The video that keeps the whole screen. Counts again when it goes off and comes back.
    @State private var pinnedId: String?
    /// The video of whoever was last heard for a while.
    @State private var speakingId: String?
    @State private var showsControls = true
    @State private var isFillSwitched = false
    /// Whether the buttons were there before a finger began to move the small picture.
    @State private var hadControls = false

    var body: some View {
        let session = self.session

        self.screen
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .environment(\.savesPower, session.isLowPower)
            .task {
                await session.join()
            }
            .task {
                await session.watchSpeakers()
            }
            .task {
                await self.followSpeakers()
            }
            .task {
                await session.glasses.watchBattery()
            }
            .task {
                await session.watchGlasses()
            }
            .onChange(of: session.cameraNotice) { _, notice in
                if let notice {
                    self.setShowsControls(true)
                    AccessibilityNotification.Announcement(notice).post()
                }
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
                self.isShowingSettings = false
                if phase == .ended(nil) {
                    self.close()
                }
            }
            .sheet(isPresented: self.$isShowingParticipants) {
                ParticipantsView(session: session)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: self.$isShowingSettings, onDismiss: {
                Task {
                    await session.applySettings()
                }
            }, content: {
                SettingsView(session: session)
            })
            .alert("Call ended", isPresented: .constant(self.endReason != nil)) {
                Button("OK", action: self.close)
            } message: {
                Text(self.endReason ?? "")
            }
            .alert("Your glasses are not connected", isPresented: Binding(get: { session.missingGlasses != nil && self.endReason == nil }, set: { _ in session.missingGlasses = nil }), presenting: session.missingGlasses) { source in
                if !session.isCameraOn {
                    Button("Use the iPhone's camera") {
                        Task {
                            await session.choose(source.phonePosition == .front ? .front : .back, turnsOn: true)
                        }
                    }
                }
                Button("Try anyway") {
                    Task {
                        await session.choose(source, turnsOn: true, isSure: true)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Take them out of the case, keep them near your iPhone and check that Meta AI shows them as connected.")
            }
            .alert("Something went wrong", isPresented: Binding(get: { session.problem != nil && self.endReason == nil && !self.isShowingParticipants }, set: { _ in session.problem = nil })) {
                Button("OK") {}
            } message: {
                Text(session.problem ?? "")
            }
    }

    private var screen: some View {
        let session = self.session
        let tiles = session.videoTiles
        let main = self.main(of: tiles)
        let hidesControls = main != nil && !self.showsControls

        return ZStack {
            Color.black
                .ignoresSafeArea()
            if let main {
                self.stage(main)
            }
            if !hidesControls {
                VStack(spacing: 12) {
                    self.header(tiles)
                    self.notice(main)
                    if let main {
                        Spacer(minLength: 0)
                        self.caption(main)
                        self.others(tiles.filter { $0.id != main.id })
                    } else if tiles.isEmpty {
                        PeopleView(session: session) {
                            self.isShowingParticipants = true
                        }
                    } else {
                        PicturesView(session: session) { tile in
                            self.pin(tile.id)
                        }
                    }
                    self.controls
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .transition(.opacity)
            }
        }
        .statusBarHidden(hidesControls)
        .persistentSystemOverlays(hidesControls ? .hidden : .automatic)
        // Out of the way after a moment, and again each time they were called back. With VoiceOver they stay.
        .task(id: "\(self.showsControls) \(self.pinnedId ?? "") \(self.isSideways) \(main == nil) \(self.isVoiceOverOn)") {
            guard
                self.showsControls, main != nil, self.pinnedId != nil || self.isSideways, !self.isVoiceOverOn,
                (try? await Task.sleep(for: .seconds(5))) != nil
            else {
                return
            }
            self.setShowsControls(false)
        }
        .onChange(of: main?.id) {
            self.isFillSwitched = false
            if main == nil {
                self.showsControls = true
            }
        }
        .onChange(of: main != nil, initial: true) { _, isLarge in
            ScreenRotation.isAllowed = isLarge
        }
        .onDisappear {
            ScreenRotation.isAllowed = false
        }
    }

    private var endReason: String? {
        if case let .ended(reason) = self.session.phase {
            return reason
        }
        return nil
    }

    private var isSideways: Bool { return self.verticalSizeClass == .compact }

    // MARK: - Which video is large

    private func main(of tiles: [VideoTile]) -> VideoTile? {
        if let pinned = tiles.first(where: { $0.id == self.pinnedId }) {
            return pinned
        }
        if self.showsAll, tiles.count > 1 {
            return nil
        }
        return tiles.first(where: { $0.isScreen })
            ?? tiles.first(where: { $0.id == self.speakingId })
            ?? tiles.first(where: { $0.id != VideoTile.ownId })
            ?? tiles.first
    }

    private func pin(_ id: String?) {
        self.pinnedId = id
        self.showsControls = true
    }

    private func setShowsControls(_ showsControls: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) {
            self.showsControls = showsControls
        }
    }

    /// Changes to someone else only once the last one has been quiet for two seconds, or the picture would jump about.
    private func followSpeakers() async {
        var lastHeard = Date.distantPast
        while !Task.isCancelled {
            let speakers = self.session.speakers
            let speaking = self.session.videoTiles.filter { tile in
                return !tile.isScreen && tile.id != VideoTile.ownId && tile.participantId.map(speakers.contains) == true
            }
            if speaking.contains(where: { $0.id == self.speakingId }) {
                lastHeard = .now
            } else if let next = speaking.first, Date.now.timeIntervalSince(lastHeard) > 2 {
                self.speakingId = next.id
                lastHeard = .now
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The large video. A tap shows or hides everything over it, a double tap switches between the whole picture and a
    /// full screen.
    private func stage(_ tile: VideoTile) -> some View {
        ZStack {
            VideoFeedSurface(feed: tile.feed, style: .wholeScreen(neverCuts: tile.isScreen, isSwitched: self.isFillSwitched))
                // A view of its own for each video, or two of them would draw into the same one.
                .id(tile.id)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    self.isFillSwitched.toggle()
                }
                .onTapGesture {
                    self.setShowsControls(!self.showsControls)
                }
                .accessibilityLabel("Video of \(tile.title)")
            if tile.id == VideoTile.ownId {
                CameraMessage(session: self.session)
            }
            if self.showsControls {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.45), location: 0),
                        .init(color: .clear, location: 0.22),
                        .init(color: .clear, location: 0.6),
                        .init(color: .black.opacity(0.5), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
            if tile.id == VideoTile.ownId, self.session.showsBubble {
                BubbleHandle(session: self.session, isFillSwitched: self.isFillSwitched) {
                    self.setShowsControls(!self.showsControls)
                } moved: { isMoving in
                    self.moveBubble(isMoving)
                }
            }
        }
    }

    /// The buttons make room for it. They stay away when it lands where they would cover it, until the next tap.
    private func moveBubble(_ isMoving: Bool) {
        if isMoving {
            self.hadControls = self.showsControls
            self.setShowsControls(false)
        } else if self.hadControls, self.session.bubbleCorner.isTop {
            self.setShowsControls(true)
        }
    }

    // MARK: - Above the video

    private func header(_ tiles: [VideoTile]) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(self.session.call.title)
                    .font(.headline)
                HStack(spacing: 6) {
                    Text(self.status)
                    if self.session.isLowPower {
                        Image(systemName: "leaf.fill")
                            .accessibilityLabel("Low power mode")
                    }
                }
                .font(.subheadline)
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(minHeight: 52)
            .darkGlass(in: Capsule())
            .accessibilityElement(children: .combine)
            if tiles.count > 1 {
                GlassButton(self.showsAll ? "Show who is speaking" : "Show all videos", image: self.showsAll ? "person.crop.rectangle.fill" : "square.grid.2x2.fill") {
                    self.pin(nil)
                    self.showsAll.toggle()
                }
            }
            GlassButton("Settings", image: "gearshape.fill") {
                self.isShowingSettings = true
            }
        }
        // Larger text would leave no room for the video.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var status: String {
        switch self.session.phase {
        case .joining:
            return "Connecting…"
        case .reconnecting:
            return "Reconnecting…"
        case .ended:
            return "Ended"
        case .connected:
            break
        }
        let speaker = self.session.sortedParticipants.first { !$0.isMe && self.session.speakers.contains($0.id) }
        if let speaker, let name = self.session.names[speaker.id], !name.isEmpty {
            return "\(name) is speaking"
        }
        return self.session.peopleText
    }

    /// What needs attention, and what our camera is doing while its video is not the large one.
    @ViewBuilder
    private func notice(_ main: VideoTile?) -> some View {
        let warning = self.session.cameraNotice ?? (self.session.isMutedByAdmin ? "An admin has muted you." : self.session.audioProblem.map { "Microphone: \($0)" })
        let camera = self.session.isCameraOn && main != nil && main?.id != VideoTile.ownId ? self.session.cameraMessage : nil
        if let text = warning ?? camera {
            Label(text, systemImage: warning != nil ? "exclamationmark.triangle.fill" : self.session.cameraSource.image)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .darkGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .leading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    // MARK: - Below the video

    private func caption(_ tile: VideoTile) -> some View {
        HStack(spacing: 10) {
            Text(tile.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .darkGlass(in: Capsule())
            if tile.id == self.pinnedId {
                Button {
                    self.pin(nil)
                } label: {
                    Label("Unpin", systemImage: "pin.slash.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                        .darkGlass(in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            if tile.id == VideoTile.ownId {
                CameraSwitch(session: self.session, size: 44)
            }
        }
        .foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// The other videos, small. A tap keeps that one on the whole screen.
    @ViewBuilder
    private func others(_ tiles: [VideoTile]) -> some View {
        if !tiles.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(tiles) { tile in
                        SmallPicture(session: self.session, tile: tile, height: self.isSideways ? 76 : 126) {
                            self.pin(tile.id)
                        }
                    }
                }
                // Room for the ring around whoever speaks.
                .padding(4)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    // MARK: - Buttons

    private var controls: some View {
        HStack(spacing: 4) {
            self.control(self.session.isMuted ? "Unmute" : "Mute", image: self.session.isMuted ? "mic.slash.fill" : "mic.fill", look: self.session.isMuted ? .off : .on) {
                await self.session.toggleMute()
            }
            .disabled(self.session.phase != .connected)
            self.cameraButton
            self.control(self.session.peopleText, image: "person.2.fill", look: .off) {
                self.isShowingParticipants = true
            }
            self.control("Leave", image: "phone.down.fill", look: .leave) {
                await self.session.leave()
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, self.isSideways ? 8 : 14)
        .padding(.bottom, self.isSideways ? 8 : 12)
        .frame(maxWidth: 480)
        .darkGlass(in: RoundedRectangle(cornerRadius: 38, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func control(_ title: String, image: String, look: ControlLabel.Look, action: @escaping () async -> Void) -> some View {
        Button {
            Task {
                await action()
            }
        } label: {
            ControlLabel(title: title, image: image, look: look, showsTitle: !self.isSideways)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// A tap turns the camera on or off, holding it offers the others.
    private var cameraButton: some View {
        Menu {
            CameraChoices(session: self.session, turnsOn: true)
        } label: {
            ControlLabel(title: self.cameraTitle, image: self.session.cameraSource.image, look: self.session.isCameraOn ? .on : .off, showsTitle: !self.isSideways)
        } primaryAction: {
            Task {
                await self.session.toggleCamera()
            }
        }
        .buttonStyle(.plain)
        .disabled(self.session.phase != .connected)
        .accessibilityLabel(self.cameraLabel)
        .accessibilityHint("Hold to choose another camera")
    }

    /// With the charge of the glasses, if they are connected.
    private var cameraTitle: String {
        let source = self.session.cameraSource
        guard source.usesGlasses, let battery = self.session.glasses.battery else {
            return source.shortTitle
        }
        return "\(source.shortTitle) \(battery.level)%"
    }

    private var cameraLabel: String {
        let label = self.session.isCameraOn ? "Turn the camera off" : "Turn the camera on: \(self.session.cameraSource.title)"
        return self.session.glasses.battery.map { "\(label). Glasses' battery \($0.level) %" } ?? label
    }
}

/// One of the round buttons at the bottom, with its name below.
private struct ControlLabel: View {
    enum Look {
        case on
        case off
        case leave
    }

    let title: String
    let image: String
    let look: Look
    let showsTitle: Bool

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: self.image)
                .font(.title2)
                .foregroundStyle(self.look == .on ? Color.black : Color.white)
                .frame(width: self.showsTitle ? 60 : 50, height: self.showsTitle ? 60 : 50)
                .background(self.background, in: Circle())
            if self.showsTitle {
                Text(self.title)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .opacity(self.isEnabled ? 1 : 0.5)
    }

    private var background: Color {
        switch self.look {
        case .on:
            return .white
        case .off:
            return .white.opacity(0.22)
        case .leave:
            return .signal
        }
    }
}

/// Everyone in the call while nobody has video on.
private struct PeopleView: View {
    let session: CallSession
    let showAll: () -> Void

    private static let maximumCount = 9

    var body: some View {
        let people = self.session.sortedParticipants

        VStack {
            if people.isEmpty {
                VStack(spacing: 24) {
                    Rings()
                        .frame(width: 170)
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 12)], spacing: 26) {
                            ForEach(people.prefix(Self.maximumCount)) { person in
                                self.view(of: person)
                            }
                        }
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                if people.count > Self.maximumCount {
                    Button("Show everyone", action: self.showAll)
                        .font(.body.weight(.semibold))
                        .frame(minHeight: 44)
                }
            }
        }
        .foregroundStyle(.white)
    }

    private func view(of person: Participant) -> some View {
        let name = person.isMe ? "You" : self.session.names[person.id] ?? "…"
        let isSpeaking = self.session.speakers.contains(person.id)
        return VStack(spacing: 10) {
            Avatar(telegram: self.session.telegram, id: person.id, name: self.session.names[person.id] ?? "", size: 88, isSpeaking: isSpeaking)
            HStack(spacing: 5) {
                if person.isMuted {
                    Image(systemName: "mic.slash.fill")
                        .font(.caption)
                }
                Text(name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(isSpeaking ? "speaking" : person.isMuted ? "muted" : "microphone on")")
    }
}
