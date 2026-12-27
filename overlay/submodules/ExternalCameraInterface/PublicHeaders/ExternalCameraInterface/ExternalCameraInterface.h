#ifndef ExternalCameraInterface_h
#define ExternalCameraInterface_h

#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ExternalCameraState) {
    ExternalCameraStateConnecting = 0,
    ExternalCameraStateStreaming = 1,
    ExternalCameraStatePaused = 2,
    ExternalCameraStateFailed = 3
};

/// A camera that is not part of the phone.
///
/// Telegram is built for iOS 15, while Meta's SDK needs iOS 17.2, so the two sides never import each other. They
/// share only this Objective-C protocol, and the app looks the implementation up by class name.
///
/// Call every method on the main thread. `frameHandler` is called on any thread, `stateHandler` on the main thread.
@protocol ExternalCameraProvider <NSObject>

@property (nonatomic, readonly) NSString *displayName;

/// True once the user has linked the glasses, so starting does not send them to another app.
@property (nonatomic, readonly) BOOL isLinked;

/// Call once at launch.
- (void)prepare;

- (void)startWithStateHandler:(void (^)(ExternalCameraState state, NSString * _Nullable message))stateHandler
                 frameHandler:(void (^)(CMSampleBufferRef _Nonnull sampleBuffer))frameHandler
    NS_SWIFT_NAME(start(stateHandler:frameHandler:));

- (void)stop;

/// Returns true when the URL was meant for the camera and has been taken care of.
- (BOOL)handleOpenURL:(NSURL *)url NS_SWIFT_NAME(handleOpenURL(_:));

@end

NS_ASSUME_NONNULL_END

#endif
