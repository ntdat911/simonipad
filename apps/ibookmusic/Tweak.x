#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <substrate.h>

static NSString *const kMusicDir = @"/var/mobile/Media/iBookMusic";
static NSString *const kProgressFile = @"/var/mobile/Media/iBookMusic/reading_progress.json";
static NSString *const kOcrCacheFile = @"/var/mobile/Media/iBookMusic/ocr_cache.json";
static NSString *const kRadioProxyBase = @"http://simonradio-proxy.simon-x-smg.workers.dev";
static NSString *const kTTSProxyBase = @"http://simonradio-proxy.simon-x-smg.workers.dev/proxy/tts.mp3?url=";
static NSString *const kVivibeWorkerBase = @"http://simon-vivibe-tts.simon-x-smg.workers.dev/tts.mp3";
static NSString *const kOcrWorkerBase = @"http://simon-vivibe-tts.simon-x-smg.workers.dev/ocr";

static NSString *const kPrefTrack = @"iBookMusic_Track";
static NSString *const kPrefStreamURL = @"iBookMusic_StreamURL";
static NSString *const kPrefStreamTitle = @"iBookMusic_StreamTitle";
static NSString *const kPrefLastYTVid = @"iBookMusic_LastYTVid";
static NSString *const kPrefYTRefresh = @"iBookMusic_YTRefreshToken";
static NSString *const kPrefYTAccess = @"iBookMusic_YTAccessToken";
static NSString *const kPrefYTExp = @"iBookMusic_YTAccessExp";
static NSString *const kPrefVolume = @"iBookMusic_Volume";
static NSString *const kPrefRate = @"iBookMusic_Rate";
static NSString *const kPrefApiKey = @"iBookMusic_VivibeKey";
static NSString *const kPrefVivibeVoice = @"iBookMusic_VivibeVoice";
static NSString *const kPrefAutoPage = @"iBookMusic_AutoPage";
static NSString *const kPrefScreenOCRMode = @"iBookMusic_ScreenOCRMode";

// Public YouTube TV OAuth client (same as rustypipe / ipad-tube)
static NSString *const kYTOAuthClientId = @"861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com";
static NSString *const kYTOAuthClientSecret = @"SboVhoG9s0rNafixCSGGKXAT";
static NSString *const kYTTvUA = @"Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)";
static NSString *const kYTVisionUA = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
static NSString *const kYTIosUA = @"com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";

// Private CoreGraphics PDF text symbols present in iOS 8-10 CoreGraphics.framework
typedef const void *CGPDFTextStringRef;
typedef CGPDFTextStringRef (*fn_CGPDFPageCopyTextString)(CGPDFPageRef);
typedef size_t (*fn_CGPDFTextStringGetLength)(CGPDFTextStringRef);
typedef UniChar (*fn_CGPDFTextStringGetCharacterAtIndex)(CGPDFTextStringRef, size_t);
typedef void (*fn_CGPDFTextStringRelease)(CGPDFTextStringRef);

static id gPDFLock = nil;
static CGPDFPageRef gLastPDFPage = NULL;
static size_t gLastPDFPageNumber = 0;

static BOOL isAppleIDSignInPopup(NSString *title, NSString *msg) {
    NSString *combined = [[NSString stringWithFormat:@"%@ %@", title ?: @"", msg ?: @""] lowercaseString];
    if (combined.length < 4) return NO;
    // Never block our own iBookMusic alerts
    if ([combined rangeOfString:@"ibookmusic"].location != NSNotFound ||
        [combined rangeOfString:@"vivibe"].location != NSNotFound ||
        [combined rangeOfString:@"youtube"].location != NSNotFound) {
        return NO;
    }
    NSArray *strong = @[
        @"itunes store",
        @"apple id",
        @"id apple",
        @"sign in to itunes",
        @"sign in to ibooks",
        @"đăng nhập vào itunes",
        @"đăng nhập itunes",
        @"đăng nhập vào ibooks",
        @"đăng nhập icloud",
        @"sign in to icloud"
    ];
    for (NSString *kw in strong) {
        if ([combined rangeOfString:kw].location != NSNotFound) return YES;
    }
    BOOL hasSignIn = ([combined rangeOfString:@"sign in"].location != NSNotFound ||
                      [combined rangeOfString:@"đăng nhập"].location != NSNotFound);
    BOOL hasAccount = ([combined rangeOfString:@"password"].location != NSNotFound ||
                       [combined rangeOfString:@"mật khẩu"].location != NSNotFound ||
                       [combined rangeOfString:@"icloud"].location != NSNotFound ||
                       [combined rangeOfString:@"store"].location != NSNotFound);
    return (hasSignIn && hasAccount);
}

%hook UIAlertView
- (void)show {
    if (isAppleIDSignInPopup(self.title, self.message)) {
        return;
    }
    %orig;
}
%end

%hook UIViewController
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)flag completion:(void (^)(void))completion {
    if ([vc isKindOfClass:[UIAlertController class]]) {
        UIAlertController *ac = (UIAlertController *)vc;
        if (isAppleIDSignInPopup(ac.title, ac.message)) {
            if (completion) completion();
            return;
        }
    }
    %orig;
}
%end

@interface IBMController : NSObject <AVAudioPlayerDelegate>
@property (nonatomic, strong) UIView *pillView;
@property (nonatomic, strong) UIButton *musicBtn;
@property (nonatomic, strong) UIButton *readBtn;
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) AVPlayer *streamPlayer;
@property (nonatomic, strong) AVPlayerItem *observedItem;
@property (nonatomic, strong) NSArray *streamCandidates;
@property (nonatomic, assign) NSUInteger streamCandidateIdx;
@property (nonatomic, strong) NSDictionary *streamHeaders;
@property (nonatomic, copy) NSString *pendingYTVideoId;
@property (nonatomic, copy) NSString *pendingYTTitle;
@property (nonatomic, assign) NSInteger pendingYTStage;
@property (nonatomic, copy) NSString *ytVisitorData;
@property (nonatomic, assign) NSTimeInterval ytVisitorFetchedAt;
@property (nonatomic, assign) BOOL streamPlaying;
@property (nonatomic, copy) NSString *currentStreamTitle;
@property (nonatomic, strong) AVAudioPlayer *ttsPlayer;
@property (nonatomic, strong) NSArray *ttsChunks;
@property (nonatomic, copy) NSString *currentTextKey;
@property (nonatomic, copy) NSString *currentBookId;
@property (nonatomic, copy) NSString *currentBookTitle;
@property (nonatomic, copy) NSString *currentChapter;
@property (nonatomic, assign) NSUInteger currentPage;
@property (nonatomic, assign) NSUInteger currentTotalPages;
@property (nonatomic, assign) NSUInteger ttsIndex;
@property (nonatomic, assign) NSUInteger ttsSessionId;
@property (nonatomic, assign) BOOL ttsActive;
@property (nonatomic, assign) BOOL ttsPaused;
@property (nonatomic, assign) BOOL ocrLoading;
@property (nonatomic, strong) NSData *prefetchedData;
@property (nonatomic, assign) NSUInteger prefetchedIndex;
@property (nonatomic, strong) NSURLSession *urlSession;
@property (nonatomic, strong) NSTimer *fadeTimer;
@property (nonatomic, strong) NSTimer *pageDebounceTimer;
+ (instancetype)shared;
- (void)attachOverlay;
- (void)onPDFPageChanged:(size_t)pageNum;
@end

static void (*orig_CGContextDrawPDFPage)(CGContextRef, CGPDFPageRef);
static void hook_CGContextDrawPDFPage(CGContextRef c, CGPDFPageRef page) {
    BOOL pageChanged = NO;
    size_t newPageNum = 0;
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
                    newPageNum = CGPDFPageGetPageNumber(page);
                    if (isReadingSize && newPageNum != gLastPDFPageNumber) {
                        gLastPDFPageNumber = newPageNum;
                        pageChanged = YES;
                    }
                }
            }
        }
    }
    orig_CGContextDrawPDFPage(c, page);
    if (pageChanged) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[IBMController shared] onPDFPageChanged:newPageNum];
        });
    }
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

static NSString *extractPDFTitle(CGPDFPageRef page) {
    if (!page) return nil;
    CGPDFDocumentRef doc = CGPDFPageGetDocument(page);
    if (!doc) return nil;
    CGPDFDictionaryRef info = CGPDFDocumentGetInfo(doc);
    if (!info) return nil;
    CGPDFStringRef pdfTitle = NULL;
    if (CGPDFDictionaryGetString(info, "Title", &pdfTitle) && pdfTitle) {
        NSString *t = (__bridge_transfer NSString *)CGPDFStringCopyTextString(pdfTitle);
        t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length > 0) return t;
    }
    return nil;
}

