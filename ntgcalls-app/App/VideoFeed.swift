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

/// Pictures on their way to the screen, from the glasses or from someone in the call. They do not pass through the main
/// thread, so that buttons keep working however many there are.
final class VideoFeed: @unchecked Sendable {
    private let lock = NSLock()
    private weak var view: VideoFeedView?
    private var renderer: AVSampleBufferVideoRenderer?
    private var rotation = 0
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

    @MainActor
    fileprivate func attach(_ view: VideoFeedView) {
        let renderer = view.displayLayer.sampleBufferRenderer
        let rotation = self.lock.withLock {
            self.view = view
            self.renderer = renderer
            return self.rotation
        }
        view.rotation = rotation
    }

    private func render(_ picture: LatestPictureQueue.Picture) {
        let (renderer, isTurned) = self.lock.withLock {
            let isTurned = self.rotation != picture.rotation
            self.rotation = picture.rotation
            return (self.renderer, isTurned)
        }
        if isTurned {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.lock.withLock { self.view }?.rotation = picture.rotation
                }
            }
        }
        guard let renderer, let sampleBuffer = Self.sampleBuffer(picture.pixelBuffer) else {
            return
        }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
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

struct VideoFeedSurface: UIViewRepresentable {
    let feed: VideoFeed

    func makeUIView(context: Context) -> VideoFeedView {
        return VideoFeedView()
    }

    func updateUIView(_ view: VideoFeedView, context: Context) {
        self.feed.attach(view)
    }
}

final class VideoFeedView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()

    var rotation = 0 {
        didSet {
            if self.rotation != oldValue {
                self.setNeedsLayout()
            }
        }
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

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let isSideways = self.rotation % 180 != 0
        self.displayLayer.transform = CATransform3DIdentity
        self.displayLayer.bounds = CGRect(
            x: 0,
            y: 0,
            width: isSideways ? self.bounds.height : self.bounds.width,
            height: isSideways ? self.bounds.width : self.bounds.height
        )
        self.displayLayer.position = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        self.displayLayer.transform = CATransform3DMakeRotation(CGFloat(self.rotation) * .pi / 180, 0, 0, 1)
        CATransaction.commit()
    }
}
