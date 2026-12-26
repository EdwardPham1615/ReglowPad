// ReglowPad — iPad side: shows the Mac's extra display (iPad 2, iPad mini 1 and up, iOS 9, armv7).
// Derived from GranPad by Kitround (MIT, https://github.com/Kitround/GranPad).
// Speaks the Yam Display protocol, so the Mac app in mac/ serves this app and Yam alike (wire format at the top of
// mac/main.swift). Listens on port 23471, shows the H.264 stream with AVSampleBufferDisplayLayer (hardware decode) and
// sends taps, drags and scrolls back (used when the Mac's "Touch" is on).
// Over USB the Mac arrives through usbmuxd, from localhost. Over Wi-Fi it must hold the key it gave us through the
// cable (shared/channel.c), and finds us with Bonjour.
// While the Mac's screens sleep it sends "screenOff" and the backlight goes down until "screenOn": brightness 0, and
// fully off with the ReglowPad Backlight tweak (ipad/backlight.m) in SpringBoard.
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#include <arpa/inet.h>
#include <notify.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/utsname.h>
#include <unistd.h>
#include "../shared/channel.h"

#define PORT 23471  // Yam's

@interface Connection : NSObject {
@public
    int fd;
    channel *stream;
    BOOL wifi;
    CMVideoFormatDescriptionRef format;  // its own thread only
    uint32_t shown;                      // main thread only: pictures, for the Mac to know how late we are
}
@end
@implementation Connection
@end

static NSString *hex(const uint8_t *bytes, size_t count) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < count; i++) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

/// The Macs that paired through the cable: id -> key.
static NSDictionary *pairedMacs(void) { return [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"macs"]; }

static bool findKey(void *context, const uint8_t mac[CHANNEL_ID_SIZE], uint8_t key[CHANNEL_KEY_SIZE]) {
    @autoreleasepool {
        NSData *found = pairedMacs()[hex(mac, CHANNEL_ID_SIZE)];
        if (![found isKindOfClass:[NSData class]] || found.length != CHANNEL_KEY_SIZE) return false;
        [found getBytes:key length:CHANNEL_KEY_SIZE];
        return true;
    }
}

static void setTimeouts(int fd, int readSeconds) {
    struct timeval reading = {readSeconds, 0}, writing = {2, 0};  // the main thread writes: never stuck for long
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &reading, sizeof reading);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &writing, sizeof writing);
}

@interface ScreenView : UIView
@end

@implementation ScreenView
+ (Class)layerClass { return [AVSampleBufferDisplayLayer class]; }
@end

@interface ViewController : UIViewController <NSNetServiceDelegate>
@end

@implementation ViewController {
    AVSampleBufferDisplayLayer *_layer;
    UILabel *_waiting;
    NSData *_hello;
    NSString *_id;
    Connection *_connection;              // @synchronized (self): the one shown; the newest wins
    BOOL _shaking;                        // @synchronized (self): someone on Wi-Fi is proving who they are
    NSNetService *_service;               // main thread only
    BOOL _macAsleep;                      // main thread only: the Mac sent screenOff
    CGFloat _brightness;                  // main thread only: the user's while we hold it at 0, else -1
    CFAbsoluteTime _keyframeAsked;        // main thread only
}