static NSString *detectChapterFromRawText(NSString *rawText) {
    if (rawText.length == 0) return nil;
    NSArray *lines = [rawText componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSUInteger limit = MIN((NSUInteger)18, lines.count);
    NSArray *prefixes = @[ @"chương", @"chuong", @"phần", @"phan", @"chapter", @"part ", @"bài ", @"bai ", @"mục ", @"muc " ];
    for (NSUInteger i = 0; i < limit; i++) {
        NSString *line = [lines[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length < 3 || line.length > 90) continue;
        NSString *low = [line lowercaseString];
        for (NSString *p in prefixes) {
            if ([low hasPrefix:p]) {
                return line;
            }
        }
    }
    return nil;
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

static NSString *findNavBarTitle(UIView *root) {
    if (!root) return nil;
    if ([root isKindOfClass:[UINavigationBar class]]) {
        UINavigationBar *nb = (UINavigationBar *)root;
        NSString *t = [nb.topItem.title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length > 1) return t;
    }
    for (UIView *sub in root.subviews) {
        NSString *found = findNavBarTitle(sub);
        if (found) return found;
    }
    return nil;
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

static NSString *textFingerprint(NSString *text) {
    if (text.length == 0) return @"";
    NSString *head = [text substringToIndex:MIN((NSUInteger)80, text.length)];
    return [NSString stringWithFormat:@"%lu_%lu", (unsigned long)text.length, (unsigned long)[head hash]];
}

static NSString *strictURLEncode(NSString *str) {
    static NSCharacterSet *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
                   @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"];
    });
    return [str stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *extractYouTubeVideoId(NSString *input) {
    if (!input) return nil;
    NSString *s = [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 11) {
        NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"] invertedSet];
        if ([s rangeOfCharacterFromSet:bad].location == NSNotFound) return s;
    }
    NSError *err = nil;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"(?:v=|youtu\\.be/|shorts/|embed/)([A-Za-z0-9_-]{11})" options:0 error:&err];
    NSTextCheckingResult *m = [re firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (m && m.numberOfRanges > 1) {
        return [s substringWithRange:[m rangeAtIndex:1]];
    }
    return nil;
}

static void collectYTVideoRenderers(id obj, NSMutableArray *outArr, NSMutableSet *seen) {
    if (outArr.count >= 12) return;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSDictionary *vr = dict[@"videoRenderer"];
        if ([vr isKindOfClass:[NSDictionary class]]) {
            NSString *vid = vr[@"videoId"];
            if ([vid isKindOfClass:[NSString class]] && vid.length == 11 && ![seen containsObject:vid]) {
                NSDictionary *titleObj = vr[@"title"];
                NSString *title = nil;
                if ([titleObj isKindOfClass:[NSDictionary class]]) {
                    if ([titleObj[@"simpleText"] isKindOfClass:[NSString class]]) {
                        title = titleObj[@"simpleText"];
                    } else if ([titleObj[@"runs"] isKindOfClass:[NSArray class]]) {
                        NSMutableString *ms = [NSMutableString string];
                        for (id run in titleObj[@"runs"]) {
                            if ([run isKindOfClass:[NSDictionary class]] && [run[@"text"] isKindOfClass:[NSString class]]) {
                                [ms appendString:run[@"text"]];
                            }
                        }
                        title = ms;
                    }
                }
                if (title.length > 0) {
                    [seen addObject:vid];
                    [outArr addObject:@{ @"videoId": vid, @"title": title }];
                }
            }
        }
        for (id val in dict.allValues) {
            collectYTVideoRenderers(val, outArr, seen);
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) {
            collectYTVideoRenderers(item, outArr, seen);
        }
    }
}

static NSArray *splitIntoTTSChunks(NSString *text, NSUInteger maxLen) {
    NSMutableArray *chunks = [NSMutableArray array];
    NSUInteger pos = 0;
    NSUInteger total = text.length;
    NSCharacterSet *punct = [NSCharacterSet characterSetWithCharactersInString:@".!?;:,"];
    while (pos < total) {
        NSUInteger rem = total - pos;
        if (rem <= maxLen) {
            NSString *part = [[text substringFromIndex:pos] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (part.length > 0) [chunks addObject:part];
            break;
        }
        NSRange window = NSMakeRange(pos, maxLen);
        NSRange split = [text rangeOfCharacterFromSet:punct options:NSBackwardsSearch range:window];
        NSUInteger cut;
        if (split.location != NSNotFound && split.location > pos + 20) {
            cut = split.location + 1;
        } else {
            NSRange sp = [text rangeOfString:@" " options:NSBackwardsSearch range:window];
            cut = (sp.location != NSNotFound && sp.location > pos) ? sp.location : (pos + maxLen);
        }
        NSString *part = [[text substringWithRange:NSMakeRange(pos, cut - pos)]
                          stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (part.length > 0) [chunks addObject:part];
        pos = cut;
        while (pos < total && [text characterAtIndex:pos] == ' ') pos++;
    }
    return chunks;
}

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
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20.0;
        _urlSession = [NSURLSession sessionWithConfiguration:cfg];

        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        if (![ud objectForKey:kPrefVolume]) [ud setFloat:0.4f forKey:kPrefVolume];
        if (![ud objectForKey:kPrefRate]) [ud setFloat:1.0f forKey:kPrefRate];
        if (![ud objectForKey:kPrefVivibeVoice]) [ud setObject:@"my_review" forKey:kPrefVivibeVoice];
        if (![ud objectForKey:kPrefAutoPage]) [ud setBool:NO forKey:kPrefAutoPage];
        [[NSFileManager defaultManager] createDirectoryAtPath:kMusicDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(streamDidFinish:)
                                                     name:AVPlayerItemDidPlayToEndTimeNotification
                                                   object:nil];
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
    BOOL playing = self.player.isPlaying || self.streamPlaying;
    [self.musicBtn setTitle:(playing ? @"M*" : @"M") forState:UIControlStateNormal];
    [self.musicBtn setTitleColor:(playing ? [UIColor colorWithRed:0.3 green:0.9 blue:0.4 alpha:1.0] : [UIColor whiteColor])
                        forState:UIControlStateNormal];

    if (self.ocrLoading) {
        [self.readBtn setTitle:@"..." forState:UIControlStateNormal];
        [self.readBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.85 blue:0.25 alpha:1.0]
                           forState:UIControlStateNormal];
    } else {
        BOOL speaking = (self.ttsActive && !self.ttsPaused);
        [self.readBtn setTitle:(speaking ? @"R*" : @"R") forState:UIControlStateNormal];
        [self.readBtn setTitleColor:(speaking ? [UIColor colorWithRed:0.35 green:0.75 blue:1.0 alpha:1.0] : [UIColor whiteColor])
                           forState:UIControlStateNormal];
    }
}

#pragma mark - Per-Book Persistent Progress (reading_progress.json)

- (NSMutableDictionary *)loadProgressStore {
    NSData *data = [NSData dataWithContentsOfFile:kProgressFile];
    if (data) {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if ([obj isKindOfClass:[NSMutableDictionary class]]) {
            if (![obj[@"books"] isKindOfClass:[NSMutableDictionary class]]) obj[@"books"] = [NSMutableDictionary dictionary];
            if (![obj[@"pageBookmarks"] isKindOfClass:[NSMutableDictionary class]]) obj[@"pageBookmarks"] = [NSMutableDictionary dictionary];
            return obj;
        }
    }
    return [NSMutableDictionary dictionaryWithDictionary:@{
        @"books": [NSMutableDictionary dictionary],
        @"pageBookmarks": [NSMutableDictionary dictionary]
    }];
}

- (void)saveProgressStore:(NSDictionary *)store {
    NSData *data = [NSJSONSerialization dataWithJSONObject:store options:NSJSONWritingPrettyPrinted error:nil];
    if (data) {
        [data writeToFile:kProgressFile atomically:YES];
    }
}

- (void)saveCurrentBookProgress {
    if (self.currentTextKey.length == 0) return;
    NSMutableDictionary *store = [self loadProgressStore];
    NSMutableDictionary *pageBm = store[@"pageBookmarks"];
    pageBm[self.currentTextKey] = @(self.ttsIndex);

    if (self.currentBookId.length > 0) {
        NSMutableDictionary *books = store[@"books"];
        NSDictionary *prev = books[self.currentBookId];
        NSString *chap = self.currentChapter.length > 0 ? self.currentChapter : (prev[@"chapter"] ?: @"");
        books[self.currentBookId] = @{
            @"title": self.currentBookTitle ?: @"Sach khong ten",
            @"page": @(self.currentPage),
            @"totalPages": @(self.currentTotalPages),
            @"chapter": chap,
            @"chunkIndex": @(self.ttsIndex),
            @"totalChunks": @(self.ttsChunks.count),
            @"textKey": self.currentTextKey,
            @"updatedAt": @((long)[[NSDate date] timeIntervalSince1970])
        };
    }
    [self saveProgressStore:store];
}

- (NSUInteger)savedBookmarkForKey:(NSString *)key {
    if (key.length == 0) return 0;
    NSDictionary *store = [self loadProgressStore];
    NSNumber *n = store[@"pageBookmarks"][key];
    return n ? n.unsignedIntegerValue : 0;
}

- (void)clearBookmarkForKey:(NSString *)key {
    if (key.length == 0) return;
    NSMutableDictionary *store = [self loadProgressStore];
    NSMutableDictionary *pageBm = store[@"pageBookmarks"];
    if (pageBm[key]) {
        [pageBm removeObjectForKey:key];
        [self saveProgressStore:store];
    }
}

- (void)showReadingHistory {
    NSDictionary *store = [self loadProgressStore];
    NSDictionary *books = store[@"books"];
    if (books.count == 0) {
        [self showAlert:@"Lich su doc sach" message:@"Chua co sach nao duoc luu. Bam nut R khi mo sach de bat dau luu tien do."];
        return;
    }

    NSArray *sorted = [books.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"updatedAt"] compare:a[@"updatedAt"]];
    }];

    NSMutableString *msg = [NSMutableString string];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"dd/MM HH:mm";
    for (NSDictionary *b in sorted) {
        NSString *title = b[@"title"] ?: @"Sach";
        NSUInteger page = [b[@"page"] unsignedIntegerValue];
        NSUInteger totalP = [b[@"totalPages"] unsignedIntegerValue];
        NSString *chap = b[@"chapter"] ?: @"";
        NSUInteger cIdx = [b[@"chunkIndex"] unsignedIntegerValue] + 1;
        NSUInteger cTot = MAX((NSUInteger)1, [b[@"totalChunks"] unsignedIntegerValue]);
        NSDate *dt = [NSDate dateWithTimeIntervalSince1970:[b[@"updatedAt"] doubleValue]];

        [msg appendFormat:@"- %@\n", title];
        if (totalP > 0) {
            [msg appendFormat:@"  Trang %lu/%lu", (unsigned long)page, (unsigned long)totalP];
        } else {
            [msg appendString:@"  EPUB"];
        }
        if (chap.length > 0) {
            [msg appendFormat:@" | %@", chap];
        }
        [msg appendFormat:@" | Cau %lu/%lu (%@)\n", (unsigned long)MIN(cIdx, cTot), (unsigned long)cTot, [df stringFromDate:dt]];
    }

    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Lich su doc sach"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Xoa lich su" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [self saveProgressStore:@{ @"books": @{}, @"pageBookmarks": @{} }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

#pragma mark - Background Music (Local + YouTube / Online Stream)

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

- (void)clearStreamObserver {
    if (self.observedItem) {
        @try {
            [self.observedItem removeObserver:self forKeyPath:@"status"];
        } @catch (NSException *e) {}
        self.observedItem = nil;
    }
}

- (void)stopAllMusic {
    [self.player stop];
    self.player = nil;
    [self clearStreamObserver];
    [self.streamPlayer pause];
    self.streamPlayer = nil;
    self.streamCandidates = nil;
    self.pendingYTVideoId = nil;
    self.streamPlaying = NO;
    [self updateButtonStates];
}

- (void)playTrackNamed:(NSString *)name {
    if (!name) return;
    [self clearStreamObserver];
    [self.streamPlayer pause];
    self.streamPlayer = nil;
    self.streamCandidates = nil;
    self.pendingYTVideoId = nil;
    self.streamPlaying = NO;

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

- (void)startStreamCandidateAtIndex:(NSUInteger)idx {
    if (idx >= self.streamCandidates.count) {
        [self stopAllMusic];
        return;
    }
    self.streamCandidateIdx = idx;
    NSString *urlStr = self.streamCandidates[idx];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        [self startStreamCandidateAtIndex:idx + 1];
        return;
    }
    [self clearStreamObserver];
    [self.streamPlayer pause];
    self.streamPlayer = nil;

    [self configureAudioSession];
    AVPlayerItem *item = nil;
    if (self.streamHeaders.count > 0) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:@{ @"AVURLAssetHTTPHeaderFieldsKey": self.streamHeaders }];
        item = [AVPlayerItem playerItemWithAsset:asset];
    } else {
        item = [AVPlayerItem playerItemWithURL:url];
    }
    self.observedItem = item;
    [item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:NULL];

    self.streamPlayer = [AVPlayer playerWithPlayerItem:item];
    self.streamPlayer.volume = [[NSUserDefaults standardUserDefaults] floatForKey:kPrefVolume];
    [self.streamPlayer play];
    self.streamPlaying = YES;
    [self updateButtonStates];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object != self.observedItem || ![keyPath isEqualToString:@"status"]) return;
    AVPlayerItem *item = (AVPlayerItem *)object;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (item != self.observedItem) return;
        if (item.status == AVPlayerItemStatusReadyToPlay) {
            [self configureAudioSession];
            self.streamPlayer.volume = [[NSUserDefaults standardUserDefaults] floatForKey:kPrefVolume];
            if (self.streamPlaying) {
                [self.streamPlayer play];
            }
            [self updateButtonStates];
        } else if (item.status == AVPlayerItemStatusFailed) {
            NSError *err = item.error;
            NSUInteger nextIdx = self.streamCandidateIdx + 1;
            if (nextIdx < self.streamCandidates.count) {
                [self startStreamCandidateAtIndex:nextIdx];
                return;
            }
            if (self.pendingYTVideoId.length == 11 && self.pendingYTStage < 2) {
                NSString *vid = self.pendingYTVideoId;
                NSString *t = self.pendingYTTitle;
                NSInteger nextStage = self.pendingYTStage + 1;
                [self clearStreamObserver];
                [self resolveYouTubeVideoId:vid title:t stage:nextStage];
                return;
            }
            [self stopAllMusic];
            [self showYouTubeErrorAlert:[NSString stringWithFormat:@"AVPlayer khong phat duoc (%ld): %@",
                                         (long)err.code, err.localizedDescription ?: @"Stream loi / bi chan"]];
        }
    });
}

