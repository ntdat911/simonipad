#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <substrate.h>

static NSString *const kMusicDir = @"/var/mobile/Media/iBookMusic";
static NSString *const kTTSProxyBase = @"http://simonradio-proxy.simon-x-smg.workers.dev/proxy/tts.mp3?url=";
static NSString *const kVivibeWorkerBase = @"http://simon-vivibe-tts.simon-x-smg.workers.dev/tts.mp3";
static NSString *const kPrefTrack = @"iBookMusic_Track";
static NSString *const kPrefVolume = @"iBookMusic_Volume";
static NSString *const kPrefRate = @"iBookMusic_Rate";
static NSString *const kPrefApiKey = @"iBookMusic_VivibeKey";
static NSString *const kPrefVivibeVoice = @"iBookMusic_VivibeVoice";
static NSString *const kPrefAutoPage = @"iBookMusic_AutoPage";       // YES: lat trang la doc trang do
static NSString *const kPrefBookmarks = @"iBookMusic_Bookmarks";     // NSDictionary<textKey, @(chunkIndex)>

// Private CoreGraphics PDF text symbols present in iOS 8-10 CoreGraphics.framework
typedef const void *CGPDFTextStringRef;
typedef CGPDFTextStringRef (*fn_CGPDFPageCopyTextString)(CGPDFPageRef);
typedef size_t (*fn_CGPDFTextStringGetLength)(CGPDFTextStringRef);
typedef UniChar (*fn_CGPDFTextStringGetCharacterAtIndex)(CGPDFTextStringRef, size_t);
typedef void (*fn_CGPDFTextStringRelease)(CGPDFTextStringRef);

static id gPDFLock = nil;
static CGPDFPageRef gLastPDFPage = NULL;
static size_t gLastPDFPageNumber = 0;

@interface IBMController : NSObject <AVAudioPlayerDelegate>
@property (nonatomic, strong) UIView *pillView;
@property (nonatomic, strong) UIButton *musicBtn;
@property (nonatomic, strong) UIButton *readBtn;
@property (nonatomic, strong) AVAudioPlayer *player;
@property (nonatomic, strong) AVAudioPlayer *ttsPlayer;
@property (nonatomic, strong) NSArray *ttsChunks;
@property (nonatomic, copy) NSString *currentTextKey;
@property (nonatomic, assign) NSUInteger ttsIndex;
@property (nonatomic, assign) NSUInteger ttsSessionId;
@property (nonatomic, assign) BOOL ttsActive;
@property (nonatomic, assign) BOOL ttsPaused;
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

    BOOL speaking = (self.ttsActive && !self.ttsPaused);
    [self.readBtn setTitle:(speaking ? @"R*" : @"R") forState:UIControlStateNormal];
    [self.readBtn setTitleColor:(speaking ? [UIColor colorWithRed:0.35 green:0.75 blue:1.0 alpha:1.0] : [UIColor whiteColor])
                       forState:UIControlStateNormal];
}

#pragma mark - Bookmarks (Resume from last stopped sentence)

- (void)saveBookmarkForKey:(NSString *)key index:(NSUInteger)idx {
    if (key.length == 0) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *bm = [[ud dictionaryForKey:kPrefBookmarks] mutableCopy] ?: [NSMutableDictionary dictionary];
    // ponytail: keep up to 30 page bookmarks in NSUserDefaults; move to file if tracking hundreds of books
    if (bm.count > 30 && !bm[key]) {
        [bm removeObjectForKey:bm.allKeys.firstObject];
    }
    bm[key] = @(idx);
    [ud setObject:bm forKey:kPrefBookmarks];
}

- (NSUInteger)savedBookmarkForKey:(NSString *)key {
    if (key.length == 0) return 0;
    NSDictionary *bm = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kPrefBookmarks];
    NSNumber *n = bm[key];
    return n ? n.unsignedIntegerValue : 0;
}

- (void)clearBookmarkForKey:(NSString *)key {
    if (key.length == 0) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *bm = [[ud dictionaryForKey:kPrefBookmarks] mutableCopy];
    if (bm && bm[key]) {
        [bm removeObjectForKey:key];
        [ud setObject:bm forKey:kPrefBookmarks];
    }
}

#pragma mark - Background Music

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

#pragma mark - Book Text Extraction & Page Turn Auto-Read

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

- (void)onPDFPageChanged:(size_t)pageNum {
    BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
    if (!autoPage) return;
    // Debounce 0.45s so fast page flipping does not trigger intermediate pages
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
    // Only auto-read new page if reader is currently active (not manually paused/stopped)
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
    [self saveBookmarkForKey:self.currentTextKey index:self.ttsIndex];
    if (!self.ttsPaused) {
        [self.ttsPlayer play];
    }
    [self updateButtonStates];

    // Prefetch next sentence while current plays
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
        // Finished whole page -> clear bookmark so next time starts fresh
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
        [self saveBookmarkForKey:self.currentTextKey index:self.ttsIndex];
    }
    self.ttsSessionId++;
    self.ttsActive = NO;
    self.ttsPaused = NO;
    [self.ttsPlayer stop];
    self.ttsPlayer = nil;
    self.ttsChunks = nil;
    self.prefetchedData = nil;
    [self updateButtonStates];
}

- (void)startReadingCurrentPageFromBeginning:(BOOL)fromStart silentIfEmpty:(BOOL)silent {
    NSString *text = [self extractCurrentBookText];
    if (!text) {
        if (!silent) {
            [self showAlert:@"Khong doc duoc" message:@"Mo trang sach truoc.\nLuu y: PDF dang anh scan khong co lop chu."];
        }
        return;
    }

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
    self.currentTextKey = key;
    self.ttsChunks = chunks;
    self.ttsIndex = startIdx;
    self.prefetchedData = nil;
    self.ttsActive = YES;
    self.ttsPaused = NO;
    [self updateButtonStates];
    [self playNextHTTPChunk];
}

- (void)toggleRead {
    [self bumpAlpha];

    if (self.ttsActive) {
        if (self.ttsPaused) {
            // Check if user flipped to a different page while paused
            BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
            if (autoPage) {
                NSString *nowText = [self extractCurrentBookText];
                NSString *nowKey = textFingerprint(nowText);
                if (nowKey.length > 0 && ![nowKey isEqualToString:self.currentTextKey]) {
                    [self startReadingCurrentPageFromBeginning:YES silentIfEmpty:NO];
                    return;
                }
            }
            // Resume exact audio position (or re-fetch current chunk if player cleared)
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
            [self saveBookmarkForKey:self.currentTextKey index:self.ttsIndex];
            [self updateButtonStates];
        }
        return;
    }

    // Stopped/fresh start: always resume from saved bookmark if available (unless user explicitly resets)
    [self startReadingCurrentPageFromBeginning:NO silentIfEmpty:NO];
}

- (void)readLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    [self bumpAlpha];
    BOOL autoPage = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefAutoPage];
    NSString *modeLabel = autoPage
        ? @"Che do: Lat trang la doc [DANG BAT]"
        : @"Che do: Doc tiep tu diem dung [DANG BAT]";

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Doc sach (Vivibe)"
                                                                message:modeLabel
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    if (self.ttsActive) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Dung doc (luu diem dung)" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self stopTTSKeepBookmark:YES];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Doc lai tu dau trang nay" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self startReadingCurrentPageFromBeginning:YES silentIfEmpty:NO];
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