- (void)loadView {
    UIView *view = [ScreenView new];
    view.backgroundColor = [UIColor blackColor];
    _layer = (AVSampleBufferDisplayLayer *)view.layer;
    _waiting = [[UILabel alloc] initWithFrame:view.bounds];
    _waiting.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    BOOL french = [[NSLocale preferredLanguages].firstObject hasPrefix:@"fr"];
    _waiting.text = french ? @"ReglowPad\n\nBranchez l’iPad au Mac avec le câble USB\net ouvrez ReglowPad sur le Mac.\n\nAprès la première fois, le Wi-Fi suffit."
                           : @"ReglowPad\n\nConnect the iPad to the Mac with a USB cable\nand open ReglowPad on the Mac.\n\nAfter the first time, Wi-Fi is enough.";
    _waiting.textColor = [UIColor grayColor];
    _waiting.backgroundColor = [UIColor blackColor];  // covers the last picture, which iOS 9 keeps after a flush
    _waiting.textAlignment = NSTextAlignmentCenter;
    _waiting.numberOfLines = 0;
    [view addSubview:_waiting];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    UITapGestureRecognizer *twoFingerTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    twoFingerTap.numberOfTouchesRequired = 2;
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    pan.maximumNumberOfTouches = 1;
    UIPanGestureRecognizer *scroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(scrolled:)];
    scroll.minimumNumberOfTouches = scroll.maximumNumberOfTouches = 2;
    for (UIGestureRecognizer *recognizer in @[tap, twoFingerTap, pan, scroll]) [view addGestureRecognizer:recognizer];
    self.view = view;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    _id = [defaults stringForKey:@"id"];
    if (!_id) {
        uint8_t random[CHANNEL_ID_SIZE];
        arc4random_buf(random, sizeof random);
        _id = hex(random, sizeof random);
        [defaults setObject:_id forKey:@"id"];
        [defaults synchronize];
    }
    _brightness = -1;
    struct utsname system;
    uname(&system);
    CGSize size = [UIScreen mainScreen].bounds.size;
    NSString *version = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"];
    // Yam's hello (frame 100): the Mac picks sizes from the model and the landscape screen in pixels.
    _hello = [NSPropertyListSerialization dataWithPropertyList:@{
        @"hardwareString": @(system.machine), @"protocolVersion": @"1.0.20", @"reglowPadVersion": version, @"reglowID": _id,
        @"viewSize": @{@"Width": @((int)MAX(size.width, size.height)), @"Height": @((int)MIN(size.width, size.height))},
        @"screenScale": @((int)[UIScreen mainScreen].scale)} format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(background) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [center addObserver:self selector:@selector(foreground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [NSThread detachNewThreadSelector:@selector(serve) toTarget:self withObject:nil];
}

- (BOOL)prefersStatusBarHidden { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskLandscape; }

#pragma mark - Backlight and app state (main thread)

- (void)setDimmed:(BOOL)dimmed {
    UIScreen *screen = [UIScreen mainScreen];
    if (dimmed && _brightness < 0) {
        _brightness = screen.brightness;
        screen.brightness = 0;
        notify_post("io.github.edwardpham1615.reglowpad.backlight.off");  // the tweak, if installed
    } else if (!dimmed && _brightness >= 0) {
        notify_post("io.github.edwardpham1615.reglowpad.backlight.on");
        screen.brightness = _brightness;
        _brightness = -1;
    }
}

- (void)background {
    [self sendEvent:@{@"eventName": @"DeviceBackground"}];  // the Mac stops the video
    [self setDimmed:NO];  // never leave the iPad dark outside the app
    [_service stop];  // iOS suspends us: don't be found
    _service = nil;
}

- (void)foreground {
    [self sendEvent:@{@"eventName": @"DeviceForeground"}];  // the Mac resumes with a keyframe
    [self setDimmed:_macAsleep];
    [self publish];
}

/// Main thread: lets the Macs we paired with find us, under a random name.
- (void)publish {
    if (_service || pairedMacs().count == 0 || [UIApplication sharedApplication].applicationState == UIApplicationStateBackground) return;
    _service = [[NSNetService alloc] initWithDomain:@"local." type:@"_reglowpad._tcp." name:_id port:PORT];
    _service.delegate = self;
    [_service publishWithOptions:NSNetServiceNoAutoRename];  // the Mac knows us by this exact name
}

- (void)netService:(NSNetService *)service didNotPublish:(NSDictionary *)error {
    if (service != _service) return;
    _service = nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self publish]; });
}

#pragma mark - Touch (Yam's events, x and y as fractions of the screen)

- (CGPoint)fraction:(CGPoint)point {
    // ponytail: fractions of the view, not of the picture; equal while the video has the iPad's aspect ratio.
    CGSize size = self.view.bounds.size;
    return CGPointMake(MAX(0, MIN(1, point.x / size.width)), MAX(0, MIN(1, point.y / size.height)));
}