- (void)playStreamCandidates:(NSArray *)urls title:(NSString *)title headers:(NSDictionary *)headers saveAsDirectStream:(BOOL)saveStream videoId:(NSString *)vid stage:(NSInteger)stage {
    if (urls.count == 0) {
        [self showAlert:@"iBookMusic" message:@"Khong co link nhac hop le."];
        return;
    }
    [self.player stop];
    self.player = nil;

    self.streamCandidates = urls;
    self.streamHeaders = headers;
    self.pendingYTVideoId = vid;
    self.pendingYTTitle = title;
    self.pendingYTStage = stage;
    self.currentStreamTitle = title ?: @"Online Stream";

    if (saveStream) {
        [[NSUserDefaults standardUserDefaults] setObject:urls.firstObject forKey:kPrefStreamURL];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kPrefLastYTVid];
    }
    [[NSUserDefaults standardUserDefaults] setObject:self.currentStreamTitle forKey:kPrefStreamTitle];
    [self startStreamCandidateAtIndex:0];
}

- (void)playStreamURLString:(NSString *)urlStr title:(NSString *)title {
    if (urlStr.length == 0) return;
    [self playStreamCandidates:@[ urlStr ] title:title headers:nil saveAsDirectStream:YES videoId:nil stage:99];
}

#pragma mark - YouTube TV OAuth (google.com/device) & Visitor ID (ipad-tube / rustypipe)

- (BOOL)isYouTubeSignedIn {
    NSString *rt = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefYTRefresh];
    return rt.length > 10;
}

- (void)showYouTubeErrorAlert:(NSString *)msg {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"YouTube"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    if (![self isYouTubeSignedIn]) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dang nhap YouTube (Ma TV)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self startYouTubeTVLogin];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)fetchYTVisitorData:(void (^)(NSString *vd))cb {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (self.ytVisitorData.length > 0 && (now - self.ytVisitorFetchedAt) < 21600.0) {
        if (cb) cb(self.ytVisitorData);
        return;
    }
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:kYTVisionUA forHTTPHeaderField:@"User-Agent"];
    NSDictionary *body = @{ @"context": @{ @"client": @{ @"clientName": @"WEB", @"clientVersion": @"2.20251120.01.00", @"hl": @"vi", @"gl": @"VN" } } };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *vd = nil;
        if (!err && data) {
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([j isKindOfClass:[NSDictionary class]] && [j[@"responseContext"] isKindOfClass:[NSDictionary class]]) {
                NSString *v = j[@"responseContext"][@"visitorData"];
                if ([v isKindOfClass:[NSString class]] && v.length > 0) vd = v;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (vd.length > 0) {
                self.ytVisitorData = vd;
                self.ytVisitorFetchedAt = [[NSDate date] timeIntervalSince1970];
            }
            if (cb) cb(self.ytVisitorData ?: @"");
        });
    }];
    [task resume];
}

