#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// WebRTC's echo canceller, for a microphone that iOS knows nothing about. Finds out by itself how late the echo comes,
/// up to about a second.
///
/// Use it on one thread at a time.
__attribute__((visibility("default")))
@interface NTGEchoRemover : NSObject

/// nil when WebRTC cannot make one.
- (nullable instancetype)init;

/// Both are 10 ms: 480 samples of 48 kHz, one channel. `recorded` is changed in place. `played` is what went to the
/// loudspeaker, piece by piece without gaps, and never later than its echo.
- (void)processRecorded:(int16_t *)recorded played:(const int16_t *)played NS_SWIFT_NAME(process(recorded:played:));

/// How late the echo comes, in milliseconds. Begins with a guess of about 20. -1 when WebRTC does not say.
@property (nonatomic, readonly) NSInteger delay;
/// How much quieter the echo gets, in decibels. Only what the canceller subtracts, without what it mutes after that.
@property (nonatomic, readonly) double reduction;

@end

NS_ASSUME_NONNULL_END
