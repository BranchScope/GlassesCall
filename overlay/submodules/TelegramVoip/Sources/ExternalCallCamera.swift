import Foundation
import CoreMedia
import SwiftSignalKit
import ExternalCameraInterface

/// The one camera outside the phone that calls can use. Main thread only, except for `status`.
public final class ExternalCallCamera {
    public enum Status: Equatable {
        case idle
        case connecting(String)
        case streaming
        case paused(String)
        case failed(String)

        /// What to show in place of the picture, nil when there is a picture.
        public var message: String? {
            switch self {
            case .idle, .streaming:
                return nil
            case let .connecting(message), let .paused(message), let .failed(message):
                return message
            }
        }
    }

    public static let shared = ExternalCallCamera()

    private let provider: ExternalCameraProvider?
    private let statusPromise = ValuePromise<Status>(.idle, ignoreRepeated: true)

    private var nextOwner: Int = 0
    private var currentOwner: Int?

    public var status: Signal<Status, NoError> {
        return self.statusPromise.get()
    }

    /// True when this build contains a camera module.
    public var isAvailable: Bool {
        return self.provider != nil
    }

    /// True when the camera can start without sending the user to another app first.
    public var isLinked: Bool {
        return self.provider?.isLinked ?? false
    }

    public var title: String {
        return self.provider?.displayName ?? ""
    }

    private init() {
        let providerClass = NSClassFromString("RayBanMetaCameraProvider") as? NSObject.Type
        self.provider = providerClass?.init() as? ExternalCameraProvider
    }

    public func prepare() {
        self.provider?.prepare()
    }

    public func handleOpenUrl(_ url: URL) -> Bool {
        return self.provider?.handleOpenURL(url) ?? false
    }

    /// Starts the camera and returns a token for `stop`. The latest caller gets the frames.
    func start(frame: @escaping (CMSampleBuffer) -> Void) -> Int {
        self.nextOwner += 1
        let owner = self.nextOwner
        self.currentOwner = owner

        self.statusPromise.set(.connecting("Connecting to your glasses…"))
        self.provider?.start(stateHandler: { [weak self] state, message in
            guard let self, self.currentOwner == owner else {
                return
            }
            let message = message ?? ""
            switch state {
            case .connecting:
                self.statusPromise.set(.connecting(message))
            case .streaming:
                self.statusPromise.set(.streaming)
            case .paused:
                self.statusPromise.set(.paused(message))
            case .failed:
                self.statusPromise.set(.failed(message))
            @unknown default:
                break
            }
        }, frameHandler: frame)

        return owner
    }

    func stop(owner: Int) {
        guard self.currentOwner == owner else {
            return
        }
        self.currentOwner = nil
        self.provider?.stop()
        self.statusPromise.set(.idle)
    }
}