- (void)fetchYTAccessToken:(void (^)(NSString *accessToken))cb {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *rt = [ud stringForKey:kPrefYTRefresh];
    if (rt.length < 10) {
        if (cb) cb(nil);
        return;
    }
    NSString *cached = [ud stringForKey:kPrefYTAccess];
    double exp = [ud doubleForKey:kPrefYTExp];
    double now = [[NSDate date] timeIntervalSince1970];
    if (cached.length > 10 && exp > now + 120.0) {
        if (cb) cb(cached);
        return;
    }
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/o/oauth2/token"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:kYTTvUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://www.youtube.com" forHTTPHeaderField:@"Origin"];
    [req setValue:@"https://www.youtube.com/tv" forHTTPHeaderField:@"Referer"];
    NSDictionary *body = @{
        @"client_id": kYTOAuthClientId,
        @"client_secret": kYTOAuthClientSecret,
        @"refresh_token": rt,
        @"grant_type": @"refresh_token"
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *tok = nil;
        double newExp = 0;
        if (!err && data) {
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([j isKindOfClass:[NSDictionary class]] && [j[@"access_token"] isKindOfClass:[NSString class]]) {
                tok = j[@"access_token"];
                double ei = [j[@"expires_in"] doubleValue];
                if (ei <= 0) ei = 3600;
                newExp = [[NSDate date] timeIntervalSince1970] + ei;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (tok.length > 10) {
                [ud setObject:tok forKey:kPrefYTAccess];
                [ud setDouble:newExp forKey:kPrefYTExp];
            }
            if (cb) cb(tok);
        });
    }];
    [task resume];
}

- (void)startYouTubeTVLogin {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/o/oauth2/device/code"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:kYTTvUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://www.youtube.com" forHTTPHeaderField:@"Origin"];
    [req setValue:@"https://www.youtube.com/tv" forHTTPHeaderField:@"Referer"];
    NSDictionary *body = @{
        @"client_id": kYTOAuthClientId,
        @"device_id": [[NSUUID UUID] UUIDString],
        @"device_model": @"ytlr:samsung:smarttv",
        @"scope": @"http://gdata.youtube.com https://www.googleapis.com/auth/youtube"
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || !data) {
                [self showAlert:@"Dang nhap YouTube" message:[NSString stringWithFormat:@"Khong lay duoc ma TV (%ld).", (long)err.code]];
                return;
            }
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSString *userCode = [j isKindOfClass:[NSDictionary class]] ? j[@"user_code"] : nil;
            NSString *deviceCode = [j isKindOfClass:[NSDictionary class]] ? j[@"device_code"] : nil;
            NSString *verifyUrl = [j isKindOfClass:[NSDictionary class]] ? (j[@"verification_url"] ?: @"https://www.google.com/device") : @"https://www.google.com/device";
            if (userCode.length == 0 || deviceCode.length == 0) {
                [self showAlert:@"Dang nhap YouTube" message:@"Khong nhan duoc ma TV tu YouTube."];
                return;
            }
            [self showYouTubeTVCodePrompt:userCode deviceCode:deviceCode verifyURL:verifyUrl statusNote:nil];
        });
    }];
    [task resume];
}

- (void)showYouTubeTVCodePrompt:(NSString *)userCode deviceCode:(NSString *)deviceCode verifyURL:(NSString *)verifyUrl statusNote:(NSString *)note {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    NSString *msg = [NSString stringWithFormat:@"1. Mo tren dien thoai:\n%@\n\n2. Nhap ma:\n%@\n\n3. Dang nhap Google roi bam Xac nhan.%@",
                     verifyUrl, userCode, note.length > 0 ? [NSString stringWithFormat:@"\n\n(%@)", note] : @""];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Dang nhap YouTube (Ma TV)"
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Da nhap xong (Xac nhan)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self pollYouTubeTVDeviceCode:deviceCode userCode:userCode verifyURL:verifyUrl];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huy" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)pollYouTubeTVDeviceCode:(NSString *)deviceCode userCode:(NSString *)userCode verifyURL:(NSString *)verifyUrl {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/o/oauth2/token"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:kYTTvUA forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://www.youtube.com" forHTTPHeaderField:@"Origin"];
    [req setValue:@"https://www.youtube.com/tv" forHTTPHeaderField:@"Referer"];
    NSDictionary *body = @{
        @"client_id": kYTOAuthClientId,
        @"client_secret": kYTOAuthClientSecret,
        @"code": deviceCode,
        @"grant_type": @"http://oauth.net/grant_type/device/1.0"
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *j = (!err && data) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSString *rt = [j isKindOfClass:[NSDictionary class]] ? j[@"refresh_token"] : nil;
            NSString *at = [j isKindOfClass:[NSDictionary class]] ? j[@"access_token"] : nil;
            if (rt.length > 10 && at.length > 10) {
                NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
                double ei = [j[@"expires_in"] doubleValue];
                if (ei <= 0) ei = 3600;
                [ud setObject:rt forKey:kPrefYTRefresh];
                [ud setObject:at forKey:kPrefYTAccess];
                [ud setDouble:([[NSDate date] timeIntervalSince1970] + ei) forKey:kPrefYTExp];
                [self showAlert:@"Dang nhap YouTube" message:@"Thanh cong! Tu gio nghe nhac YouTube se khong bi hoi bot."];
                if (self.pendingYTVideoId.length == 11) {
                    [self resolveYouTubeVideoId:self.pendingYTVideoId title:self.pendingYTTitle stage:0];
                }
                return;
            }
            NSString *errCode = [j isKindOfClass:[NSDictionary class]] ? j[@"error"] : nil;
            if ([errCode isEqualToString:@"authorization_pending"] || [errCode isEqualToString:@"slow_down"]) {
                [self showYouTubeTVCodePrompt:userCode deviceCode:deviceCode verifyURL:verifyUrl statusNote:@"Chua thay xac nhan tren dien thoai, bam thu lai"];
            } else {
                [self showAlert:@"Dang nhap YouTube" message:[NSString stringWithFormat:@"Loi: %@", errCode ?: @"Ma het han, thu lay ma moi"]];
            }
        });
    }];
    [task resume];
}

- (void)logoutYouTube {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud removeObjectForKey:kPrefYTRefresh];
    [ud removeObjectForKey:kPrefYTAccess];
    [ud removeObjectForKey:kPrefYTExp];
    [self showAlert:@"YouTube" message:@"Da dang xuat tai khoan YouTube."];
}

- (void)resolveYouTubeVideoId:(NSString *)videoId title:(NSString *)title stage:(NSInteger)stage {
    if (videoId.length != 11) return;
    self.pendingYTVideoId = videoId;
    self.pendingYTTitle = title;
    self.pendingYTStage = stage;

    BOOL signedIn = [self isYouTubeSignedIn];
    [self fetchYTVisitorData:^(NSString *vd) {
        if (signedIn && stage < 2) {
            [self fetchYTAccessToken:^(NSString *token) {
                [self executeYTPlayerVideoId:videoId title:title stage:stage visitorData:vd bearerToken:token];
            }];
        } else {
            [self executeYTPlayerVideoId:videoId title:title stage:stage visitorData:vd bearerToken:nil];
        }
    }];
}