- (void)tapped:(UITapGestureRecognizer *)tap {
    CGPoint p = [self fraction:[tap locationInView:self.view]];
    NSString *name = tap.numberOfTouchesRequired == 2 ? @"TwoFingerSingleTap" : @"SingleTap";
    [self sendEvent:@{@"eventName": name, @"x": @(p.x), @"y": @(p.y)}];
}

- (void)dragged:(UIPanGestureRecognizer *)pan {
    CGPoint p = [pan locationInView:self.view];
    if (pan.state == UIGestureRecognizerStateBegan) {  // recognized after some movement: press where the finger landed
        CGPoint moved = [pan translationInView:self.view];
        p = CGPointMake(p.x - moved.x, p.y - moved.y);
    }
    p = [self fraction:p];
    NSMutableDictionary *event = [@{@"eventName": @"Dragged", @"x": @(p.x), @"y": @(p.y)} mutableCopy];
    if (pan.state == UIGestureRecognizerStateBegan) event[@"startOfDrag"] = @YES;
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) event[@"endOfDrag"] = @YES;
    [self sendEvent:event];
}

- (void)scrolled:(UIPanGestureRecognizer *)pan {
    if (pan.state != UIGestureRecognizerStateBegan && pan.state != UIGestureRecognizerStateChanged) return;
    CGPoint p = [self fraction:[pan locationInView:self.view]], moved = [pan translationInView:self.view];
    CGSize size = self.view.bounds.size;
    [pan setTranslation:CGPointZero inView:self.view];
    [self sendEvent:@{@"eventName": @"ReglowScroll", @"x": @(p.x), @"y": @(p.y), @"dx": @(moved.x / size.width),
                      @"dy": @(moved.y / size.height), @"start": @(pan.state == UIGestureRecognizerStateBegan)}];
}

#pragma mark - Connection

// PeerTalk frame: [u32 version 1][u32 type][u32 tag][u32 payload size], big-endian, then the payload.
- (void)send:(uint32_t)type payload:(NSData *)payload {
    uint32_t header[4] = {htonl(1), htonl(type), 0, htonl((uint32_t)payload.length)};
    NSMutableData *frame = [NSMutableData dataWithBytes:header length:sizeof header];
    [frame appendData:payload];
    @synchronized (self) {
        if (_connection && !channel_write(_connection->stream, frame.bytes, frame.length)) shutdown(_connection->fd, SHUT_RDWR);
    }
}

/// Main thread: tells the Mac how many pictures we have shown.
- (void)answer:(Connection *)connection {
    uint32_t count = htonl(connection->shown);
    @synchronized (self) {
        if (connection == _connection) [self send:201 payload:[NSData dataWithBytes:&count length:sizeof count]];
    }
}

- (void)sendEvent:(NSDictionary *)event {
    [self send:104 payload:[NSPropertyListSerialization dataWithPropertyList:event format:NSPropertyListBinaryFormat_v1_0
                                                                      options:0 error:NULL]];
}

- (void)serve {
    int yes = 1;
    for (;;) {
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof yes);
        struct sockaddr_in address = {0};
        address.sin_len = sizeof address;
        address.sin_family = AF_INET;
        address.sin_port = htons(PORT);
        address.sin_addr.s_addr = htonl(INADDR_ANY);
        if (bind(listener, (struct sockaddr *)&address, sizeof address) < 0 || listen(listener, 1) < 0) {
            close(listener);  // Yam still holding the port, for one
            sleep(1);
            continue;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [self publish]; });
        struct sockaddr_in peer;
        socklen_t size = sizeof peer;
        int fd;
        while ((fd = accept(listener, (struct sockaddr *)&peer, &size)) >= 0) {
            size = sizeof peer;
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
            Connection *connection = [Connection new];
            connection->fd = fd;
            connection->wifi = peer.sin_addr.s_addr != htonl(INADDR_LOOPBACK);
            if (connection->wifi) {  // one stranger at a time, so they can't pile up threads
                BOOL busy;
                @synchronized (self) {
                    busy = _shaking;
                    _shaking = YES;
                }
                if (busy) { close(fd); continue; }
            }
            [NSThread detachNewThreadSelector:@selector(run:) toTarget:self withObject:connection];
        }
        close(listener);  // accept fails after the app was suspended: rebuild the listener
    }
}

