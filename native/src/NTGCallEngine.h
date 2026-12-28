#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, NTGConnectionState) {
    NTGConnectionStateConnecting,
    NTGConnectionStateConnected,
    NTGConnectionStateFailed,
    NTGConnectionStateTimeout,
    NTGConnectionStateClosed,
};

/// The numbers under which someone else's video arrives, as Telegram lists them.
__attribute__((visibility("default")))
@interface NTGSourceGroup : NSObject

@property (nonatomic, readonly) NSString *semantics;
@property (nonatomic, readonly) NSArray<NSNumber *> *sources;

- (instancetype)initWithSemantics:(NSString *)semantics sources:(NSArray<NSNumber *> *)sources NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

/// One Telegram group call, run by ntgcalls. The handlers are called on background threads.
///
/// Sound is 48 kHz, one channel, 16 bit, in pieces of 10 ms (960 bytes).
__attribute__((visibility("default")))
@interface NTGCallEngine : NSObject

@property (atomic, copy, nullable) void (^connectionHandler)(NTGConnectionState state);
/// Everyone who is speaking, mixed together.
@property (atomic, copy, nullable) void (^audioHandler)(NSData *samples);
/// `source` is what `addIncomingVideo` returned. `rotation` is in degrees, clockwise.
@property (atomic, copy, nullable) void (^videoHandler)(uint32_t source, CVPixelBufferRef pixelBuffer, NSInteger rotation);

/// Everything ntgcalls has to say, and the warnings of WebRTC. Called on a background thread.
+ (void)setLogHandler:(void (^)(NSString *line))handler;

/// Our sound on its way to Telegram since the app started, in bytes, without the headers of the packets.
@property (class, nonatomic, readonly) int64_t sentSoundBytes;
/// What the sound may use, in bits a second. 0 until the first sound goes out.
@property (class, nonatomic, readonly) NSInteger allowedSoundBitrate;

/// Returns what Telegram needs to let us in.
- (nullable NSString *)createCallAndReturnError:(NSError **)error NS_SWIFT_NAME(createCall());
/// Like `createCall`, for a call that Telegram has dropped us from.
- (nullable NSString *)rejoinAndReturnError:(NSError **)error NS_SWIFT_NAME(rejoin());
/// Takes Telegram's answer.
- (BOOL)connectWithResponse:(NSString *)response error:(NSError **)error NS_SWIFT_NAME(connect(response:));
- (void)stop;

- (void)setMuted:(BOOL)muted;
/// The most our sound may use on its way to Telegram, in bits a second. Can be set before the call and during it.
- (BOOL)setSoundBitrate:(NSInteger)bitrate error:(NSError **)error NS_SWIFT_NAME(setSoundBitrate(_:));
- (BOOL)setVideoEnabled:(BOOL)enabled
                  width:(NSInteger)width
                 height:(NSInteger)height
        framesPerSecond:(NSInteger)framesPerSecond
                  error:(NSError **)error NS_SWIFT_NAME(setVideo(enabled:width:height:framesPerSecond:));

- (BOOL)sendAudio:(NSData *)samples error:(NSError **)error NS_SWIFT_NAME(sendAudio(_:));
/// Takes 420v, 420f and BGRA.
- (void)sendVideo:(CVPixelBufferRef)pixelBuffer;

/// How loud someone is to be heard: 0 is silent, 1 as it comes, 2 twice as loud. `source` is the number of their sound.
/// Can be called on any thread.
- (void)setVolume:(float)volume source:(uint32_t)source NS_SWIFT_NAME(setVolume(_:source:));
/// The numbers of those who are speaking now. Can be asked for on any thread.
@property (nonatomic, readonly) NSArray<NSNumber *> *speakingSources;

/// How large the others' videos may arrive, at most 720. Smaller ones take less of the battery.
- (void)setReceivedVideoHeight:(NSInteger)height NS_SWIFT_NAME(setReceivedVideoHeight(_:));

/// Returns 0 when it did not work.
- (uint32_t)addIncomingVideoFromUser:(int64_t)userId
                            endpoint:(NSString *)endpoint
                              groups:(NSArray<NTGSourceGroup *> *)groups NS_SWIFT_NAME(addIncomingVideo(user:endpoint:groups:));
- (void)removeIncomingVideo:(NSString *)endpoint NS_SWIFT_NAME(removeIncomingVideo(endpoint:));

@end

NS_ASSUME_NONNULL_END