- (void)executeYTPlayerVideoId:(NSString *)videoId title:(NSString *)title stage:(NSInteger)stage visitorData:(NSString *)vd bearerToken:(NSString *)token {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/player?prettyPrint=false"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"https://www.youtube.com" forHTTPHeaderField:@"Origin"];

    NSString *ua = kYTVisionUA;
    NSString *clientIdHdr = @"101";
    NSString *clientVerHdr = @"1.02";
    NSMutableDictionary *clientDict = nil;

    if (token.length > 10 && stage == 0) {
        // Signed-in IOS client (same as ipad-tube auth_ios_call)
        ua = kYTIosUA;
        clientIdHdr = @"5";
        clientVerHdr = @"20.10.4";
        clientDict = [@{
            @"clientName": @"IOS", @"clientVersion": @"20.10.4",
            @"deviceMake": @"Apple", @"deviceModel": @"iPhone16,2",
            @"osName": @"iPhone", @"osVersion": @"18.3.2.22D82",
            @"userAgent": ua, @"hl": @"vi", @"gl": @"VN"
        } mutableCopy];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    } else if (token.length > 10 && stage == 1) {
        // Signed-in TVHTML5 client (same as ipad-tube tv_call)
        ua = kYTTvUA;
        clientIdHdr = @"7";
        clientVerHdr = @"7.20251120.13.00";
        clientDict = [@{
            @"clientName": @"TVHTML5", @"clientVersion": @"7.20251120.13.00",
            @"userAgent": ua, @"hl": @"vi", @"gl": @"VN"
        } mutableCopy];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    } else if (stage == 0 || (token.length > 10 && stage == 2)) {
        // Anonymous VISIONOS client + visitorData (same as ipad-tube hlsclient.rs)
        ua = kYTVisionUA;
        clientIdHdr = @"101";
        clientVerHdr = @"1.02";
        clientDict = [@{
            @"clientName": @"VISIONOS", @"clientVersion": @"1.02",
            @"deviceMake": @"Apple", @"deviceModel": @"RealityDevice17,1",
            @"osName": @"visionOS", @"osVersion": @"26.5.23O471",
            @"userAgent": ua, @"hl": @"vi", @"gl": @"VN"
        } mutableCopy];
    } else if (stage == 1) {
        // Anonymous IOS client + visitorData
        ua = kYTIosUA;
        clientIdHdr = @"5";
        clientVerHdr = @"20.10.4";
        clientDict = [@{
            @"clientName": @"IOS", @"clientVersion": @"20.10.4",
            @"deviceMake": @"Apple", @"deviceModel": @"iPhone16,2",
            @"osName": @"iPhone", @"osVersion": @"18.3.2.22D82",
            @"userAgent": ua, @"hl": @"vi", @"gl": @"VN"
        } mutableCopy];
    } else {
        // Anonymous ANDROID_VR fallback
        ua = @"com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip";
        clientIdHdr = @"28";
        clientVerHdr = @"1.56.21";
        clientDict = [@{
            @"clientName": @"ANDROID_VR", @"clientVersion": @"1.56.21",
            @"deviceMake": @"Oculus", @"deviceModel": @"Quest 3",
            @"osName": @"Android", @"osVersion": @"12L",
            @"userAgent": ua, @"hl": @"vi", @"gl": @"VN"
        } mutableCopy];
    }

    if (vd.length > 0 && token.length == 0) {
        clientDict[@"visitorData"] = vd;
        [req setValue:vd forHTTPHeaderField:@"X-Goog-Visitor-Id"];
    }
    [req setValue:ua forHTTPHeaderField:@"User-Agent"];
    [req setValue:clientIdHdr forHTTPHeaderField:@"X-YouTube-Client-Name"];
    [req setValue:clientVerHdr forHTTPHeaderField:@"X-YouTube-Client-Version"];

    NSDictionary *body = @{
        @"videoId": videoId,
        @"contentCheckOk": @YES,
        @"racyCheckOk": @YES,
        @"context": @{ @"client": clientDict }
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || !data) {
                if (stage < 2) {
                    [self resolveYouTubeVideoId:videoId title:title stage:stage + 1];
                } else {
                    [self showYouTubeErrorAlert:[NSString stringWithFormat:@"Loi ket noi (%ld): %@", (long)err.code, err.localizedDescription ?: @"Khong ket noi duoc"]];
                }
                return;
            }
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSDictionary *sd = [json isKindOfClass:[NSDictionary class]] ? json[@"streamingData"] : nil;
            NSMutableArray *candidates = [NSMutableArray array];

            if ([sd isKindOfClass:[NSDictionary class]]) {
                if ([sd[@"hlsManifestUrl"] isKindOfClass:[NSString class]] && [sd[@"hlsManifestUrl"] length] > 0) {
                    [candidates addObject:sd[@"hlsManifestUrl"]];
                }
                if ([sd[@"formats"] isKindOfClass:[NSArray class]]) {
                    for (NSDictionary *f in sd[@"formats"]) {
                        NSString *u = [f isKindOfClass:[NSDictionary class]] ? f[@"url"] : nil;
                        if ([u isKindOfClass:[NSString class]] && u.length > 0 && ![candidates containsObject:u]) {
                            [candidates addObject:u];
                            break;
                        }
                    }
                }
                NSArray *adaptive = sd[@"adaptiveFormats"];
                if ([adaptive isKindOfClass:[NSArray class]]) {
                    for (NSDictionary *f in adaptive) {
                        NSString *mime = [f isKindOfClass:[NSDictionary class]] ? f[@"mimeType"] : nil;
                        NSString *u = [f isKindOfClass:[NSDictionary class]] ? f[@"url"] : nil;
                        if ([mime isKindOfClass:[NSString class]] && [u isKindOfClass:[NSString class]] &&
                            [mime rangeOfString:@"audio/mp4"].location != NSNotFound && ![candidates containsObject:u]) {
                            [candidates addObject:u];
                            break;
                        }
                    }
                }
            }

            if (candidates.count > 0) {
                NSString *resolvedTitle = title;
                if (resolvedTitle.length == 0 && [json[@"videoDetails"][@"title"] isKindOfClass:[NSString class]]) {
                    resolvedTitle = json[@"videoDetails"][@"title"];
                }
                [[NSUserDefaults standardUserDefaults] setObject:videoId forKey:kPrefLastYTVid];
                [[NSUserDefaults standardUserDefaults] removeObjectForKey:kPrefStreamURL];
                [self playStreamCandidates:candidates
                                     title:(resolvedTitle ?: [NSString stringWithFormat:@"YouTube (%@)", videoId])
                                   headers:@{ @"User-Agent": ua }
                        saveAsDirectStream:NO
                                   videoId:videoId
                                     stage:stage];
                return;
            }

            if (stage < 2) {
                [self resolveYouTubeVideoId:videoId title:title stage:stage + 1];
                return;
            }

            NSString *reason = json[@"playabilityStatus"][@"reason"] ?: json[@"playabilityStatus"][@"status"] ?: @"Khong lay duoc luong audio";
            [self showYouTubeErrorAlert:[NSString stringWithFormat:@"Khong phat duoc: %@", reason]];
        });
    }];
    [task resume];
}

- (void)searchYouTubeDirect:(NSString *)query {
    NSURL *url = [NSURL URLWithString:@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
    NSDictionary *body = @{
        @"query": query,
        @"context": @{ @"client": @{ @"clientName": @"WEB", @"clientVersion": @"2.20250301.00.00", @"hl": @"vi", @"gl": @"VN" } }
    };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || !data) {
                [self showAlert:@"YouTube truc tiep" message:[NSString stringWithFormat:@"Loi tim kiem (%ld): %@", (long)err.code, err.localizedDescription ?: @"Khong ket noi duoc"]];
                return;
            }
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSMutableArray *results = [NSMutableArray array];
            NSMutableSet *seen = [NSMutableSet set];
            collectYTVideoRenderers(json, results, seen);
            if (results.count == 0) {
                [self showAlert:@"YouTube" message:@"Khong tim thay video nao. Thu tu khoa khac."];
                return;
            }
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"YouTube: %@", query]
                                                                           message:@"Chon bai de phat truc tiep"
                                                                    preferredStyle:UIAlertControllerStyleActionSheet];
            NSUInteger cap = MIN((NSUInteger)10, results.count);
            for (NSUInteger i = 0; i < cap; i++) {
                NSDictionary *it = results[i];
                NSString *name = it[@"title"];
                NSString *vid = it[@"videoId"];
                [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [self resolveYouTubeVideoId:vid title:name stage:0];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
            [self presentSheet:sheet fromView:self.musicBtn];
        });
    }];
    [task resume];
}

- (void)streamDidFinish:(NSNotification *)note {
    if (!self.streamPlayer || note.object != self.streamPlayer.currentItem) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.streamPlaying) {
            [self.streamPlayer seekToTime:kCMTimeZero];
            [self.streamPlayer play];
        }
    });
}

- (void)toggleMusic {
    [self bumpAlpha];
    if (self.streamPlayer) {
        if (self.streamPlaying) {
            [self.streamPlayer pause];
            self.streamPlaying = NO;
        } else {
            [self configureAudioSession];
            [self.streamPlayer play];
            self.streamPlaying = YES;
        }
        [self updateButtonStates];
        return;
    }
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
    if (files.count > 0) {
        NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefTrack];
        NSString *pick = (saved && [files containsObject:saved]) ? saved : files.firstObject;
        [self playTrackNamed:pick];
        return;
    }
    NSString *savedYTVid = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefLastYTVid];
    if (savedYTVid.length == 11) {
        NSString *st = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefStreamTitle] ?: @"YouTube";
        [self resolveYouTubeVideoId:savedYTVid title:st stage:0];
        return;
    }
    NSString *savedStream = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefStreamURL];
    if (savedStream.length > 0) {
        NSString *st = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefStreamTitle] ?: @"Online";
        [self playStreamURLString:savedStream title:st];
        return;
    }
    [self showAlert:@"Chua co nhac" message:@"Giu nut M de tim nhac YouTube, dan link YouTube, hoac chep file .mp3 vao /var/mobile/Media/iBookMusic"];
}

