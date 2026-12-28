import AVFoundation
import SwiftUI

/// Hands pictures to a queue of its own, one at a time. When they come faster than they can be handled, only the newest
/// one waits: a late picture is worth nothing in a call.
final class LatestPictureQueue: @unchecked Sendable {
    struct Picture {
        let pixelBuffer: CVPixelBuffer
        /// In degrees, clockwise.
        let rotation: Int
    }

    private let queue: DispatchQueue
    private let handler: (Picture) -> Void
    private let lock = NSLock()
    private var waiting: Picture?
    private var isBusy = false

    init(label: String, handler: @escaping (Picture) -> Void) {
        self.queue = DispatchQueue(label: label, qos: .userInitiated)
        self.handler = handler
    }

    /// Can be called on any thread and returns at once. Returns false when an older picture had to go.
    @discardableResult
    func add(_ picture: Picture) -> Bool {
        let (isFirst, mustStart) = self.lock.withLock {
            let isFirst = self.waiting == nil
            let mustStart = !self.isBusy
            self.waiting = picture
            self.isBusy = true
            return (isFirst, mustStart)
        }
        if mustStart {
            self.queue.async {
                self.work()
            }
        }
        return isFirst
    }

    private func work() {
        while let picture = self.next() {
            autoreleasepool {
                self.handler(picture)
            }
        }
    }

    private func next() -> Picture? {
        return self.lock.withLock {
            let picture = self.waiting
            self.waiting = nil
            self.isBusy = picture != nil
            return picture
        }
    }
}

/// Pictures on their way to the screen, from us or from someone in the call. They do not pass through the main thread, so
/// that buttons keep working however many there are.
///
/// Has one view for as long as it lives, which moves to wherever the video is shown. A new view for each place left the
/// video standing still after it was pinned.
final class VideoFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var view: VideoFeedView?
    private var renderer: AVSampleBufferVideoRenderer?
    private var shape = VideoShape()
    /// Shown again at once in a new view. A shared screen can go without a new picture for long.
    private var lastPicture: LatestPictureQueue.Picture?
    private var hasReportedFailure = false
    private let shownHandler: (() -> Void)?
    private lazy var queue = LatestPictureQueue(label: "video-feed") { [weak self] picture in
        self?.render(picture)
    }

    init(shownHandler: (() -> Void)? = nil) {
        self.shownHandler = shownHandler
        _ = self.queue
    }

    /// Can be called on any thread.
    func show(_ pixelBuffer: CVPixelBuffer, rotation: Int = 0) {
        self.queue.add(LatestPictureQueue.Picture(pixelBuffer: pixelBuffer, rotation: rotation))
    }

    deinit {
        // The last one to let go may be on any thread, but views belong to the main thread.
        if let view = self.view {
            DispatchQueue.main.async {
                _ = view
            }
        }
    }

    /// For the front camera: people expect to see themselves as in a mirror. The others see it the right way round.
    @MainActor
    func setMirrored(_ isMirrored: Bool) {
        self.surface.isMirrored = isMirrored
    }

    @MainActor
    fileprivate var surface: VideoFeedView {
        if let view = self.lock.withLock({ self.view }) {
            return view
        }
        let view = VideoFeedView()
        let renderer = view.displayLayer.sampleBufferRenderer
        view.shownHandler = { [weak self] in
            self?.repeatLastPicture()
        }
        view.shape = self.lock.withLock {
            self.view = view
            self.renderer = renderer
            return self.shape
        }
        return view
    }

    /// iOS can forget the picture while the view is nowhere on the screen.
    private func repeatLastPicture() {
        if let picture = self.lock.withLock({ self.lastPicture }) {
            self.queue.add(picture)
        }
    }

    private func render(_ picture: LatestPictureQueue.Picture) {
        let shape = VideoShape(
            width: CVPixelBufferGetWidth(picture.pixelBuffer),
            height: CVPixelBufferGetHeight(picture.pixelBuffer),
            rotation: picture.rotation
        )
        let (renderer, isChanged) = self.lock.withLock {
            let isChanged = self.shape != shape
            self.shape = shape
            self.lastPicture = picture
            return (self.renderer, isChanged)
        }
        if isChanged {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.lock.withLock { self.view }?.shape = shape
                }
            }
        }
        guard let renderer, let sampleBuffer = Self.sampleBuffer(picture.pixelBuffer) else {
            return
        }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            if renderer.status == .failed, !self.hasReportedFailure {
                self.hasReportedFailure = true
                CallLog.shared.write(.video, "iOS stopped showing a video: \(renderer.error?.localizedDescription ?? "no reason given"). Going on.", level: .warning)
            }
            renderer.flush()
        }
        renderer.enqueue(sampleBuffer)
        self.shownHandler?()
    }

    private static func sampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else {
            return nil
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else {
            return nil
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately as NSString] = true
        }
        return sampleBuffer
    }
}

