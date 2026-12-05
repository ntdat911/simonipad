#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <substrate.h>

static NSString *const kMusicDir = @"/var/mobile/Media/iBookMusic";
static NSString *const kPrefTrack = @"iBookMusic_Track";
static NSString *const kPrefVolume = @"iBookMusic_Volume";
static NSString *const kPrefVoice = @"iBookMusic_Voice";
static NSString *const kPrefRate = @"iBookMusic_Rate";

// Private CoreGraphics PDF text symbols present in iOS 8-10 CoreGraphics.framework
typedef const void *CGPDFTextStringRef;
typedef CGPDFTextStringRef (*fn_CGPDFPageCopyTextString)(CGPDFPageRef);
typedef size_t (*fn_CGPDFTextStringGetLength)(CGPDFTextStringRef);
typedef UniChar (*fn_CGPDFTextStringGetCharacterAtIndex)(CGPDFTextStringRef, size_t);
typedef void (*fn_CGPDFTextStringRelease)(CGPDFTextStringRef);

static id gPDFLock = nil;
static CGPDFPageRef gLastPDFPage = NULL;

static void (*orig_CGContextDrawPDFPage)(CGContextRef, CGPDFPageRef);
static void hook_CGContextDrawPDFPage(CGContextRef c, CGPDFPageRef page) {
    if (c && page) {
        CGRect clip = CGContextGetClipBoundingBox(c);
        BOOL isReadingSize = (CGRectGetWidth(clip) >= 180.0 || CGRectGetHeight(clip) >= 180.0);
        @synchronized(gPDFLock) {
            if (isReadingSize || gLastPDFPage == NULL) {
                if (page != gLastPDFPage) {
                    CGPDFPageRetain(page);
                    CGPDFPageRef old = gLastPDFPage;
                    gLastPDFPage = page;
                    if (old) CGPDFPageRelease(old);
                }
            }
        }
    }
    orig_CGContextDrawPDFPage(c, page);
}

static NSString *extractTextFromPDFPage(CGPDFPageRef page) {
    if (!page) return nil;
    static fn_CGPDFPageCopyTextString pCopyText = NULL;
    static fn_CGPDFTextStringGetLength pGetLen = NULL;
    static fn_CGPDFTextStringGetCharacterAtIndex pGetChar = NULL;
    static fn_CGPDFTextStringRelease pRelease = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pCopyText = (fn_CGPDFPageCopyTextString)dlsym(RTLD_DEFAULT, "CGPDFPageCopyTextString");
        pGetLen = (fn_CGPDFTextStringGetLength)dlsym(RTLD_DEFAULT, "CGPDFTextStringGetLength");
        pGetChar = (fn_CGPDFTextStringGetCharacterAtIndex)dlsym(RTLD_DEFAULT, "CGPDFTextStringGetCharacterAtIndex");
        pRelease = (fn_CGPDFTextStringRelease)dlsym(RTLD_DEFAULT, "CGPDFTextStringRelease");
    });
    if (!pCopyText || !pGetLen || !pGetChar || !pRelease) return nil;

    CGPDFTextStringRef ts = pCopyText(page);
    if (!ts) return nil;

    size_t len = pGetLen(ts);
    if (len == 0) {
        pRelease(ts);
        return nil;
    }
    // ponytail: cap at 32768 chars per page for 512MB RAM safety; increase if reading dense multi-page spreads
    if (len > 32768) len = 32768;
    UniChar *buf = (UniChar *)malloc(sizeof(UniChar) * len);
    if (!buf) {
        pRelease(ts);
        return nil;
    }
    for (size_t i = 0; i < len; i++) {
        buf[i] = pGetChar(ts, i);
    }
    NSString *result = [[NSString alloc] initWithCharactersNoCopy:buf length:len freeWhenDone:YES];
    pRelease(ts);
    return result;
}

static void collectWebViews(UIView *root, NSMutableArray *outArr) {
    if (!root || root.hidden || root.alpha < 0.05) return;
    if ([root isKindOfClass:[UIWebView class]]) {
        CGRect f = root.frame;
        if (f.size.width > 100 && f.size.height > 100) {
            [outArr addObject:root];
        }
    }
    for (UIView *sub in root.subviews) {
        collectWebViews(sub, outArr);
    }
}