- (void)promptYouTubeLink {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Dan link YouTube"
                                                                message:@"Dan link YouTube hoac Video ID (chay ngam)"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://youtu.be/...";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Phat" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *raw = ac.textFields.firstObject.text ?: @"";
        NSString *vid = extractYouTubeVideoId(raw);
        if (!vid) {
            [self showAlert:@"YouTube" message:@"Khong tim thay Video ID hop le trong link."];
            return;
        }
        [self resolveYouTubeVideoId:vid title:nil stage:0];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huy" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)promptMusicSearchWithSource:(NSString *)src title:(NSString *)title {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:@"Nhap ten bai hat hoac tu khoa (vi du: lofi doc sach)"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"lofi doc sach";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Tim" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *q = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (q.length == 0) return;
        if ([src isEqualToString:@"yt"]) {
            [self searchYouTubeDirect:q];
        } else {
            [self searchMusicQuery:q source:src];
        }
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huy" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)searchMusicQuery:(NSString *)query source:(NSString *)src {
    NSString *urlStr = [NSString stringWithFormat:@"%@/search?q=%@&src=%@", kRadioProxyBase, strictURLEncode(query), src];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || !data) {
                [self showAlert:@"Loi tim kiem" message:@"Khong ket noi duoc may chu tim nhac."];
                return;
            }
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *items = [json isKindOfClass:[NSDictionary class]] ? json[@"items"] : nil;
            if (![items isKindOfClass:[NSArray class]] || items.count == 0) {
                [self showAlert:@"Khong tim thay" message:@"Thu tu khoa khac."];
                return;
            }
            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Ket qua: %@", query]
                                                                           message:@"Chon bai de phat ngam"
                                                                    preferredStyle:UIAlertControllerStyleActionSheet];
            NSUInteger cap = MIN((NSUInteger)10, items.count);
            for (NSUInteger i = 0; i < cap; i++) {
                NSDictionary *it = items[i];
                NSString *name = it[@"name"] ?: @"Audio";
                NSString *surl = it[@"url"];
                if (!surl) continue;
                [sheet addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    [self playStreamURLString:surl title:name];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
            [self presentSheet:sheet fromView:self.musicBtn];
        });
    }];
    [task resume];
}

- (void)musicLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self bumpAlpha];
    NSArray *files = [self musicFiles];
    NSString *subtitle = self.streamPlaying && self.currentStreamTitle.length > 0
        ? [NSString stringWithFormat:@"Dang phat: %@", self.currentStreamTitle]
        : kMusicDir;

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Nhac nen"
                                                                message:subtitle
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:@"Tim nhac YouTube..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptMusicSearchWithSource:@"yt" title:@"Tim nhac YouTube"];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Dan link YouTube..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptYouTubeLink];
    }]];
    if ([self isYouTubeSignedIn]) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dang xuat YouTube (Da dang nhap)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self logoutYouTube];
        }]];
    } else {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dang nhap YouTube (Ma TV)..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self startYouTubeTVLogin];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Tim nhac MP3 Online..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptMusicSearchWithSource:@"audius" title:@"Tim nhac MP3 Online"];
    }]];
    for (NSString *f in files) {
        [ac addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:@"[May] %@", f] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self playTrackNamed:f];
        }]];
    }
    NSArray *vols = @[ @0.2f, @0.4f, @0.7f, @1.0f ];
    for (NSNumber *v in vols) {
        NSString *label = [NSString stringWithFormat:@"Am luong %d%%", (int)(v.floatValue * 100)];
        [ac addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[NSUserDefaults standardUserDefaults] setFloat:v.floatValue forKey:kPrefVolume];
            self.player.volume = v.floatValue;
            self.streamPlayer.volume = v.floatValue;
        }]];
    }
    if (self.player || self.streamPlayer) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Tat nhac" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self stopAllMusic];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:ac fromView:self.musicBtn];
}

#pragma mark - Book Text + Metadata Extraction & Page Turn Auto-Read

- (NSDictionary *)extractCurrentBookContext {
    // 1. EPUB via active UIWebView
    NSMutableArray *webs = [NSMutableArray array];
    collectWebViews([self activeWindow], webs);
    for (UIWebView *wv in webs) {
        NSString *sel = normalizeSpeechText([wv stringByEvaluatingJavaScriptFromString:@"window.getSelection().toString()"]);
        NSString *rawBody = [wv stringByEvaluatingJavaScriptFromString:@"document.body ? document.body.innerText : ''"];
        NSString *body = normalizeSpeechText(rawBody);
        NSString *text = sel.length > 0 ? sel : (body.length > 20 ? body : nil);
        if (text) {
            NSString *docTitle = [[wv stringByEvaluatingJavaScriptFromString:@"document.title || ''"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (docTitle.length == 0) docTitle = findNavBarTitle([self activeWindow]) ?: @"Sach EPUB";
            NSString *heading = [[wv stringByEvaluatingJavaScriptFromString:@"(function(){var h=document.querySelector('h1,h2,h3');return h?h.innerText:'';})()"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (heading.length == 0) heading = detectChapterFromRawText(rawBody) ?: @"";
            return @{
                @"text": text,
                @"bookId": [NSString stringWithFormat:@"epub_%@", docTitle],
                @"title": docTitle,
                @"page": @0,
                @"totalPages": @0,
                @"chapter": heading ?: @""
            };
        }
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
        NSString *rawPdf = extractTextFromPDFPage(page);
        NSString *pdfText = normalizeSpeechText(rawPdf);
        size_t pNum = CGPDFPageGetPageNumber(page);
        CGPDFDocumentRef doc = CGPDFPageGetDocument(page);
        size_t totalP = doc ? CGPDFDocumentGetNumberOfPages(doc) : 0;
        NSString *pdfTitle = extractPDFTitle(page);
        CGPDFPageRelease(page);

        if (pdfTitle.length == 0) pdfTitle = findNavBarTitle([self activeWindow]);
        if (pdfTitle.length == 0) pdfTitle = [NSString stringWithFormat:@"PDF (%zu trang)", totalP];
        NSString *chap = detectChapterFromRawText(rawPdf) ?: @"";
        return @{
            @"text": pdfText ?: @"",
            @"bookId": [NSString stringWithFormat:@"pdf_%@_%zu", pdfTitle, totalP],
            @"title": pdfTitle,
            @"page": @((NSUInteger)pNum),
            @"totalPages": @((NSUInteger)totalP),
            @"chapter": chap,
            @"isPDF": @YES
        };
    }

    return nil;
}

#pragma mark - Page / Screen Capture & Cloud OCR (Workers AI Vision)

- (NSData *)capturePDFPageJPEG {
    CGPDFPageRef page = NULL;
    @synchronized(gPDFLock) {
        if (gLastPDFPage) {
            page = gLastPDFPage;
            CGPDFPageRetain(page);
        }
    }
    if (!page) return nil;
    NSData *jpeg = nil;
    @autoreleasepool {
        CGRect box = CGPDFPageGetBoxRect(page, kCGPDFMediaBox);
        if (box.size.width > 10 && box.size.height > 10) {
            CGFloat maxW = 1000.0;
            CGFloat scale = MIN(maxW / box.size.width, 1400.0 / box.size.height);
            CGSize target = CGSizeMake(floor(box.size.width * scale), floor(box.size.height * scale));
            UIGraphicsBeginImageContextWithOptions(target, YES, 1.0);
            CGContextRef ctx = UIGraphicsGetCurrentContext();
            if (ctx) {
                [[UIColor whiteColor] setFill];
                CGContextFillRect(ctx, CGRectMake(0, 0, target.width, target.height));
                CGContextTranslateCTM(ctx, 0.0, target.height);
                CGContextScaleCTM(ctx, scale, -scale);
                CGContextTranslateCTM(ctx, -box.origin.x, -box.origin.y);
                if (orig_CGContextDrawPDFPage) {
                    orig_CGContextDrawPDFPage(ctx, page);
                } else {
                    CGContextDrawPDFPage(ctx, page);
                }
                UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
                if (img) jpeg = UIImageJPEGRepresentation(img, 0.72);
            }
            UIGraphicsEndImageContext();
        }
    }
    CGPDFPageRelease(page);
    return jpeg;
}

- (NSData *)captureActiveScreenJPEG {
    UIWindow *win = [self activeWindow];
    if (!win) return nil;
    NSData *jpeg = nil;
    @autoreleasepool {
        BOOL wasHidden = self.pillView.hidden;
        self.pillView.hidden = YES;
        CGRect b = win.bounds;
        // Scale 1.0 keeps memory <4MB on iPad Mini 1 (768x1024) while remaining sharp for OCR
        UIGraphicsBeginImageContextWithOptions(b.size, YES, 1.0);
        BOOL ok = [win drawViewHierarchyInRect:b afterScreenUpdates:NO];
        if (!ok) {
            [win.layer renderInContext:UIGraphicsGetCurrentContext()];
        }
        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        self.pillView.hidden = wasHidden;
        if (img) jpeg = UIImageJPEGRepresentation(img, 0.72);
    }
    return jpeg;
}

- (NSString *)imageSampleKey:(NSData *)data {
    if (data.length == 0) return @"";
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger len = data.length;
    NSUInteger h = len;
    NSUInteger step = MAX((NSUInteger)1, len / 64);
    for (NSUInteger i = 0; i < len; i += step) {
        h = (h * 33) ^ bytes[i];
    }
    return [NSString stringWithFormat:@"scr_%lu_%lu", (unsigned long)len, (unsigned long)h];
}

- (NSMutableDictionary *)loadOcrCache {
    NSData *data = [NSData dataWithContentsOfFile:kOcrCacheFile];
    if (data) {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if ([obj isKindOfClass:[NSMutableDictionary class]]) return obj;
    }
    return [NSMutableDictionary dictionary];
}

- (void)saveOcrCache:(NSMutableDictionary *)cache {
    // ponytail: cap at 40 cached OCR pages on disk; raise or switch to SQLite if caching whole books
    while (cache.count > 40) {
        [cache removeObjectForKey:cache.allKeys.firstObject];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:cache options:0 error:nil];
    if (data) [data writeToFile:kOcrCacheFile atomically:YES];
}

- (void)requestCloudOCRWithJPEG:(NSData *)jpeg cacheKey:(NSString *)cacheKey context:(NSDictionary *)baseCtx fromBeginning:(BOOL)fromStart silentIfEmpty:(BOOL)silent {
    if (!jpeg || jpeg.length < 500) {
        if (!silent) [self showAlert:@"Khong chup duoc trang" message:@"Mo trang sach truoc khi bam R."];
        return;
    }

    NSMutableDictionary *cache = [self loadOcrCache];
    NSString *cachedText = cache[cacheKey];
    if ([cachedText isKindOfClass:[NSString class]] && cachedText.length > 0) {
        NSMutableDictionary *ctx = [baseCtx mutableCopy] ?: [NSMutableDictionary dictionary];
        ctx[@"text"] = cachedText;
        if (!ctx[@"chapter"] || [ctx[@"chapter"] length] == 0) {
            ctx[@"chapter"] = detectChapterFromRawText(cachedText) ?: @"";
        }
        [self beginSpeakingContext:ctx fromBeginning:fromStart];
        return;
    }

    NSString *apiKey = [[[NSUserDefaults standardUserDefaults] stringForKey:kPrefApiKey]
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (apiKey.length == 0) {
        if (!silent) {
            [self showAlert:@"Can API Key Vivibe" message:@"Giu nut R -> Nhap API Key Vivibe de quet OCR trang sach hinh anh."];
        }
        return;
    }

    self.ttsSessionId++;
    NSUInteger sid = self.ttsSessionId;
    [self.ttsPlayer stop];
    self.ttsPlayer = nil;
    self.ttsActive = NO;
    self.ttsPaused = NO;
    self.ocrLoading = YES;
    [self updateButtonStates];

    NSString *urlStr = [NSString stringWithFormat:@"%@?key=%@", kOcrWorkerBase, strictURLEncode(apiKey)];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 35.0;
    [req setValue:@"image/jpeg" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    req.HTTPBody = jpeg;

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sid != self.ttsSessionId) return;
            self.ocrLoading = NO;
            [self updateButtonStates];

            if (err || !data) {
                if (!silent) {
                    [self showAlert:@"Loi OCR" message:[NSString stringWithFormat:@"Khong ket noi duoc OCR (%ld). Kiem tra Wi-Fi.", (long)err.code]];
                }
                return;
            }
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSString *rawText = [j isKindOfClass:[NSDictionary class]] ? j[@"text"] : nil;
            NSString *clean = normalizeSpeechText(rawText);
            if (clean.length == 0) {
                if (!silent) {
                    NSString *detail = [j isKindOfClass:[NSDictionary class]] ? (j[@"detail"] ?: j[@"error"]) : nil;
                    [self showAlert:@"Khong thay chu" message:(detail ?: @"Trang nay khong co chu de doc.")];
                }
                return;
            }

            NSMutableDictionary *c2 = [self loadOcrCache];
            c2[cacheKey] = clean;
            [self saveOcrCache:c2];

            NSMutableDictionary *ctx = [baseCtx mutableCopy] ?: [NSMutableDictionary dictionary];
            ctx[@"text"] = clean;
            if (!ctx[@"chapter"] || [ctx[@"chapter"] length] == 0) {
                ctx[@"chapter"] = detectChapterFromRawText(rawText) ?: @"";
            }
            [self beginSpeakingContext:ctx fromBeginning:fromStart];
        });
    }];
    [task resume];
}

- (void)onPDFPageChanged:(size_t)pageNum {
    BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
    if (!autoPage) return;
    [self.pageDebounceTimer invalidate];
    self.pageDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.45
                                                              target:self
                                                            selector:@selector(handleDebouncedPageTurn)
                                                            userInfo:nil
                                                             repeats:NO];
}

