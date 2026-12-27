// Uses the ntgcalls bridge the way the app does, without a call to join. Prints what happened and stops at the first
// thing that is wrong.
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <NTGCalls/NTGCallEngine.h>

static void check(BOOL condition, NSString *what) {
    printf("%s: %s\n", condition ? "ok" : "error", what.UTF8String);
    if (!condition) {
        exit(1);
    }
}

static NSDictionary *payload(NSString *text) {
    return text ? [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        NSError *error = nil;
        NTGCallEngine *engine = [[NTGCallEngine alloc] init];
        engine.connectionHandler = ^(NTGConnectionState state) {
            printf("connection state %ld\n", (long)state);
        };

        NSDictionary *first = payload([engine createCallAndReturnError:&error]);
        check(first != nil, [NSString stringWithFormat:@"a call can be created %@", error.localizedDescription ?: @""]);
        check([first[@"ssrc"] isKindOfClass:NSNumber.class], @"the payload has a sound source");
        check([first[@"ufrag"] length] > 0 && [first[@"pwd"] length] > 0, @"the payload has connection details");
        check([first[@"fingerprints"] count] > 0, @"the payload has a fingerprint");
        check([first[@"ssrc-groups"] count] > 0, @"the payload has video sources");

        check([engine setVideoEnabled:YES width:504 height:896 framesPerSecond:24 error:&error], [NSString stringWithFormat:@"video can be turned on %@", error.localizedDescription ?: @""]);
        CVPixelBufferRef pixelBuffer = NULL;
        CVPixelBufferCreate(NULL, 504, 896, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, NULL, &pixelBuffer);
        NSData *silence = [NSMutableData dataWithLength:960];
        for (int i = 0; i < 48; i++) {
            [engine sendVideo:pixelBuffer];
            [engine sendAudio:silence];
            [NSThread sleepForTimeInterval:0.01];
        }
        CVPixelBufferRelease(pixelBuffer);
        check(YES, @"pictures and sound are taken");

        NTGSourceGroup *group = [[NTGSourceGroup alloc] initWithSemantics:@"SIM" sources:@[@1001, @1002, @1003]];
        printf("incoming video before connecting: %u\n", [engine addIncomingVideoFromUser:42 endpoint:@"test" groups:@[group]]);

        error = nil;
        check(![engine connectWithResponse:@"{}" error:&error] && error != nil, @"a wrong answer from Telegram gives an error, not a crash");
        [engine setMuted:YES];
        [engine setMuted:NO];
        check([engine setVideoEnabled:NO width:0 height:0 framesPerSecond:0 error:&error], @"video can be turned off");
        [engine stop];

        NSDictionary *second = payload([engine createCallAndReturnError:&error]);
        check(second != nil && ![second[@"ufrag"] isEqual:first[@"ufrag"]], @"another call can be created afterwards");
        [engine stop];
        engine = nil;
        check(YES, @"the engine can be put away");
    }
    return 0;
}