static NSString *normalizeSpeechText(NSString *raw) {
    if (!raw) return nil;
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    while ([s rangeOfString:@"  "].location != NSNotFound) {
        s = [s stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    }
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s.length > 0 ? s : nil;
}

@interface IBMController : NSObject <AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) UIView *pillView;
@property (nonatomic, strong) UIButton *musicBtn;
@property (nonatomic, strong) UIButton *readBtn;
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@property (nonatomic, strong) NSTimer *fadeTimer;
+ (instancetype)shared;
- (void)attachOverlay;
@end

@implementation IBMController

+ (instancetype)shared {
    static IBMController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[IBMController alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _synthesizer = [[AVSpeechSynthesizer alloc] init];
        _synthesizer.delegate = self;
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if (![ud objectForKey:kPrefVolume]) [ud setFloat:0.4f forKey:kPrefVolume];
        if (![ud objectForKey:kPrefVoice]) [ud setObject:@"vi-VN" forKey:kPrefVoice];
        if (![ud objectForKey:kPrefRate]) [ud setFloat:0.25f forKey:kPrefRate];
        [[NSFileManager defaultManager] createDirectoryAtPath:kMusicDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }
    return self;
}

- (void)configureAudioSession {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:nil];
    [session setActive:YES error:nil];
}

- (UIWindow *)activeWindow {
    UIWindow *win = [UIApplication sharedApplication].keyWindow;
    if (!win) {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (!w.hidden && w.windowLevel == UIWindowLevelNormal) {
                win = w;
                break;
            }
        }
    }
    return win;
}

- (UIViewController *)topViewController {
    UIViewController *vc = [self activeWindow].rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

- (void)attachOverlay {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = [self activeWindow];
        if (!win) return;

        if (!self.pillView) {
            UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(20, 80, 96, 40)];
            pill.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.85];
            pill.layer.cornerRadius = 20.0;
            pill.layer.borderWidth = 1.0;
            pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
            pill.clipsToBounds = YES;
            pill.autoresizingMask = UIViewAutoresizingNone;

            UIButton *mBtn = [UIButton buttonWithType:UIButtonTypeCustom];
            mBtn.frame = CGRectMake(4, 2, 42, 36);
            mBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
            [mBtn setTitle:@"M" forState:UIControlStateNormal];
            [mBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [mBtn addTarget:self action:@selector(toggleMusic) forControlEvents:UIControlEventTouchUpInside];
            UILongPressGestureRecognizer *mLong = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(musicLongPress:)];
            [mBtn addGestureRecognizer:mLong];

            UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(47, 8, 1, 24)];
            sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.25];

            UIButton *rBtn = [UIButton buttonWithType:UIButtonTypeCustom];
            rBtn.frame = CGRectMake(50, 2, 42, 36);
            rBtn.titleLabel.font = [UIFont boldSystemFontOfSize:14];
            [rBtn setTitle:@"R" forState:UIControlStateNormal];
            [rBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [rBtn addTarget:self action:@selector(toggleRead) forControlEvents:UIControlEventTouchUpInside];
            UILongPressGestureRecognizer *rLong = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(readLongPress:)];
            [rBtn addGestureRecognizer:rLong];

            [pill addSubview:mBtn];
            [pill addSubview:sep];
            [pill addSubview:rBtn];

            UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
            [pill addGestureRecognizer:pan];

            self.pillView = pill;
            self.musicBtn = mBtn;
            self.readBtn = rBtn;
        }

        if (self.pillView.superview != win) {
            [win addSubview:self.pillView];
        }
        [win bringSubviewToFront:self.pillView];
        [self clampPillToBounds];
        [self bumpAlpha];
    });
}

- (void)clampPillToBounds {
    if (!self.pillView || !self.pillView.superview) return;
    CGRect b = self.pillView.superview.bounds;
    CGPoint c = self.pillView.center;
    CGFloat hw = self.pillView.bounds.size.width / 2.0 + 4.0;
    CGFloat hh = self.pillView.bounds.size.height / 2.0 + 4.0;
    c.x = MAX(hw, MIN(b.size.width - hw, c.x));
    c.y = MAX(hh + 16.0, MIN(b.size.height - hh, c.y));
    self.pillView.center = c;
}

- (void)bumpAlpha {
    [self.fadeTimer invalidate];
    self.pillView.alpha = 0.95;
    self.fadeTimer = [NSTimer scheduledTimerWithTimeInterval:3.5
                                                      target:self
                                                    selector:@selector(dimPill)
                                                    userInfo:nil
                                                     repeats:NO];
}