- (void)handleDebouncedPageTurn {
    BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
    if (!autoPage) return;
    if (!self.ttsActive || self.ttsPaused) return;
    [self startReadingCurrentPageFromBeginning:YES silentIfEmpty:YES];
}

#pragma mark - Vietnamese Online TTS (Vivibe Worker + Google TTS fallback)

- (NSURL *)ttsURLForChunk:(NSString *)chunk {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSString *apiKey = [[ud stringForKey:kPrefApiKey] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (apiKey.length > 0) {
        NSString *v = [ud stringForKey:kPrefVivibeVoice] ?: @"my_review";
        NSString *full = [NSString stringWithFormat:@"%@?q=%@&voice=%@&speed=0.9&key=%@",
                          kVivibeWorkerBase, strictURLEncode(chunk), strictURLEncode(v), strictURLEncode(apiKey)];
        return [NSURL URLWithString:full];
    }
    NSString *gUrl = [NSString stringWithFormat:
                      @"https://translate.googleapis.com/translate_tts?ie=UTF-8&client=gtx&tl=vi&q=%@",
                      strictURLEncode(chunk)];
    NSString *full = [kTTSProxyBase stringByAppendingString:strictURLEncode(gUrl)];
    return [NSURL URLWithString:full];
}

- (void)fetchChunkAtIndex:(NSUInteger)idx session:(NSUInteger)sid completion:(void (^)(NSData *data))cb {
    if (idx >= self.ttsChunks.count) {
        if (cb) cb(nil);
        return;
    }
    NSURL *url = [self ttsURLForChunk:self.ttsChunks[idx]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setValue:@"Mozilla/5.0" forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (sid != self.ttsSessionId) return;
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            if (!err && code == 200 && data.length > 100) {
                if (cb) cb(data);
            } else {
                if (cb) cb(nil);
            }
        });
    }];
    [task resume];
}

- (void)playTTSData:(NSData *)data session:(NSUInteger)sid {
    if (sid != self.ttsSessionId || !self.ttsActive) return;
    if (!data) {
        [self stopTTSKeepBookmark:YES];
        [self showAlert:@"Loi tai giong doc" message:@"Kiem tra Wi-Fi hoac API Key Vivibe."];
        return;
    }
    [self configureAudioSession];
    NSError *err = nil;
    self.ttsPlayer = [[AVAudioPlayer alloc] initWithData:data error:&err];
    if (err || !self.ttsPlayer) {
        [self stopTTSKeepBookmark:YES];
        return;
    }
    self.ttsPlayer.delegate = self;
    self.ttsPlayer.enableRate = YES;
    float rate = [[NSUserDefaults standardUserDefaults] floatForKey:kPrefRate];
    if (rate < 0.7f || rate > 1.8f) rate = 1.0f;
    self.ttsPlayer.rate = rate;
    [self.ttsPlayer prepareToPlay];
    [self saveCurrentBookProgress];
    if (!self.ttsPaused) {
        [self.ttsPlayer play];
    }
    [self updateButtonStates];

    NSUInteger nextIdx = self.ttsIndex + 1;
    if (nextIdx < self.ttsChunks.count) {
        [self fetchChunkAtIndex:nextIdx session:sid completion:^(NSData *nextData) {
            if (sid == self.ttsSessionId && nextData) {
                self.prefetchedData = nextData;
                self.prefetchedIndex = nextIdx;
            }
        }];
    }
}

- (void)playNextHTTPChunk {
    NSUInteger sid = self.ttsSessionId;
    if (!self.ttsActive || self.ttsIndex >= self.ttsChunks.count) {
        [self clearBookmarkForKey:self.currentTextKey];
        [self stopTTSKeepBookmark:NO];
        return;
    }
    if (self.prefetchedData && self.prefetchedIndex == self.ttsIndex) {
        NSData *cached = self.prefetchedData;
        self.prefetchedData = nil;
        [self playTTSData:cached session:sid];
        return;
    }
    [self fetchChunkAtIndex:self.ttsIndex session:sid completion:^(NSData *data) {
        [self playTTSData:data session:sid];
    }];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    if (player != self.ttsPlayer) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.ttsActive) return;
        self.ttsIndex++;
        [self playNextHTTPChunk];
    });
}

- (void)stopTTSKeepBookmark:(BOOL)keepBookmark {
    if (keepBookmark && self.currentTextKey.length > 0 && self.ttsChunks.count > 0 && self.ttsIndex < self.ttsChunks.count) {
        [self saveCurrentBookProgress];
    }
    self.ttsSessionId++;
    self.ocrLoading = NO;
    self.ttsActive = NO;
    self.ttsPaused = NO;
    [self.ttsPlayer stop];
    self.ttsPlayer = nil;
    self.ttsChunks = nil;
    self.prefetchedData = nil;
    [self updateButtonStates];
}