struct VideoShape: Equatable {
    var width = 0
    var height = 0
    /// In degrees, clockwise.
    var rotation = 0

    var isSideways: Bool { return self.rotation % 180 != 0 }
    /// As it is seen, after turning.
    var isUpright: Bool { return self.isSideways ? self.width > self.height : self.height > self.width }
}

struct VideoFeedSurface: UIViewRepresentable {
    enum Style: Equatable {
        /// The whole picture, with bars where it does not fit.
        case tile
        /// An upright video fills the upright screen, which cuts off a little at the sides. Everything else is shown whole.
        /// `neverCuts` is for shared screens, which may have text at the sides. `isSwitched` turns all of that around.
        case wholeScreen(neverCuts: Bool, isSwitched: Bool)
    }

    let feed: VideoFeed
    var style = Style.tile

    func makeUIView(context: Context) -> VideoFeedPlace {
        return VideoFeedPlace()
    }

    func updateUIView(_ place: VideoFeedPlace, context: Context) {
        place.show(self.feed.surface, style: self.style)
    }
}

/// Where a video is shown. The place that came last has it; an earlier one does not take it back.
final class VideoFeedPlace: UIView {
    private weak var surface: VideoFeedView?

    fileprivate func show(_ surface: VideoFeedView, style: VideoFeedSurface.Style) {
        if self.surface !== surface {
            if let old = self.surface, old.superview === self {
                old.removeFromSuperview()
            }
            self.surface = surface
            self.addSubview(surface)
            self.setNeedsLayout()
        }
        if surface.superview === self {
            surface.style = style
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let surface = self.surface, surface.superview === self {
            surface.frame = self.bounds
        }
    }
}

final class VideoFeedView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Called when the view comes onto the screen.
    fileprivate var shownHandler: (() -> Void)?

    var isMirrored = false {
        didSet {
            if self.isMirrored != oldValue {
                self.setNeedsLayout()
            }
        }
    }

    var shape = VideoShape() {
        didSet {
            if self.shape != oldValue {
                self.setNeedsLayout()
            }
        }
    }

    var style = VideoFeedSurface.Style.tile {
        didSet {
            if self.style != oldValue {
                self.setNeedsLayout()
            }
        }
    }

    private var fills: Bool {
        guard case let .wholeScreen(neverCuts, isSwitched) = self.style else {
            return false
        }
        let fillsAtFirst = !neverCuts && self.shape.isUpright && self.bounds.height > self.bounds.width
        return fillsAtFirst != isSwitched
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.backgroundColor = .black
        self.displayLayer.videoGravity = .resizeAspect
        self.layer.addSublayer(self.displayLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window != nil {
            self.shownHandler?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let isSideways = self.shape.isSideways
        self.displayLayer.videoGravity = self.fills ? .resizeAspectFill : .resizeAspect
        self.displayLayer.transform = CATransform3DIdentity
        self.displayLayer.bounds = CGRect(
            x: 0,
            y: 0,
            width: isSideways ? self.bounds.height : self.bounds.width,
            height: isSideways ? self.bounds.width : self.bounds.height
        )
        self.displayLayer.position = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        let turned = CATransform3DMakeRotation(CGFloat(self.shape.rotation) * .pi / 180, 0, 0, 1)
        self.displayLayer.transform = self.isMirrored ? CATransform3DConcat(turned, CATransform3DMakeScale(-1, 1, 1)) : turned
        CATransaction.commit()
    }
}