- (void)run:(Connection *)connection {
    int fd = connection->fd;
    setTimeouts(fd, connection->wifi ? 3 : 0);
    connection->stream = connection->wifi ? channel_secure_ipad(fd, findKey, NULL) : channel_plain(fd);
    if (connection->wifi) {
        @synchronized (self) { _shaking = NO; }
        setTimeouts(fd, 8);  // the Mac pings every 2 s: silence means it is gone
    }
    if (connection->stream) {
        @synchronized (self) {
            if (_connection) shutdown(_connection->fd, SHUT_RDWR);
            _connection = connection;
            [self send:100 payload:_hello];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_waiting.hidden = YES;
            self->_macAsleep = NO;  // a new Mac session says it again if its screens sleep
            [self setDimmed:NO];
        });
        [self readFrom:connection];
        @synchronized (self) { if (_connection == connection) _connection = nil; }
        // Stays dark if the Mac went to sleep: the link drops then, and leaving the app brings the light back.
        dispatch_async(dispatch_get_main_queue(), ^{
            @synchronized (self) { if (self->_connection) return; }  // another one took over
            [self->_layer flushAndRemoveImage];
            self->_waiting.hidden = NO;
        });
        if (connection->format) CFRelease(connection->format);
        channel_free(connection->stream);
    }
    close(fd);
}

- (void)readFrom:(Connection *)connection {
    uint32_t header[4];
    while (channel_read(connection->stream, header, sizeof header)) @autoreleasepool {
        uint32_t type = ntohl(header[1]), length = ntohl(header[3]);
        if (length > (16 << 20)) return;
        uint8_t *body = malloc(length + 1);
        if (!body || !channel_read(connection->stream, body, length)) { free(body); return; }
        if (type == 107) {
            [self enqueueYamFrame:body length:length from:connection];  // takes ownership of body
            continue;
        }
        if (type == 101) [self handleText:body length:length from:connection];
        if (type == 200 && !connection->wifi) [self pair:[NSData dataWithBytes:body length:length]];
        free(body);
    }
}

/// Frame 200, through the cable only: plist {"mac": id, "key": key}.
- (void)pair:(NSData *)data {
    NSDictionary *pairing = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![pairing isKindOfClass:[NSDictionary class]]) return;
    NSData *mac = pairing[@"mac"], *key = pairing[@"key"];
    if (![mac isKindOfClass:[NSData class]] || mac.length != CHANNEL_ID_SIZE ||
        ![key isKindOfClass:[NSData class]] || key.length != CHANNEL_KEY_SIZE) return;
    NSMutableDictionary *macs = [NSMutableDictionary dictionaryWithDictionary:pairedMacs()];
    macs[hex(mac.bytes, mac.length)] = key;
    [[NSUserDefaults standardUserDefaults] setObject:macs forKey:@"macs"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    dispatch_async(dispatch_get_main_queue(), ^{ [self publish]; });
}

// Frame 101: [u32 big-endian length][UTF-8].
- (void)handleText:(const uint8_t *)body length:(size_t)length from:(Connection *)connection {
    uint32_t count;
    if (length < 4) return;
    memcpy(&count, body, 4);
    count = ntohl(count);
    if (count > length - 4) return;
    NSString *text = [[NSString alloc] initWithBytes:body + 4 length:count encoding:NSUTF8StringEncoding];
    if ([text hasPrefix:@"size:"]) {  // new video size: drop the old picture and ask for the stream again
        dispatch_async(dispatch_get_main_queue(), ^{ [self->_layer flush]; });
        [self sendEvent:@{@"eventName": @"ReadyToReceive"}];
    } else if ([text isEqualToString:@"screenOff"] || [text isEqualToString:@"screenOn"]) {
        BOOL asleep = [text isEqualToString:@"screenOff"];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_macAsleep = asleep;
            [self setDimmed:asleep];
        });
    } else if ([text isEqualToString:@"ping"]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self answer:connection]; });
    }  // "Version:...", "startStream:0": nothing to do
}