- (void)beginSpeakingContext:(NSDictionary *)ctx fromBeginning:(BOOL)fromStart {
    NSString *text = ctx[@"text"];
    if (text.length == 0) return;

    NSString *key = textFingerprint(text);
    NSString *apiKey = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefApiKey];
    NSUInteger chunkMax = (apiKey.length > 0) ? 280 : 180;
    NSArray *chunks = splitIntoTTSChunks(text, chunkMax);
    if (chunks.count == 0) return;

    NSUInteger startIdx = 0;
    if (fromStart) {
        [self clearBookmarkForKey:key];
    } else {
        NSUInteger saved = [self savedBookmarkForKey:key];
        if (saved < chunks.count) startIdx = saved;
    }

    self.ttsSessionId++;
    [self.ttsPlayer stop];
    self.ttsPlayer = nil;
    self.ocrLoading = NO;
    self.currentTextKey = key;
    self.currentBookId = ctx[@"bookId"];
    self.currentBookTitle = ctx[@"title"];
    self.currentPage = [ctx[@"page"] unsignedIntegerValue];
    self.currentTotalPages = [ctx[@"totalPages"] unsignedIntegerValue];
    self.currentChapter = ctx[@"chapter"];
    self.ttsChunks = chunks;
    self.ttsIndex = startIdx;
    self.prefetchedData = nil;
    self.ttsActive = YES;
    self.ttsPaused = NO;
    [self saveCurrentBookProgress];
    [self updateButtonStates];
    [self playNextHTTPChunk];
}

- (void)startReadingCurrentPageFromBeginning:(BOOL)fromStart silentIfEmpty:(BOOL)silent {
    BOOL screenOCR = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefScreenOCRMode];
    NSDictionary *ctx = [self extractCurrentBookContext];

    if (screenOCR) {
        // Always capture ONLY the currently visible screen (works for EPUB, scanned PDF, weird-font PDF)
        NSData *jpeg = [self captureActiveScreenJPEG];
        NSString *title = ctx[@"title"] ?: (findNavBarTitle([self activeWindow]) ?: @"Trang man hinh");
        NSString *bookId = ctx[@"bookId"] ?: [NSString stringWithFormat:@"screen_%@", title];
        NSUInteger pNum = [ctx[@"page"] unsignedIntegerValue];
        NSString *cacheKey = ([ctx[@"isPDF"] boolValue] && pNum > 0)
            ? [NSString stringWithFormat:@"%@__p%lu", bookId, (unsigned long)pNum]
            : [self imageSampleKey:jpeg];
        NSDictionary *baseCtx = @{
            @"bookId": bookId,
            @"title": title,
            @"page": ctx[@"page"] ?: @0,
            @"totalPages": ctx[@"totalPages"] ?: @0,
            @"chapter": ctx[@"chapter"] ?: @""
        };
        [self requestCloudOCRWithJPEG:jpeg cacheKey:cacheKey context:baseCtx fromBeginning:fromStart silentIfEmpty:silent];
        return;
    }

    NSString *text = ctx[@"text"];
    if (text.length >= 15) {
        [self beginSpeakingContext:ctx fromBeginning:fromStart];
        return;
    }

    // Auto OCR fallback for image-only / scanned PDFs (or pages without extractable text)
    NSData *jpeg = [ctx[@"isPDF"] boolValue] ? ([self capturePDFPageJPEG] ?: [self captureActiveScreenJPEG]) : [self captureActiveScreenJPEG];
    NSString *title = ctx[@"title"] ?: (findNavBarTitle([self activeWindow]) ?: @"Sach scan");
    NSString *bookId = ctx[@"bookId"] ?: [NSString stringWithFormat:@"scan_%@", title];
    NSUInteger pNum = [ctx[@"page"] unsignedIntegerValue];
    NSString *cacheKey = ([ctx[@"isPDF"] boolValue] && pNum > 0)
        ? [NSString stringWithFormat:@"%@__p%lu", bookId, (unsigned long)pNum]
        : [self imageSampleKey:jpeg];
    NSDictionary *baseCtx = @{
        @"bookId": bookId,
        @"title": title,
        @"page": ctx[@"page"] ?: @0,
        @"totalPages": ctx[@"totalPages"] ?: @0,
        @"chapter": ctx[@"chapter"] ?: @""
    };
    [self requestCloudOCRWithJPEG:jpeg cacheKey:cacheKey context:baseCtx fromBeginning:fromStart silentIfEmpty:silent];
}

- (void)toggleRead {
    [self bumpAlpha];

    if (self.ocrLoading) {
        [self stopTTSKeepBookmark:NO];
        return;
    }

    if (self.ttsActive) {
        if (self.ttsPaused) {
            BOOL screenOCR = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefScreenOCRMode];
            if (!screenOCR) {
                NSDictionary *ctx = [self extractCurrentBookContext];
                NSString *nowKey = textFingerprint(ctx[@"text"]);
                if (nowKey.length > 0 && ![nowKey isEqualToString:self.currentTextKey]) {
                    [self startReadingCurrentPageFromBeginning:NO silentIfEmpty:NO];
                    return;
                }
            }
            self.ttsPaused = NO;
            [self configureAudioSession];
            if (self.ttsPlayer) {
                [self.ttsPlayer play];
                [self updateButtonStates];
            } else {
                [self playNextHTTPChunk];
            }
        } else {
            self.ttsPaused = YES;
            [self.ttsPlayer pause];
            [self saveCurrentBookProgress];
            [self updateButtonStates];
        }
        return;
    }

    [self startReadingCurrentPageFromBeginning:NO silentIfEmpty:NO];
}

- (void)readLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self bumpAlpha];
    BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
    BOOL screenOCR = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefScreenOCRMode];
    NSString *modeLabel = [NSString stringWithFormat:@"%@ | %@",
                           autoPage ? @"Lat trang la doc" : @"Doc tiep diem dung",
                           screenOCR ? @"OCR man hinh: BAT" : @"OCR: Tu dong (PDF anh)"];

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Doc sach (Vivibe + OCR)"
                                                                message:modeLabel
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    if (self.ttsActive || self.ocrLoading) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dung doc (luu diem dung)" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self stopTTSKeepBookmark:YES];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Lich su doc sach (Trang/Chuong)..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self showReadingHistory];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Doc lai tu dau trang nay" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self startReadingCurrentPageFromBeginning:YES silentIfEmpty:NO];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(screenOCR ? @"OCR: Chuyen ve Tu dong (nhanh)" : @"OCR: Bat chi doc trang tren man hinh (moi sach)")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [[NSUserDefaults standardUserDefaults] setBool:!screenOCR forKey:kPrefScreenOCRMode];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:(autoPage ? @"Chuyen: Doc tiep tu diem dung" : @"Chuyen: Lat trang nao doc trang do")
                                           style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [[NSUserDefaults standardUserDefaults] setBool:!autoPage forKey:kPrefAutoPage];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Chon giong Vivibe..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self showVivibeVoicePicker];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Nhap API Key Vivibe..." style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self promptVivibeApiKey];
    }]];
    NSDictionary *rates = @{ @"Toc do 0.85x": @0.85f, @"Toc do 1.0x": @1.0f, @"Toc do 1.25x": @1.25f, @"Toc do 1.5x": @1.5f };
    for (NSString *k in @[ @"Toc do 0.85x", @"Toc do 1.0x", @"Toc do 1.25x", @"Toc do 1.5x" ]) {
        NSNumber *val = rates[k];
        [ac addAction:[UIAlertAction actionWithTitle:k style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[NSUserDefaults standardUserDefaults] setFloat:val.floatValue forKey:kPrefRate];
            if (self.ttsPlayer) self.ttsPlayer.rate = val.floatValue;
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:ac fromView:self.readBtn];
}

- (void)promptVivibeApiKey {
    UIViewController *vc = [self topViewController];
    if (!vc) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Vivibe API Key"
                                                                message:@"Dan API Key cua simon-vivibe-tts"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"sk-simon-...";
        tf.text = [[NSUserDefaults standardUserDefaults] stringForKey:kPrefApiKey] ?: @"";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Luu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = [ac.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        [[NSUserDefaults standardUserDefaults] setObject:val forKey:kPrefApiKey];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Huy" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:ac animated:YES completion:nil];
}

- (void)showVivibeVoicePicker {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Giong Vivibe"
                                                                message:@"Chon giong doc sach"
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *items = @[
        @[ @"My Review (cham)", @"my_review" ],
        @[ @"Hoai Nam (sach noi)", @"hoai_nam" ],
        @[ @"An Nhien (nu am)", @"an_nhien" ],
        @[ @"Hung Dung (nam)", @"hung_dung" ],
        @[ @"Chi Mai (Ha Noi)", @"chi_mai" ],
        @[ @"Quoc Khanh", @"quoc_khanh" ]
    ];
    for (NSArray *pair in items) {
        [ac addAction:[UIAlertAction actionWithTitle:pair[0] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [[NSUserDefaults standardUserDefaults] setObject:pair[1] forKey:kPrefVivibeVoice];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Dong" style:UIAlertActionStyleCancel handler:nil]];
    [self presentSheet:ac fromView:self.readBtn];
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