- (void)dimPill {
    [UIView animateWithDuration:0.3 animations:^{
        self.pillView.alpha = 0.35;
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)gr {
    [self bumpAlpha];
    CGPoint t = [gr translationInView:self.pillView.superview];
    self.pillView.center = CGPointMake(self.pillView.center.x + t.x, self.pillView.center.y + t.y);
    [gr setTranslation:CGPointZero inView:self.pillView.superview];
    if (gr.state == UIGestureRecognizerStateEnded) {
        [self clampPillToBounds];
    }
}

- (void)updateButtonStates {
    BOOL playing = self.player.isPlaying;
    [self.musicBtn setTitle:(playing ? @"M*" : @"M") forState:UIControlStateNormal];
    [self.musicBtn setTitleColor:(playing ? [UIColor colorWithRed:0.3 green:0.9 blue:0.4 alpha:1.0] : [UIColor whiteColor])
                        forState:UIControlStateNormal];

    BOOL speaking = self.synthesizer.isSpeaking && !self.synthesizer.isPaused;
    [self.readBtn setTitle:(speaking ? @"R*" : @"R") forState:UIControlStateNormal];
    [self.readBtn setTitleColor:(speaking ? [UIColor colorWithRed:0.35 green:0.75 blue:1.0 alpha:1.0] : [UIColor whiteColor])
                       forState:UIControlStateNormal];
}

- (NSArray *)musicFiles {
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:kMusicDir error:nil];
    NSSet *exts = [NSSet setWithObjects:@"mp3", @"m4a", @"wav", @"aac", @"caf", nil];
    NSMutableArray *valid = [NSMutableArray array];
    for (NSString *name in items) {
        if ([exts containsObject:name.pathExtension.lowercaseString]) {
            [valid addObject:name];
        }
    }
    return [valid sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)presentSheet:(UIAlertController *)ac fromView:(UIView *)source {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIPopoverPresentationController *pop = ac.popoverPresentationController;
    if (pop) {
        pop.sourceView = source;
        pop.sourceRect = source.bounds;
    }
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)playTrackNamed:(NSString *)name {
    if (!name) return;
    NSString *fullPath = [kMusicDir stringByAppendingPathComponent:name];
    NSURL *url = [NSURL fileURLWithPath:fullPath];
    [self configureAudioSession];
    NSError *err = nil;
    self.player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&err];
    if (err || !self.player) {
        [self showAlert:@"iBookMusic" message:[NSString stringWithFormat:@"Khong mo duoc file: %@", name]];
        return;
    }
    self.player.numberOfLoops = -1;
    self.player.volume = [[NSUserDefaults standardUserDefaults] floatForKey:kPrefVolume];
    [self.player prepareToPlay];
    [self.player play];
    [[NSUserDefaults standardUserDefaults] setObject:name forKey:kPrefTrack];
    [self updateButtonStates];
}

- (void)toggleMusic {
    [self bumpAlpha];
    if (self.player) {
        if (self.player.isPlaying) {
            [self.player pause];
        } else {
            [self configureAudioSession];
            [self.player play];
        }
        [self updateButtonStates];
        return;
    }
    NSArray *files = [self musicFiles];
    if (files.count == 0) {
        [self showAlert:@"Chua co nhac" message:@"Chep file .mp3/.m4a vao:\n/var/mobile/Media/iBookMusic"];
        return;
    }
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefTrack];
    NSString *pick = (saved && [files containsObject:saved]) ? saved : files.firstObject;
    [self playTrackNamed:pick];
}

- (void)musicLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self bumpAlpha];
    NSArray *files = [self musicFiles];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Nhac nen"
                                                                message:kMusicDir
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *f in files) {
        [ac addAction:[UIAlertAction actionWithTitle:f style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self playTrackNamed:f];
        }]];
    }
    NSArray *vols = @[ @0.2f, @0.4f, @0.7f, @1.0f ];
    for (NSNumber *v in vols) {
        NSString *label = [NSString stringWithFormat:@"Am luong %d%%", (int)(v.floatValue * 100)];
        [ac addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[NSUserDefaults standardUserDefaults] setFloat:v.floatValue forKey:kPrefVolume];
            self.player.volume = v.floatValue;
        }]];
    }
    if (self.player) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Tat nhac" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self.player stop];
            self.player = nil;
            [self updateButtonStates];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:ac fromView:self.musicBtn];
}

