import CoreGraphics

/// The small picture that lies over the large one while two cameras film. All places and sizes are parts of the whole
/// picture, from 0 to 1, counted from the top left. The whole picture is always upright, 9:16.
enum Bubble {
    enum Corner: String, CaseIterable, Identifiable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight

        var id: String { return self.rawValue }
        var isLeft: Bool { return self == .topLeft || self == .bottomLeft }
        var isTop: Bool { return self == .topLeft || self == .topRight }

        var title: String {
            switch self {
            case .topLeft:
                return "Top left"
            case .topRight:
                return "Top right"
            case .bottomLeft:
                return "Bottom left"
            case .bottomRight:
                return "Bottom right"
            }
        }

        init(nearestTo point: CGPoint) {
            if point.y < 0.5 {
                self = point.x < 0.5 ? .topLeft : .topRight
            } else {
                self = point.x < 0.5 ? .bottomLeft : .bottomRight
            }
        }
    }

    /// Width divided by height.
    static let wholeShape: CGFloat = 9.0 / 16.0
    /// A phone that shows the video on its whole screen cuts off this much on each side, since screens are up to 9:20.
    private static let cutOff: CGFloat = 0.1
    private static let sideMargin: CGFloat = 0.03
    /// Clocks, names and buttons lie over the top and the bottom.
    private static let endMargin: CGFloat = 0.15

    /// `isSideways` when the camera in it is held sideways.
    static func size(isSideways: Bool) -> CGSize {
        // As a part of the whole, something of the same shape is as wide as it is high.
        return isSideways ? CGSize(width: 0.45, height: 0.45 * self.wholeShape * self.wholeShape) : CGSize(width: 0.3, height: 0.3)
    }

    static func center(in corner: Corner, isSideways: Bool) -> CGPoint {
        let size = self.size(isSideways: isSideways)
        let x = self.cutOff + self.sideMargin + size.width / 2
        let y = self.endMargin + size.height / 2
        return CGPoint(x: corner.isLeft ? x : 1 - x, y: corner.isTop ? y : 1 - y)
    }

    /// While a finger moves it, it may go a little further out than where it comes to rest.
    static func limited(_ center: CGPoint, isSideways: Bool) -> CGPoint {
        let size = self.size(isSideways: isSideways)
        let x = self.cutOff + size.width / 2
        let y = 0.04 + size.height / 2
        return CGPoint(x: min(max(center.x, x), 1 - x), y: min(max(center.y, y), 1 - y))
    }
}
