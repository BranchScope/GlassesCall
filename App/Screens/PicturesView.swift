import SwiftUI

/// One video in the call: someone's camera or screen, or our own.
struct VideoTile: Identifiable {
    static let ownId = "own"

    let id: String
    let title: String
    let feed: VideoFeed
    let isScreen: Bool
    /// nil for ours.
    var participantId: Int64?
}

extension CallSession {
    var videoTiles: [VideoTile] {
        var tiles = self.pictures.map { picture in
            let name = self.names[picture.participantId] ?? ""
            return VideoTile(id: picture.id, title: picture.isScreen ? "\(name) (screen)" : name, feed: picture.feed, isScreen: picture.isScreen, participantId: picture.participantId)
        }
        if self.isCameraOn {
            tiles.insert(VideoTile(id: VideoTile.ownId, title: self.ownTitle, feed: self.ownFeed, isScreen: false), at: 0)
        }
        return tiles
    }

    func isSpeaking(_ tile: VideoTile) -> Bool {
        return !tile.isScreen && tile.participantId.map(self.speakers.contains) == true
    }

    var canTryGlassesAgain: Bool {
        if self.cameraSource.usesGlasses, case .failed = self.glasses.state {
            return true
        }
        return false
    }
}

/// All the videos in the same size, without scrolling. A tap on one gives it the whole screen.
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
        let outline = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return VideoFeedSurface(feed: tile.feed)
            .overlay {
                if tile.id == VideoTile.ownId {
                    CameraMessage(session: self.session)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                self.pin(tile)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(tile.title)
            .accessibilityHint("Shows this video on the whole screen")
            .accessibilityAddTraits(.isButton)
            .overlay(alignment: .bottomLeading) {
                Text(tile.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topTrailing) {
                if tile.id == VideoTile.ownId {
                    CameraSwitch(session: self.session, size: 44)
                        .padding(6)
                }
            }
            .clipShape(outline)
            .overlay {
                outline
                    .strokeBorder(.white, lineWidth: self.session.isSpeaking(tile) ? 4 : 0)
                    .allowsHitTesting(false)
            }
    }
}

/// One of the videos in the row below the large one.
struct SmallPicture: View {
    let session: CallSession
    let tile: VideoTile
    let height: CGFloat
    let action: () -> Void

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 20, style: .continuous)

        VideoFeedSurface(feed: self.tile.feed, style: .wholeScreen(neverCuts: self.tile.isScreen, isSwitched: false))
            .overlay {
                if self.tile.id == VideoTile.ownId, self.session.cameraMessage != nil {
                    ZStack {
                        Color.black.opacity(0.75)
                        if self.session.canTryGlassesAgain {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title2)
                        } else {
                            ProgressView()
                        }
                    }
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(self.tile.id == VideoTile.ownId ? "You" : self.tile.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .shadow(color: .black, radius: 3)
                    .padding(8)
            }
            .foregroundStyle(.white)
            .frame(width: self.height * 0.75, height: self.height)
            .clipShape(outline)
            .overlay {
                outline
                    .stroke(.white.opacity(self.session.isSpeaking(self.tile) ? 1 : 0.35), lineWidth: self.session.isSpeaking(self.tile) ? 4 : 1)
            }
            .contentShape(outline)
            .onTapGesture(perform: self.action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(self.tile.title)
            .accessibilityHint("Shows this video on the whole screen")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, self.action)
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
                await self.session.choose(source, turnsOn: self.turnsOn)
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
    let size: CGFloat

    var body: some View {
        Menu {
            CameraChoices(session: self.session)
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                .font(.body)
                .foregroundStyle(.white)
                .frame(width: self.size, height: self.size)
                .background(Color.black.opacity(0.6), in: Circle())
        }
        .accessibilityLabel("Switch camera")
    }
}

/// Lies unseen over the small picture of two cameras, which is part of the video itself, and moves it to another corner.
struct BubbleHandle: View {
    let session: CallSession
    /// Whether the video fills the screen, as in `VideoFeedSurface.Style.wholeScreen`.
    let isFillSwitched: Bool
    let tapped: () -> Void
    /// true when a finger begins to move it, false when it lets go.
    let moved: (Bool) -> Void

    private struct Drag: Equatable {
        let distance: CGSize
        /// With the swing it has when the finger lets go.
        let end: CGSize
    }

    /// Goes back to nil by itself, also when iOS takes the finger away from us.
    @GestureState private var drag: Drag?

    var body: some View {
        GeometryReader { geometry in
            let video = self.videoSize(in: geometry.size)
            let size = Bubble.size(isSideways: self.session.isBubbleSideways)
            let center = Bubble.center(in: self.session.bubbleCorner, isSideways: self.session.isBubbleSideways)

            Color.clear
                .frame(width: video.width * size.width, height: video.height * size.height)
                .contentShape(Rectangle())
                .onTapGesture(perform: self.tapped)
                .gesture(
                    DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .updating(self.$drag) { value, drag, _ in
                            drag = Drag(distance: value.translation, end: value.predictedEndTranslation)
                        }
                )
                .accessibilityElement()
                .accessibilityLabel("Small camera picture")
                .accessibilityValue(self.session.bubbleCorner.title)
                .accessibilityActions {
                    ForEach(Bubble.Corner.allCases) { corner in
                        Button("Move to \(corner.title.lowercased())") {
                            self.session.putBubble(in: corner)
                        }
                    }
                }
                .position(
                    x: geometry.size.width / 2 + (center.x - 0.5) * video.width,
                    y: geometry.size.height / 2 + (center.y - 0.5) * video.height
                )
                .onChange(of: self.drag) { previous, drag in
                    guard video.width > 0, video.height > 0 else {
                        return
                    }
                    if let drag {
                        if previous == nil {
                            self.moved(true)
                        }
                        self.session.holdBubble(at: CGPoint(x: center.x + drag.distance.width / video.width, y: center.y + drag.distance.height / video.height))
                    } else if let previous {
                        let end = CGPoint(x: center.x + previous.end.width / video.width, y: center.y + previous.end.height / video.height)
                        self.session.putBubble(in: Bubble.Corner(nearestTo: end))
                        self.moved(false)
                    }
                }
        }
        .ignoresSafeArea()
    }

    /// Our video is always upright, so this is what `VideoFeedView` makes of it.
    private func videoSize(in screen: CGSize) -> CGSize {
        let fills = (screen.height > screen.width) != self.isFillSwitched
        let widthForHeight = screen.height * Bubble.wholeShape
        let width = fills ? max(screen.width, widthForHeight) : min(screen.width, widthForHeight)
        return CGSize(width: width, height: width / Bubble.wholeShape)
    }
}

/// What our camera is doing while it sends no picture.
struct CameraMessage: View {
    let session: CallSession

    var body: some View {
        if let message = self.session.cameraMessage {
            ZStack {
                Color.black.opacity(0.75)
                    .ignoresSafeArea()
                    // A tap is for the video behind it.
                    .allowsHitTesting(false)
                VStack(spacing: 12) {
                    if self.isBusy {
                        ProgressView()
                    }
                    Text(message)
                        .multilineTextAlignment(.center)
                        // The tile can be small.
                        .minimumScaleFactor(0.5)
                    if self.session.canTryGlassesAgain {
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
}
