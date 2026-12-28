import SwiftUI

/// All the videos on one screen, without scrolling. A tap makes one large, with the others in a strip below it.
struct PicturesView: View {
    let session: CallSession

    /// Stays set when that video goes off for a while, and counts again when it is back.
    @State private var pinnedId: String?

    private static let glassesId = "glasses"
    private static let spacing: CGFloat = 8

    private struct Tile: Identifiable {
        let id: String
        let title: String
        let feed: VideoFeed
    }

    var body: some View {
        GeometryReader { geometry in
            let tiles = self.tiles
            let pinned = tiles.firstIndex { $0.id == self.pinnedId }
            let frames = Self.frames(count: tiles.count, pinned: pinned, in: geometry.size)

            // Every video keeps its view when the layout changes. A new one would be black until the next picture.
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    let frame = frames[index]
                    self.view(of: tile, isPinned: index == pinned, canPin: tiles.count > 1)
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

    private var tiles: [Tile] {
        var tiles = self.session.pictures.map { picture in
            let name = self.session.names[picture.participantId] ?? ""
            return Tile(id: picture.id, title: picture.isScreen ? "\(name) (screen)" : name, feed: picture.feed)
        }
        if self.session.isCameraOn {
            tiles.insert(Tile(id: Self.glassesId, title: "Ray-Ban Meta (you)", feed: self.session.glassesFeed), at: 0)
        }
        return tiles
    }

    // MARK: - Where everything goes

    private static func frames(count: Int, pinned: Int?, in size: CGSize) -> [CGRect] {
        guard count > 0 else {
            return []
        }
        guard let pinned, count > 1 else {
            return self.grid(count, columns: count == 1 ? 1 : count <= 6 ? 2 : count <= 12 ? 3 : 4, in: CGRect(origin: .zero, size: size))
        }
        let others = count - 1
        let rows = others <= 4 ? 1 : others <= 10 ? 2 : 3
        let stripHeight = size.height * (rows == 1 ? 0.24 : rows == 2 ? 0.36 : 0.45)
        let strip = CGRect(x: 0, y: size.height - stripHeight, width: size.width, height: stripHeight)
        var frames = self.grid(others, columns: Int((Double(others) / Double(rows)).rounded(.up)), in: strip)
        frames.insert(CGRect(x: 0, y: 0, width: size.width, height: max(size.height - stripHeight - self.spacing, 0)), at: pinned)
        return frames
    }

    /// Fills the rectangle row by row. A last row with fewer videos is centered.
    private static func grid(_ count: Int, columns: Int, in area: CGRect) -> [CGRect] {
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        let width = max((area.width - CGFloat(columns - 1) * self.spacing) / CGFloat(columns), 0)
        let height = max((area.height - CGFloat(rows - 1) * self.spacing) / CGFloat(rows), 0)
        return (0 ..< count).map { index in
            let row = index / columns
            let inRow = min(count - row * columns, columns)
            let rowWidth = CGFloat(inRow) * width + CGFloat(inRow - 1) * self.spacing
            return CGRect(
                x: area.minX + (area.width - rowWidth) / 2 + CGFloat(index % columns) * (width + self.spacing),
                y: area.minY + CGFloat(row) * (height + self.spacing),
                width: width,
                height: height
            )
        }
    }

    // MARK: - One video

    private func view(of tile: Tile, isPinned: Bool, canPin: Bool) -> some View {
        VideoFeedSurface(feed: tile.feed)
            .overlay {
                if tile.id == Self.glassesId {
                    self.glassesMessage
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
                if canPin {
                    self.togglePin(tile)
                }
            }
            .overlay(alignment: .topTrailing) {
                if canPin {
                    Button {
                        self.togglePin(tile)
                    } label: {
                        Image(systemName: isPinned ? "pin.fill" : "pin")
                            .font(.caption)
                            .foregroundStyle(isPinned ? .black : .white)
                            .frame(width: 28, height: 28)
                            .background(isPinned ? Color.white : Color.black.opacity(0.5), in: Circle())
                            .padding(6)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(isPinned ? "Unpin \(tile.title)" : "Pin \(tile.title)")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func togglePin(_ tile: Tile) {
        self.pinnedId = self.pinnedId == tile.id ? nil : tile.id
    }

    @ViewBuilder
    private var glassesMessage: some View {
        if let message = self.session.glasses.state.message {
            ZStack {
                Color.black.opacity(0.75)
                VStack(spacing: 12) {
                    if case .connecting = self.session.glasses.state {
                        ProgressView()
                    }
                    Text(message)
                        .multilineTextAlignment(.center)
                        // The tile can be small.
                        .minimumScaleFactor(0.5)
                    if case .failed = self.session.glasses.state {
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
}
