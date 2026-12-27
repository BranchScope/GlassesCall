import AVFoundation
import SwiftUI

/// Pictures on their way to the screen, from the glasses or from someone in the call.
final class VideoFeed: @unchecked Sendable {
    @MainActor fileprivate weak var view: VideoFeedView?

    /// Can be called on any thread. `rotation` is in degrees, clockwise.
    func show(_ pixelBuffer: CVPixelBuffer, rotation: Int = 0) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else {
            return
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else {
            return
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately as NSString] = true
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.view?.show(sampleBuffer, rotation: rotation)
            }
        }
    }
}

struct VideoFeedSurface: UIViewRepresentable {
    let feed: VideoFeed
    var fills = false

    func makeUIView(context: Context) -> VideoFeedView {
        return VideoFeedView()
    }

    func updateUIView(_ view: VideoFeedView, context: Context) {
        view.displayLayer.videoGravity = self.fills ? .resizeAspectFill : .resizeAspect
        self.feed.view = view
    }
}

final class VideoFeedView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private var rotation = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.backgroundColor = .black
        self.layer.addSublayer(self.displayLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ sampleBuffer: CMSampleBuffer, rotation: Int) {
        if self.rotation != rotation {
            self.rotation = rotation
            self.setNeedsLayout()
        }
        let renderer = self.displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        renderer.enqueue(sampleBuffer)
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
