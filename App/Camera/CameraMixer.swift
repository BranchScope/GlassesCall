import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// What the others see of us.
enum CameraSource: String, CaseIterable, Identifiable {
    case glasses
    case front
    case back
    case glassesAndFront
    case glassesAndBack

    var id: String { return self.rawValue }

    var usesGlasses: Bool { return self != .front && self != .back }
    var isDouble: Bool { return self == .glassesAndFront || self == .glassesAndBack }

    var phonePosition: AVCaptureDevice.Position? {
        switch self {
        case .glasses:
            return nil
        case .front, .glassesAndFront:
            return .front
        case .back, .glassesAndBack:
            return .back
        }
    }

    var title: String {
        switch self {
        case .glasses:
            return "Glasses"
        case .front:
            return "iPhone, front"
        case .back:
            return "iPhone, back"
        case .glassesAndFront:
            return "Glasses and front"
        case .glassesAndBack:
            return "Glasses and back"
        }
    }

    /// For below the round button.
    var shortTitle: String {
        switch self {
        case .glasses:
            return "Glasses"
        case .front:
            return "Front"
        case .back:
            return "Back"
        case .glassesAndFront, .glassesAndBack:
            return "Both"
        }
    }

    var image: String {
        switch self {
        case .glasses:
            return "eyeglasses"
        case .front:
            return "person.crop.square"
        case .back:
            return "camera"
        case .glassesAndFront, .glassesAndBack:
            return "pip"
        }
    }
}

/// Makes one video out of the glasses and the iPhone's camera. One camera alone goes through untouched.
final class CameraMixer: @unchecked Sendable {
    enum Camera {
        case glasses
        case phone
    }

    /// Called on any thread with what the others are to see.
    var handler: ((CVPixelBuffer) -> Void)?
    /// Called on any thread when the camera in the bubble is turned: true for sideways.
    var bubbleHandler: ((Bool) -> Void)?

    private struct Picture {
        let pixelBuffer: CVPixelBuffer
        let arrival: Double
    }

    private struct Storage {
        var large = Camera.glasses
        /// nil for one camera alone.
        var small: Camera?
        var size = CGSize(width: 720, height: 1280)
        var glasses: Picture?
        var phone: Picture?
        /// iOS lets nobody draw with the graphics chip in the background, and stops the iPhone's camera there.
        var isInBackground = false

        var corner = Bubble.Corner.topRight
        var isBubbleSideways = false
        /// Where a finger holds the bubble.
        var heldCenter: CGPoint?
        /// Where it was let go, and when. From there it glides into its corner.
        var release: (center: CGPoint, time: Double)?

        func bubbleCenter(at time: Double) -> CGPoint {
            if let heldCenter = self.heldCenter {
                return heldCenter
            }
            let rest = Bubble.center(in: self.corner, isSideways: self.isBubbleSideways)
            guard let release = self.release, time - release.time < CameraMixer.glideTime else {
                return rest
            }
            let left = pow(1 - max(time - release.time, 0) / CameraMixer.glideTime, 3)
            return CGPoint(x: rest.x + (release.center.x - rest.x) * left, y: rest.y + (release.center.y - rest.y) * left)
        }

        subscript(camera: Camera) -> Picture? {
            get {
                return camera == .glasses ? self.glasses : self.phone
            }
            set {
                if camera == .glasses {
                    self.glasses = newValue
                } else {
                    self.phone = newValue
                }
            }
        }
    }

    /// Older pictures belong to a camera that has stopped.
    private static let longestWait = 1.0
    private static let glideTime = 0.35

    private let lock = NSLock()
    private var storage = Storage()
    private var observers: [NSObjectProtocol] = []
    private lazy var drawing = LatestPictureQueue(label: "camera-mixer") { [weak self] _ in
        self?.draw()
    }