// Frame 107 (Encoder.yamPayload on the Mac): [u32 LE size][u32 LE 1], then chunks 00 00 00 01 + marker + bytes:
// 0x27 SPS and 0x28 PPS (raw NAL units, so the next start code ends them), then 0x25 keyframe or 0x21 frame,
// AVCC data up to the end.
- (void)enqueueYamFrame:(uint8_t *)body length:(size_t)length from:(Connection *)connection {
    static const uint8_t start[4] = {0, 0, 0, 1};
    const uint8_t *sets[2] = {NULL, NULL};
    size_t sizes[2] = {0, 0};
    size_t i = 8;
    while (i + 5 <= length && memcmp(body + i, start, 4) == 0) {
        uint8_t marker = body[i + 4];
        i += 5;
        if (marker == 0x25 || marker == 0x21) {
            if (sets[0] && sets[1]) [self setParameterSets:sets sizes:sizes of:connection];
            [self show:[self sampleFrom:body offset:i length:length format:connection->format] from:connection];
            return;
        }
        size_t end = i;
        while (end + 4 <= length && memcmp(body + end, start, 4) != 0) end++;
        if (end + 4 > length) end = length;
        if (marker == 0x27 || marker == 0x28) {
            sets[marker - 0x27] = body + i;
            sizes[marker - 0x27] = end - i;
        }
        i = end;
    }
    free(body);
    [self show:NULL from:connection];
}

- (void)setParameterSets:(const uint8_t **)sets sizes:(size_t *)sizes of:(Connection *)connection {
    CMVideoFormatDescriptionRef format = NULL;
    if (CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &format) != noErr) return;
    if (connection->format && CMFormatDescriptionEqual(format, connection->format)) {  // same stream: keep the layer's format
        CFRelease(format);
        return;
    }
    if (connection->format) CFRelease(connection->format);
    connection->format = format;
}

// The AVCC frame is body[offset..<length]; the block buffer frees body.
- (CMSampleBufferRef)sampleFrom:(uint8_t *)body offset:(size_t)offset length:(size_t)length
                         format:(CMVideoFormatDescriptionRef)format CF_RETURNS_RETAINED {
    if (!format) { free(body); return NULL; }
    CMBlockBufferRef block = NULL;
    size_t size = length - offset;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, body, length, kCFAllocatorMalloc, NULL, offset, size, 0, &block)
        != kCMBlockBufferNoErr) {
        free(body);
        return NULL;
    }
    CMSampleBufferRef sample = NULL;
    OSStatus status = CMSampleBufferCreate(NULL, block, true, NULL, NULL, format, 1, 0, NULL, 1, &size, &sample);
    CFRelease(block);
    if (status != noErr) return NULL;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
                         kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    return sample;
}

/// `sample` NULL: a picture we couldn't read, counted all the same or the Mac would wait for it.
- (void)show:(CMSampleBufferRef CF_CONSUMED)sample from:(Connection *)connection {
    AVSampleBufferDisplayLayer *layer = _layer;
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL current;
        @synchronized (self) { current = connection == self->_connection; }
        if (current && (!sample || layer.status == AVQueuedSampleBufferRenderingStatusFailed)) {
            [layer flush];
            // The decoder starts over from a keyframe, which the Mac sends when asked with ReadyToReceive. Once a
            // second at most, so a stream the decoder never takes can't turn into a keyframe loop.
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - self->_keyframeAsked > 1) {
                self->_keyframeAsked = now;
                [self sendEvent:@{@"eventName": @"ReadyToReceive"}];
            }
        }
        if (current && sample) [layer enqueueSampleBuffer:sample];
        if (sample) CFRelease(sample);
        connection->shown++;
        [self answer:connection];
    });
}

@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.rootViewController = [ViewController new];
    [self.window makeKeyAndVisible];
    application.idleTimerDisabled = YES;  // it's a monitor: never auto-lock
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