- (NSString *)extractCurrentBookText {
    // 1. EPUB via active UIWebView
    NSMutableArray *webs = [NSMutableArray array];
    collectWebViews([self activeWindow], webs);
    for (UIWebView *wv in webs) {
        NSString *sel = normalizeSpeechText([wv stringByEvaluatingJavaScriptFromString:@"window.getSelection().toString()"]);
        if (sel.length > 0) return sel;
        NSString *body = normalizeSpeechText([wv stringByEvaluatingJavaScriptFromString:@"document.body ? document.body.innerText : ''"]);
        if (body.length > 20) return body;
    }

    // 2. PDF via hooked CGContextDrawPDFPage + CGPDFPageCopyTextString
    CGPDFPageRef page = NULL;
    @synchronized(gPDFLock) {
        if (gLastPDFPage) {
            page = gLastPDFPage;
            CGPDFPageRetain(page);
        }
    }
    if (page) {
        NSString *pdfText = normalizeSpeechText(extractTextFromPDFPage(page));
        CGPDFPageRelease(page);
        if (pdfText.length > 0) return pdfText;
    }

    return nil;
}

- (void)toggleRead {
    [self bumpAlpha];
    if (self.synthesizer.isSpeaking) {
        if (self.synthesizer.isPaused) {
            [self configureAudioSession];
            [self.synthesizer continueSpeaking];
        } else {
            [self.synthesizer pauseSpeakingAtBoundary:AVSpeechBoundaryWord];
        }
        [self updateButtonStates];
        return;
    }

    NSString *text = [self extractCurrentBookText];
    if (!text) {
        [self showAlert:@"Khong doc duoc" message:@"Mo trang sach truoc.\nLuu y: PDF dang anh scan khong co lop chu."];
        return;
    }

    [self configureAudioSession];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *voiceCode = [ud stringForKey:kPrefVoice] ?: @"vi-VN";
    float rate = [ud floatForKey:kPrefRate];
    if (rate < AVSpeechUtteranceMinimumSpeechRate || rate > AVSpeechUtteranceMaximumSpeechRate) {
        rate = 0.25f;
    }

    AVSpeechUtterance *utt = [AVSpeechUtterance speechUtteranceWithString:text];
    AVSpeechSynthesisVoice *voice = [AVSpeechSynthesisVoice voiceWithLanguage:voiceCode];
    if (voice) utt.voice = voice;
    utt.rate = rate;
    [self.synthesizer speakUtterance:utt];
    [self updateButtonStates];
}

- (void)readLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self bumpAlpha];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Doc sach (TTS)"
                                                                message:@"Chon toc do / giong doc"
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    if (self.synthesizer.isSpeaking) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dung doc han" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self.synthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
            [self updateButtonStates];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Giong Tieng Viet (vi-VN)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[NSUserDefaults standardUserDefaults] setObject:@"vi-VN" forKey:kPrefVoice];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Giong Tieng Anh (en-US)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[NSUserDefaults standardUserDefaults] setObject:@"en-US" forKey:kPrefVoice];
    }]];
    NSDictionary *rates = @{ @"Cham (0.15)": @0.15f, @"Vua (0.25)": @0.25f, @"Nhanh (0.40)": @0.40f, @"Rat nhanh (0.50)": @0.50f };
    for (NSString *k in @[ @"Cham (0.15)", @"Vua (0.25)", @"Nhanh (0.40)", @"Rat nhanh (0.50)" ]) {
        NSNumber *val = rates[k];
        [ac addAction:[UIAlertAction actionWithTitle:k style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[NSUserDefaults standardUserDefaults] setFloat:val.floatValue forKey:kPrefRate];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:ac fromView:self.readBtn];
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateButtonStates];
    });
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateButtonStates];
    });
}

@end

%ctor {
    @autoreleasepool {
        gPDFLock = [[NSObject alloc] init];
        MSHookFunction((void *)CGContextDrawPDFPage, (void *)hook_CGContextDrawPDFPage, (void **)&orig_CGContextDrawPDFPage);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [[IBMController shared] attachOverlay];
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIDeviceOrientationDidChangeNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [[IBMController shared] clampPillToBounds];
            });
        }];
    }
}