    // Used while drawing only.
    private let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    init() {
        _ = self.drawing
        for (name, isInBackground) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            self.observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.lock.withLock { self?.storage.isInBackground = isInBackground }
            })
        }
    }

    deinit {
        self.observers.forEach(NotificationCenter.default.removeObserver)
    }

    func show(large: Camera, small: Camera?, isLowPower: Bool) {
        self.lock.withLock {
            self.storage.large = large
            self.storage.small = small
            self.storage.size = isLowPower ? CGSize(width: 540, height: 960) : CGSize(width: 720, height: 1280)
            self.storage.glasses = nil
            self.storage.phone = nil
        }
    }

    /// Whether this camera sets the pace.
    func isLarge(_ camera: Camera) -> Bool {
        return self.lock.withLock { self.storage.large == camera }
    }

    // MARK: - The bubble

    func holdBubble(at center: CGPoint) {
        self.lock.withLock {
            self.storage.heldCenter = Bubble.limited(center, isSideways: self.storage.isBubbleSideways)
        }
    }

    /// Lets go of it, and has it glide from where it is.
    func putBubble(in corner: Bubble.Corner) {
        let now = ProcessInfo.processInfo.systemUptime
        self.lock.withLock {
            self.storage.release = (self.storage.bubbleCenter(at: now), now)
            self.storage.heldCenter = nil
            self.storage.corner = corner
        }
    }

    /// Returns the new value if the camera in the bubble was turned.
    private func followBubbleShape(_ pixelBuffer: CVPixelBuffer, from camera: Camera) -> Bool? {
        let isSideways = CVPixelBufferGetWidth(pixelBuffer) > CVPixelBufferGetHeight(pixelBuffer)
        return self.lock.withLock {
            guard camera == self.storage.small, isSideways != self.storage.isBubbleSideways else {
                return nil
            }
            self.storage.isBubbleSideways = isSideways
            return isSideways
        }
    }

    // MARK: - Pictures

    func add(_ pixelBuffer: CVPixelBuffer, from camera: Camera) {
        if let isSideways = self.followBubbleShape(pixelBuffer, from: camera) {
            self.bubbleHandler?(isSideways)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let (passes, mustDraw) = self.lock.withLock { () -> (Bool, Bool) in
            guard let small = self.storage.small else {
                // Late pictures of a camera that was just switched off.
                return (camera == self.storage.large, false)
            }
            self.storage[camera] = Picture(pixelBuffer: pixelBuffer, arrival: now)
            let other = camera == self.storage.large ? small : self.storage.large
            let isAlone = self.storage[other].map { now - $0.arrival > Self.longestWait } ?? true
            if isAlone || self.storage.isInBackground {
                return (isAlone || camera == .glasses, false)
            }
            // The small one waits for the large one, unless that takes long.
            let largeAge = self.storage[self.storage.large].map { now - $0.arrival } ?? .infinity
            return (false, camera == self.storage.large || largeAge > 0.25)
        }
        if passes {
            self.handler?(pixelBuffer)
        } else if mustDraw {
            self.drawing.add(LatestPictureQueue.Picture(pixelBuffer: pixelBuffer, rotation: 0))
        }
    }

    // MARK: - Drawing

    private func draw() {
        let storage = self.lock.withLock { self.storage }
        guard
            let smallCamera = storage.small, !storage.isInBackground,
            let large = storage[storage.large], let small = storage[smallCamera],
            let output = self.makeBuffer(storage.size)
        else {
            return
        }
        let canvas = CGRect(origin: .zero, size: storage.size)
        let bubbleSize = Bubble.size(isSideways: storage.isBubbleSideways)
        let center = storage.bubbleCenter(at: ProcessInfo.processInfo.systemUptime)
        let width = (canvas.width * bubbleSize.width).rounded()
        let height = (canvas.height * bubbleSize.height).rounded()
        // Core Image counts from the bottom.
        let frame = CGRect(
            x: (canvas.width * center.x - width / 2).rounded(),
            y: (canvas.height * (1 - center.y) - height / 2).rounded(),
            width: width,
            height: height
        )
        let radius = (min(width, height) * 0.17).rounded()
        let border = canvas.width / 360

        var image = Self.place(CIImage(cvPixelBuffer: large.pixelBuffer), in: canvas).composited(over: CIImage(color: .black).cropped(to: canvas))

        // A fine light edge, so that it stands out from a large picture that looks the same.
        let edge = Self.rounded(frame.insetBy(dx: -border, dy: -border), radius: radius + border, color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.4))
        let shape = Self.rounded(frame, radius: radius, color: .black)
        let smallImage = Self.place(CIImage(cvPixelBuffer: small.pixelBuffer), in: frame).composited(over: CIImage(color: .black).cropped(to: frame))
        let bubble = smallImage.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: shape])
        image = bubble.composited(over: edge.composited(over: image)).cropped(to: canvas)

        self.context.render(image, to: output, bounds: canvas, colorSpace: nil)
        self.handler?(output)
    }

    private static func rounded(_ area: CGRect, radius: CGFloat, color: CIColor) -> CIImage {
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = area
        filter.radius = Float(radius)
        filter.color = color
        return filter.outputImage ?? CIImage(color: color).cropped(to: area)
    }

    /// Fills the rectangle if the picture has a similar shape, otherwise shows all of it.
    private static func place(_ image: CIImage, in area: CGRect) -> CIImage {
        let size = image.extent.size
        guard size.width > 0, size.height > 0 else {
            return image
        }
        let widthFactor = area.width / size.width
        let heightFactor = area.height / size.height
        let isSimilar = max(widthFactor, heightFactor) / min(widthFactor, heightFactor) < 1.4
        let factor = isSimilar ? max(widthFactor, heightFactor) : min(widthFactor, heightFactor)
        return image
            .samplingLinear()
            .transformed(by: CGAffineTransform(translationX: -image.extent.midX, y: -image.extent.midY)
                .concatenating(CGAffineTransform(scaleX: factor, y: factor))
                .concatenating(CGAffineTransform(translationX: area.midX, y: area.midY)))
            .cropped(to: area)
    }

    private func makeBuffer(_ size: CGSize) -> CVPixelBuffer? {
        if self.pool == nil || self.poolSize != size {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            self.pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &self.pool)
            self.poolSize = size
        }
        guard let pool = self.pool else {
            return nil
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        if let buffer {
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        return buffer
    }
}
