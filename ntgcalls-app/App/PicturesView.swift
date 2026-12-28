import SwiftUI

/// One video in the call: someone's camera or screen, or our own.
struct VideoTile: Identifiable {
    static let ownId = "own"

    let id: String
    let title: String
    let feed: VideoFeed
    let isScreen: Bool
}

extension CallSession {
    var videoTiles: [VideoTile] {
        var tiles = self.pictures.map { picture in
            let name = self.names[picture.participantId] ?? ""
            return VideoTile(id: picture.id, title: picture.isScreen ? "\(name) (screen)" : name, feed: picture.feed, isScreen: picture.isScreen)
        }
        if self.isCameraOn {
            tiles.insert(VideoTile(id: VideoTile.ownId, title: self.ownTitle, feed: self.ownFeed, isScreen: false), at: 0)
        }
        return tiles
    }
}

/// All the videos next to each other, without scrolling. A tap on one gives it the whole screen.
struct PicturesView: View {
    let session: CallSession
    let pin: (VideoTile) -> Void

    private static let spacing: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            let tiles = self.session.videoTiles
            let frames = Self.frames(count: tiles.count, in: geometry.size)

            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    let frame = frames[index]
                    self.view(of: tile)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
                if tiles.isEmpty, self.session.phase == .connected {
                    Text("Nobody has video on.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// Fills the space row by row. A last row with fewer videos is centered.
    private static func frames(count: Int, in size: CGSize) -> [CGRect] {
        guard count > 0 else {
            return []
        }
        let columns = count == 1 ? 1 : count <= 6 ? 2 : count <= 12 ? 3 : 4
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        let width = max((size.width - CGFloat(columns - 1) * self.spacing) / CGFloat(columns), 0)
        let height = max((size.height - CGFloat(rows - 1) * self.spacing) / CGFloat(rows), 0)
        return (0 ..< count).map { index in
            let row = index / columns
            let inRow = min(count - row * columns, columns)
            let rowWidth = CGFloat(inRow) * width + CGFloat(inRow - 1) * self.spacing
            return CGRect(
                x: (size.width - rowWidth) / 2 + CGFloat(index % columns) * (width + self.spacing),
                y: CGFloat(row) * (height + self.spacing),
                width: width,
                height: height
            )
        }
    }

    private func view(of tile: VideoTile) -> some View {
        VideoFeedSurface(feed: tile.feed)
            .overlay {
                if tile.id == VideoTile.ownId {
                    CameraMessage(session: self.session)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(tile.title)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                self.pin(tile)
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    self.pin(tile)
                } label: {
                    Image(systemName: "pin")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.black.opacity(0.5), in: Circle())
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Show \(tile.title) on the whole screen")
            }
            .overlay(alignment: .topLeading) {
                if tile.id == VideoTile.ownId {
                    CameraSwitch(session: self.session)
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// The cameras to choose from, for a menu.
struct CameraChoices: View {
    let session: CallSession
    /// Whether choosing one also turns it on.
    var turnsOn = false

    var body: some View {
        Picker("Camera", selection: Binding(get: { self.session.cameraSource }, set: { source in
            Task {
                await self.session.use(source)
                if self.turnsOn, !self.session.isCameraOn {
                    await self.session.toggleCamera()
                }
            }
        })) {
            ForEach(CameraSource.allCases) { source in
                Label(source.title, systemImage: source.image).tag(source)
            }
        }
        .pickerStyle(.inline)
        if self.session.cameraSource.isDouble {
            Button("Swap large and small", systemImage: "arrow.up.arrow.down") {
                self.session.swapCameras()
            }
        }
    }
}

/// The small button on our own video.
struct CameraSwitch: View {
    let session: CallSession
    var size: CGFloat = 28

    var body: some View {
        Menu {
            CameraChoices(session: self.session)
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(self.size > 30 ? .title3 : .caption)
                .foregroundStyle(.white)
                .frame(width: self.size, height: self.size)
                .background(Color.black.opacity(0.5), in: Circle())
        }
        .accessibilityLabel("Switch camera")
    }
}

/// What our camera is doing while it sends no picture.
struct CameraMessage: View {
    let session: CallSession

    var body: some View {
        if let message = self.session.cameraMessage {
            ZStack {
                Color.black.opacity(0.75)
                VStack(spacing: 12) {
                    if self.isBusy {
                        ProgressView()
                    }
                    Text(message)
                        .multilineTextAlignment(.center)
                        // The tile can be small.
                        .minimumScaleFactor(0.5)
                    if self.canTryGlassesAgain {
                        Button("Try again") {
                            self.session.glasses.start()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(8)
            }
            .foregroundStyle(.white)
        }
    }

    private var isBusy: Bool {
        if self.session.phoneCamera.state == .starting {
            return true
        }
        if case .connecting = self.session.glasses.state {
            return true
        }
        return false
    }

    private var canTryGlassesAgain: Bool {
        if self.session.cameraSource.usesGlasses, case .failed = self.session.glasses.state {
            return true
        }
        return false
    }
}

/// One video on the whole screen, which may be turned sideways. A tap shows or hides the buttons, a double tap switches
/// between the whole picture and a full screen.
struct PinnedView<Controls: View>: View {
    let session: CallSession
    let tile: VideoTile
    let pin: (VideoTile?) -> Void
    @ViewBuilder let controls: () -> Controls

    @State private var showsControls = true
    @State private var isFillSwitched = false

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            VideoFeedSurface(feed: self.tile.feed, style: .wholeScreen(neverCuts: self.tile.isScreen, isSwitched: self.isFillSwitched))
                // A view of its own for each video, or two of them would draw into the same one.
                .id(self.tile.id)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    self.isFillSwitched.toggle()
                }
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        self.showsControls.toggle()
                    }
                }
                .accessibilityLabel(self.tile.title)
            if self.tile.id == VideoTile.ownId {
                CameraMessage(session: self.session)
            }
            if self.showsControls {
                self.buttons
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!self.showsControls)
        .persistentSystemOverlays(self.showsControls ? .automatic : .hidden)
        // Out of the way after a moment, and again each time they were called back.
        .task(id: self.showsControls) {
            guard self.showsControls, (try? await Task.sleep(for: .seconds(5))) != nil else {
                return
            }
            withAnimation(.easeInOut(duration: 0.2)) {
                self.showsControls = false
            }
        }
        .onChange(of: self.tile.id) {
            self.isFillSwitched = false
        }
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            HStack {
                Text(self.tile.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if self.tile.id == VideoTile.ownId {
                    CameraSwitch(session: self.session, size: 44)
                }
                Button {
                    self.pin(nil)
                } label: {
                    Image(systemName: "pin.slash.fill")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel("Back to all videos")
            }
            .foregroundStyle(.white)
            Spacer()
            self.others
            self.controls()
        }
        .padding()
    }

    /// The other videos, small. A tap gives that one the screen.
    @ViewBuilder
    private var others: some View {
        let others = self.session.videoTiles.filter { $0.id != self.tile.id }
        if !others.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(others) { other in
                        VideoFeedSurface(feed: other.feed)
                            .frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                self.pin(other)
                            }
                            .accessibilityLabel(other.title)
                            .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}
