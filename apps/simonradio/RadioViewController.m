#import "RadioViewController.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>

static NSString *const kFavoritesKey = @"simonradio_favorites_v1";
static NSString *const kWorkerURLKey = @"simonradio_worker_url_v1";

@interface RadioViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (strong, nonatomic) UISegmentedControl *tabs;
@property (strong, nonatomic) UISearchBar *searchBar;
@property (strong, nonatomic) UITableView *tableView;
@property (strong, nonatomic) UIView *playerBar;
@property (strong, nonatomic) UILabel *titleLabel;
@property (strong, nonatomic) UILabel *statusLabel;
@property (strong, nonatomic) UIButton *playBtn;
@property (strong, nonatomic) UIButton *favBtn;
@property (strong, nonatomic) UIButton *sleepBtn;

@property (strong, nonatomic) NSArray *presets;
@property (strong, nonatomic) NSArray *vnStations;
@property (strong, nonatomic) NSArray *searchStations;
@property (strong, nonatomic) NSMutableArray *favorites;
@property (strong, nonatomic) NSArray *activeList;

@property (strong, nonatomic) AVPlayer *player;
@property (strong, nonatomic) AVPlayerItem *observedItem;
@property (strong, nonatomic) NSDictionary *currentStation;
@property (assign, nonatomic) NSInteger currentIndex;
@property (assign, nonatomic) BOOL isPlaying;

@property (strong, nonatomic) NSTimer *sleepTimer;
@property (assign, nonatomic) NSInteger sleepSecondsLeft;
@end

@implementation RadioViewController

- (void)dealloc {
	[self stopObservingItem];
	[self.sleepTimer invalidate];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.title = @"SimonRadio";
	self.edgesForExtendedLayout = UIRectEdgeNone;
	self.view.backgroundColor = [UIColor colorWithRed:0.973 green:0.973 blue:0.941 alpha:1.0];
	self.currentIndex = -1;

	self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Worker" style:UIBarButtonItemStylePlain target:self action:@selector(onConfigWorker)];
	self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(onAddCustomURL)];

	[self loadPresetsAndFavorites];
	[self buildUI];
	[self setupRemoteCommands];
	[self setupAudioNotifications];

	self.activeList = self.presets;
	[self.tableView reloadData];
}

- (void)loadPresetsAndFavorites {
	self.presets = @[
		@{@"name": @"Groove Salad — Chill / Ambient", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/groovesalad-128-mp3"},
		@{@"name": @"Fluid — Lofi / Instrumental Hip-Hop", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/fluid-128-mp3"},
		@{@"name": @"Lush — Chill Vocals", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/lush-128-mp3"},
		@{@"name": @"Drone Zone — Ngủ ngon / Thư giãn", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/dronezone-128-mp3"},
		@{@"name": @"Beat Blender — Deep House / Chill", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/beatblender-128-mp3"},
		@{@"name": @"Illinois Street Lounge — Jazz / Lounge", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/illstreet-128-mp3"},
		@{@"name": @"Folk Forward — Acoustic / Indie", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/folkfwd-128-mp3"},
		@{@"name": @"Deep Space One — Tập trung học/làm", @"tag": @"SomaFM • MP3 128k (HTTP)", @"url": @"http://ice1.somafm.com/deepspaceone-128-mp3"},
		@{@"name": @"VOV1 — Đài Tiếng nói Việt Nam", @"tag": @"Việt Nam • HLS AAC", @"url": @"https://str.vov.gov.vn/vovlive/vov1vov5Vietnamese.sdp_aac/playlist.m3u8"},
		@{@"name": @"VOV Giao Thông Hà Nội", @"tag": @"Việt Nam • HLS", @"url": @"https://play.vovgiaothong.vn/live/gthn/playlist.m3u8"}
	];
	self.vnStations = @[];
	self.searchStations = @[];

	NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kFavoritesKey];
	self.favorites = saved ? [saved mutableCopy] : [NSMutableArray array];
}

- (void)saveFavorites {
	[[NSUserDefaults standardUserDefaults] setObject:self.favorites forKey:kFavoritesKey];
	[[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)buildUI {
	UIColor *wood = [UIColor colorWithRed:0.475 green:0.310 blue:0.153 alpha:1.0];
	UIColor *barBg = [UIColor colorWithRed:0.941 green:0.910 blue:0.847 alpha:1.0];
	UIColor *redAccent = [UIColor colorWithRed:0.812 green:0.239 blue:0.239 alpha:1.0];

	self.tabs = [[UISegmentedControl alloc] initWithItems:@[@"Gợi ý", @"Việt Nam", @"Tìm kiếm", @"Yêu thích"]];
	self.tabs.selectedSegmentIndex = 0;
	self.tabs.tintColor = wood;
	[self.tabs addTarget:self action:@selector(onTabChanged:) forControlEvents:UIControlEventValueChanged];
	[self.view addSubview:self.tabs];

	self.searchBar = [[UISearchBar alloc] init];
	self.searchBar.placeholder = @"Tìm bài hát, đài radio, hoặc dán link YouTube...";
	self.searchBar.scopeButtonTitles = @[@"Bài hát (MP3)", @"YouTube", @"Radio"];
	self.searchBar.showsScopeBar = YES;
	self.searchBar.selectedScopeButtonIndex = 0;
	self.searchBar.delegate = self;
	self.searchBar.hidden = YES;
	self.searchBar.barTintColor = barBg;
	self.searchBar.tintColor = wood;
	[self.view addSubview:self.searchBar];

	self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
	self.tableView.dataSource = self;
	self.tableView.delegate = self;
	self.tableView.backgroundColor = self.view.backgroundColor;
	self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
	[self.view addSubview:self.tableView];

	self.playerBar = [[UIView alloc] init];
	self.playerBar.backgroundColor = barBg;
	self.playerBar.layer.borderColor = [UIColor colorWithRed:0.863 green:0.847 blue:0.820 alpha:1.0].CGColor;
	self.playerBar.layer.borderWidth = 1.0;
	[self.view addSubview:self.playerBar];

	self.titleLabel = [[UILabel alloc] init];
	self.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
	self.titleLabel.textColor = wood;
	self.titleLabel.text = @"Chọn 1 đài để bắt đầu nghe";
	[self.playerBar addSubview:self.titleLabel];

	self.statusLabel = [[UILabel alloc] init];
	self.statusLabel.font = [UIFont systemFontOfSize:12.0];
	self.statusLabel.textColor = [UIColor colorWithRed:0.55 green:0.48 blue:0.40 alpha:1.0];
	self.statusLabel.text = @"Tắt màn hình vẫn phát nền";
	[self.playerBar addSubview:self.statusLabel];

	UIButton *prevBtn = [self makeBtn:@"<<" bg:[UIColor whiteColor] fg:wood action:@selector(onPrev)];
	prevBtn.tag = 101;
	[self.playerBar addSubview:prevBtn];

	self.playBtn = [self makeBtn:@"Phát" bg:redAccent fg:[UIColor whiteColor] action:@selector(onPlayPause)];
	[self.playerBar addSubview:self.playBtn];

	UIButton *nextBtn = [self makeBtn:@">>" bg:[UIColor whiteColor] fg:wood action:@selector(onNext)];
	nextBtn.tag = 102;
	[self.playerBar addSubview:nextBtn];

	self.favBtn = [self makeBtn:@"☆ Lưu" bg:[UIColor whiteColor] fg:wood action:@selector(onToggleFav)];
	[self.playerBar addSubview:self.favBtn];

	self.sleepBtn = [self makeBtn:@"Hẹn giờ" bg:[UIColor whiteColor] fg:wood action:@selector(onSleepTimer)];
	[self.playerBar addSubview:self.sleepBtn];
}

- (UIButton *)makeBtn:(NSString *)title bg:(UIColor *)bg fg:(UIColor *)fg action:(SEL)sel {
	UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
	[b setTitle:title forState:UIControlStateNormal];
	[b setTitleColor:fg forState:UIControlStateNormal];
	b.backgroundColor = bg;
	b.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
	b.layer.cornerRadius = 10.0;
	b.layer.borderWidth = 1.0;
	b.layer.borderColor = [UIColor colorWithRed:0.84 green:0.81 blue:0.77 alpha:1.0].CGColor;
	[b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
	return b;
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	CGFloat w = self.view.bounds.size.width;
	CGFloat h = self.view.bounds.size.height;
	CGFloat pad = 10.0;

	self.tabs.frame = CGRectMake(pad, 8.0, w - pad * 2, 32.0);
	CGFloat yTop = 48.0;
	if (!self.searchBar.hidden) {
		self.searchBar.frame = CGRectMake(0, yTop, w, 88.0);
		yTop += 88.0;
	}

	CGFloat barH = 104.0;
	self.tableView.frame = CGRectMake(0, yTop, w, h - yTop - barH);
	self.playerBar.frame = CGRectMake(0, h - barH, w, barH);

	self.titleLabel.frame = CGRectMake(12.0, 8.0, w - 24.0, 20.0);
	self.statusLabel.frame = CGRectMake(12.0, 30.0, w - 24.0, 16.0);

	CGFloat btnY = 54.0;
	CGFloat btnH = 38.0;
	UIButton *prevBtn = (UIButton *)[self.playerBar viewWithTag:101];
	UIButton *nextBtn = (UIButton *)[self.playerBar viewWithTag:102];

	CGFloat x = 12.0;
	prevBtn.frame = CGRectMake(x, btnY, 46.0, btnH); x += 52.0;
	self.playBtn.frame = CGRectMake(x, btnY, 82.0, btnH); x += 88.0;
	nextBtn.frame = CGRectMake(x, btnY, 46.0, btnH);

	self.sleepBtn.frame = CGRectMake(w - 88.0, btnY, 76.0, btnH);
	self.favBtn.frame = CGRectMake(w - 166.0, btnY, 72.0, btnH);
}

#pragma mark - Tabs & API

- (void)onTabChanged:(UISegmentedControl *)seg {
	[self.searchBar resignFirstResponder];
	self.searchBar.hidden = (seg.selectedSegmentIndex != 2);
	[self.view setNeedsLayout];

	if (seg.selectedSegmentIndex == 0) {
		self.activeList = self.presets;
		[self.tableView reloadData];
	} else if (seg.selectedSegmentIndex == 1) {
		self.activeList = self.vnStations;
		[self.tableView reloadData];
		if (self.vnStations.count == 0) {
			[self fetchStationsFromURL:@"http://de1.api.radio-browser.info/json/stations/bycountrycodeexact/VN?limit=40&order=clickcount&reverse=true&hidebroken=true" forVN:YES];
		}
	} else if (seg.selectedSegmentIndex == 2) {
		self.activeList = self.searchStations;
		[self.tableView reloadData];
		[self.searchBar becomeFirstResponder];
	} else {
		self.activeList = self.favorites;
		[self.tableView reloadData];
	}
}

- (NSString *)workerBaseURL {
	NSString *def = @"http://simonradio-proxy.simon-x-smg.workers.dev";
	NSString *u = [[NSUserDefaults standardUserDefaults] stringForKey:kWorkerURLKey];
	if (!u || u.length == 0) return def;
	u = [u stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	while ([u hasSuffix:@"/"]) u = [u substringToIndex:u.length - 1];
	if (u.length == 0) return def;
	// iOS 8.4 lacks modern Cloudflare TLS ciphers; force plain HTTP on workers.dev
	if ([u hasPrefix:@"https://"] && [u rangeOfString:@".workers.dev"].location != NSNotFound) {
		u = [@"http://" stringByAppendingString:[u substringFromIndex:8]];
	}
	return u;
}

- (NSString *)playableURLStringForRaw:(NSString *)raw {
	if (!raw || raw.length == 0) return raw;
	if ([raw hasPrefix:@"https://"]) {
		NSString *base = [self workerBaseURL];
		if (base.length >= 8) {
			NSString *ext = ([raw.lowercaseString rangeOfString:@".m3u8"].location != NSNotFound) ? @"m3u8" : @"mp3";
			NSString *enc = [raw stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
			enc = [enc stringByReplacingOccurrencesOfString:@"&" withString:@"%26"];
			enc = [enc stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
			return [NSString stringWithFormat:@"%@/proxy/stream.%@?url=%@", base, ext, enc];
		}
	}
	return raw;
}

- (void)onConfigWorker {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Cloudflare Worker URL" message:@"Nhập URL Worker 24/7 (vd: https://simonradio-proxy.xxx.workers.dev)" preferredStyle:UIAlertControllerStyleAlert];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
		tf.placeholder = @"https://simonradio-proxy....workers.dev";
		tf.text = [self workerBaseURL];
		tf.keyboardType = UIKeyboardTypeURL;
	}];
	[ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
		NSString *val = [ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		[[NSUserDefaults standardUserDefaults] setObject:val forKey:kWorkerURLKey];
		[[NSUserDefaults standardUserDefaults] synchronize];
		self.statusLabel.text = val.length ? @"Đã lưu Worker URL" : @"Đã xóa Worker URL";
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)searchBar:(UISearchBar *)searchBar selectedScopeButtonIndexDidChange:(NSInteger)selectedScope {
	if (searchBar.text.length > 0) [self searchBarSearchButtonClicked:searchBar];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
	[searchBar resignFirstResponder];
	NSString *q = [searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (q.length == 0) return;
	NSInteger scope = searchBar.selectedScopeButtonIndex;

	if (scope == 2) {
		NSString *enc = [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]];
		NSString *url = [NSString stringWithFormat:@"http://de1.api.radio-browser.info/json/stations/byname/%@?limit=40&order=clickcount&reverse=true&hidebroken=true", enc];
		[self fetchStationsFromURL:url forVN:NO];
		return;
	}

	NSString *base = [self workerBaseURL];
	if (base.length < 8) {
		self.statusLabel.text = @"Chưa cài Worker URL (bấm nút Worker góc trái)";
		[self onConfigWorker];
		return;
	}
	NSString *src = (scope == 1) ? @"yt" : @"audius";
	NSString *encQ = [q stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
	NSString *url = [NSString stringWithFormat:@"%@/search?src=%@&q=%@", base, src, encQ];
	[self fetchWorkerSearchURL:url];
}

- (void)fetchWorkerSearchURL:(NSString *)urlStr {
	self.statusLabel.text = @"Đang tìm qua Worker...";
	NSURL *url = [NSURL URLWithString:urlStr];
	NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (err || !data) {
				self.statusLabel.text = @"Lỗi kết nối Worker (kiểm tra URL/SSL)";
				return;
			}
			id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
			if (![json isKindOfClass:[NSDictionary class]]) {
				self.statusLabel.text = @"Phản hồi Worker không hợp lệ";
				return;
			}
			NSArray *items = json[@"items"];
			self.searchStations = [items isKindOfClass:[NSArray class]] ? items : @[];
			if (self.tabs.selectedSegmentIndex == 2) self.activeList = self.searchStations;
			self.statusLabel.text = [NSString stringWithFormat:@"Tìm thấy %lu kết quả", (unsigned long)self.searchStations.count];
			[self.tableView reloadData];
		});
	}];
	[task resume];
}

- (void)fetchStationsFromURL:(NSString *)urlStr forVN:(BOOL)isVN {
	self.statusLabel.text = @"Đang tải danh sách đài...";
	NSURL *url = [NSURL URLWithString:urlStr];
	NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (err || !data) {
				self.statusLabel.text = @"Không tải được danh sách (kiểm tra Wi-Fi)";
				return;
			}
			id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
			if (![json isKindOfClass:[NSArray class]]) return;

			NSMutableArray *parsed = [NSMutableArray array];
			for (NSDictionary *item in (NSArray *)json) {
				NSString *u = item[@"url_resolved"];
				if (![u isKindOfClass:[NSString class]] || u.length == 0) u = item[@"url"];
				NSString *name = item[@"name"];
				if (![u isKindOfClass:[NSString class]] || ![name isKindOfClass:[NSString class]] || u.length < 8) continue;
				NSString *codec = [item[@"codec"] isKindOfClass:[NSString class]] ? item[@"codec"] : @"";
				NSString *country = [item[@"countrycode"] isKindOfClass:[NSString class]] ? item[@"countrycode"] : @"";
				NSString *tag = [NSString stringWithFormat:@"%@ • %@", country.length ? country : @"Radio", codec.length ? codec : @"Stream"];
				[parsed addObject:@{@"name": [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], @"tag": tag, @"url": u}];
			}
			if (isVN) {
				self.vnStations = parsed;
				if (self.tabs.selectedSegmentIndex == 1) self.activeList = self.vnStations;
			} else {
				self.searchStations = parsed;
				if (self.tabs.selectedSegmentIndex == 2) self.activeList = self.searchStations;
			}
			self.statusLabel.text = [NSString stringWithFormat:@"Đã tải %lu đài", (unsigned long)parsed.count];
			[self.tableView reloadData];
		});
	}];
	[task resume];
}

#pragma mark - TableView

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
	return self.activeList.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
	static NSString *cid = @"RadioCell";
	UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cid];
	if (!cell) {
		cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
		cell.backgroundColor = [UIColor clearColor];
		cell.textLabel.textColor = [UIColor colorWithRed:0.475 green:0.310 blue:0.153 alpha:1.0];
		cell.textLabel.font = [UIFont boldSystemFontOfSize:15.0];
		cell.detailTextLabel.textColor = [UIColor colorWithRed:0.55 green:0.48 blue:0.40 alpha:1.0];
	}
	NSDictionary *st = self.activeList[indexPath.row];
	BOOL active = self.currentStation && [self.currentStation[@"url"] isEqualToString:st[@"url"]];
	cell.textLabel.text = active ? [NSString stringWithFormat:@"▶ %@", st[@"name"]] : st[@"name"];
	cell.detailTextLabel.text = st[@"tag"];
	cell.accessoryType = [self isFavorite:st] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
	return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
	[tableView deselectRowAtIndexPath:indexPath animated:YES];
	self.currentIndex = indexPath.row;
	[self playStation:self.activeList[indexPath.row]];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
	return self.tabs.selectedSegmentIndex == 3;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
	if (editingStyle == UITableViewCellEditingStyleDelete && self.tabs.selectedSegmentIndex == 3) {
		[self.favorites removeObjectAtIndex:indexPath.row];
		[self saveFavorites];
		self.activeList = self.favorites;
		[tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
		[self updateFavButton];
	}
}

#pragma mark - Audio Playback & Background

- (void)stopObservingItem {
	if (self.observedItem) {
		@try {
			[self.observedItem removeObserver:self forKeyPath:@"status"];
		} @catch (NSException *e) {}
		self.observedItem = nil;
	}
}

- (void)playStation:(NSDictionary *)station {
	if (!station) return;
	NSString *playStr = [self playableURLStringForRaw:station[@"url"]];
	NSURL *url = [NSURL URLWithString:playStr];
	if (!url) {
		self.statusLabel.text = @"URL không hợp lệ";
		return;
	}

	AVAudioSession *session = [AVAudioSession sharedInstance];
	[session setCategory:AVAudioSessionCategoryPlayback error:nil];
	[session setActive:YES error:nil];

	[self stopObservingItem];
	self.currentStation = station;
	self.titleLabel.text = station[@"name"];
	self.statusLabel.text = @"Đang kết nối...";
	[self.playBtn setTitle:@"Tạm dừng" forState:UIControlStateNormal];

	AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
	self.observedItem = item;
	[item addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionNew context:nil];

	if (!self.player) {
		self.player = [AVPlayer playerWithPlayerItem:item];
	} else {
		[self.player replaceCurrentItemWithPlayerItem:item];
	}
	[self.player play];
	self.isPlaying = YES;

	[self updateFavButton];
	[self updateNowPlayingInfo];
	[self.tableView reloadData];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
	if (object == self.observedItem && [keyPath isEqualToString:@"status"]) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (self.observedItem.status == AVPlayerItemStatusReadyToPlay) {
				self.statusLabel.text = @"Đang phát (tắt màn hình chạy nền)";
				[self updateNowPlayingInfo];
			} else if (self.observedItem.status == AVPlayerItemStatusFailed) {
				NSError *err = self.observedItem.error;
				self.statusLabel.text = err ? [NSString stringWithFormat:@"Lỗi (%ld): %@", (long)err.code, err.localizedDescription] : @"Lỗi stream (không đọc được luồng)";
				self.isPlaying = NO;
				[self.playBtn setTitle:@"Phát" forState:UIControlStateNormal];
				[self updateNowPlayingInfo];
			}
		});
	}
}

- (void)onPlayPause {
	if (!self.currentStation) {
		if (self.activeList.count > 0) {
			self.currentIndex = 0;
			[self playStation:self.activeList[0]];
		}
		return;
	}
	if (self.isPlaying) {
		[self.player pause];
		self.isPlaying = NO;
		self.statusLabel.text = @"Đã tạm dừng";
		[self.playBtn setTitle:@"Phát" forState:UIControlStateNormal];
	} else {
		[[AVAudioSession sharedInstance] setActive:YES error:nil];
		[self.player play];
		self.isPlaying = YES;
		self.statusLabel.text = @"Đang phát (tắt màn hình chạy nền)";
		[self.playBtn setTitle:@"Tạm dừng" forState:UIControlStateNormal];
	}
	[self updateNowPlayingInfo];
}

- (void)onPrev {
	if (self.activeList.count == 0) return;
	NSInteger idx = (self.currentIndex <= 0) ? (NSInteger)self.activeList.count - 1 : self.currentIndex - 1;
	self.currentIndex = idx;
	[self playStation:self.activeList[idx]];
}

- (void)onNext {
	if (self.activeList.count == 0) return;
	NSInteger idx = (self.currentIndex + 1) % (NSInteger)self.activeList.count;
	self.currentIndex = idx;
	[self playStation:self.activeList[idx]];
}

- (void)updateNowPlayingInfo {
	if (!self.currentStation) return;
	NSDictionary *info = @{
		MPMediaItemPropertyTitle: self.currentStation[@"name"] ?: @"SimonRadio",
		MPMediaItemPropertyArtist: self.currentStation[@"tag"] ?: @"Radio trực tuyến",
		MPNowPlayingInfoPropertyPlaybackRate: @(self.isPlaying ? 1.0 : 0.0)
	};
	[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
}

- (void)setupRemoteCommands {
	MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
	__weak typeof(self) weakSelf = self;
	[rcc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		if (!weakSelf.isPlaying) [weakSelf onPlayPause];
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[rcc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		if (weakSelf.isPlaying) [weakSelf onPlayPause];
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[rcc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		[weakSelf onPlayPause];
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[rcc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		[weakSelf onNext];
		return MPRemoteCommandHandlerStatusSuccess;
	}];
	[rcc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
		[weakSelf onPrev];
		return MPRemoteCommandHandlerStatusSuccess;
	}];
}

- (void)setupAudioNotifications {
	NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
	[nc addObserver:self selector:@selector(onAudioInterruption:) name:AVAudioSessionInterruptionNotification object:nil];
	[nc addObserver:self selector:@selector(onAudioRouteChange:) name:AVAudioSessionRouteChangeNotification object:nil];
}

- (void)onAudioInterruption:(NSNotification *)note {
	NSInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] integerValue];
	if (type == AVAudioSessionInterruptionTypeBegan && self.isPlaying) {
		[self onPlayPause];
	} else if (type == AVAudioSessionInterruptionTypeEnded) {
		NSInteger opts = [note.userInfo[AVAudioSessionInterruptionOptionKey] integerValue];
		if ((opts & AVAudioSessionInterruptionOptionShouldResume) && !self.isPlaying && self.currentStation) {
			[self onPlayPause];
		}
	}
}

- (void)onAudioRouteChange:(NSNotification *)note {
	NSInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] integerValue];
	if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable && self.isPlaying) {
		dispatch_async(dispatch_get_main_queue(), ^{ [self onPlayPause]; });
	}
}

#pragma mark - Favorites, Custom URL & Sleep Timer

- (BOOL)isFavorite:(NSDictionary *)st {
	for (NSDictionary *f in self.favorites) {
		if ([f[@"url"] isEqualToString:st[@"url"]]) return YES;
	}
	return NO;
}

- (void)updateFavButton {
	BOOL fav = self.currentStation && [self isFavorite:self.currentStation];
	[self.favBtn setTitle:(fav ? @"★ Đã lưu" : @"☆ Lưu") forState:UIControlStateNormal];
}

- (void)onToggleFav {
	if (!self.currentStation) return;
	NSInteger found = -1;
	for (NSInteger i = 0; i < (NSInteger)self.favorites.count; i++) {
		if ([self.favorites[i][@"url"] isEqualToString:self.currentStation[@"url"]]) { found = i; break; }
	}
	if (found >= 0) {
		[self.favorites removeObjectAtIndex:found];
	} else {
		[self.favorites insertObject:self.currentStation atIndex:0];
	}
	[self saveFavorites];
	[self updateFavButton];
	if (self.tabs.selectedSegmentIndex == 3) self.activeList = self.favorites;
	[self.tableView reloadData];
}

- (void)onAddCustomURL {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Thêm link nhạc trực tuyến" message:@"Dán link .mp3, .aac hoặc .m3u8" preferredStyle:UIAlertControllerStyleAlert];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"Tên kênh (vd: Nhạc Chill)"; }];
	[ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
		tf.placeholder = @"http://... (.mp3 / .m3u8)";
		tf.keyboardType = UIKeyboardTypeURL;
	}];
	[ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Lưu & Phát" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
		NSString *name = [ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		NSString *url = [ac.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		if (url.length < 8) return;
		if (name.length == 0) name = @"Kênh tự thêm";
		NSDictionary *st = @{@"name": name, @"tag": @"Link tự thêm", @"url": url};
		[self.favorites insertObject:st atIndex:0];
		[self saveFavorites];
		self.tabs.selectedSegmentIndex = 3;
		[self onTabChanged:self.tabs];
		self.currentIndex = 0;
		[self playStation:st];
	}]];
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)onSleepTimer {
	UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Hẹn giờ tắt nhạc" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
	[ac addAction:[UIAlertAction actionWithTitle:@"Tắt hẹn giờ" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) { [self setSleepMinutes:0]; }]];
	[ac addAction:[UIAlertAction actionWithTitle:@"15 phút" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [self setSleepMinutes:15]; }]];
	[ac addAction:[UIAlertAction actionWithTitle:@"30 phút" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [self setSleepMinutes:30]; }]];
	[ac addAction:[UIAlertAction actionWithTitle:@"60 phút" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [self setSleepMinutes:60]; }]];
	[ac addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
	ac.popoverPresentationController.sourceView = self.sleepBtn;
	ac.popoverPresentationController.sourceRect = self.sleepBtn.bounds;
	[self presentViewController:ac animated:YES completion:nil];
}

- (void)setSleepMinutes:(NSInteger)mins {
	[self.sleepTimer invalidate];
	self.sleepTimer = nil;
	self.sleepSecondsLeft = mins * 60;
	if (mins <= 0) {
		[self.sleepBtn setTitle:@"Hẹn giờ" forState:UIControlStateNormal];
		return;
	}
	[self.sleepBtn setTitle:[NSString stringWithFormat:@"%ldp", (long)mins] forState:UIControlStateNormal];
	self.sleepTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(onSleepTick) userInfo:nil repeats:YES];
}

- (void)onSleepTick {
	self.sleepSecondsLeft--;
	if (self.sleepSecondsLeft <= 0) {
		[self.sleepTimer invalidate];
		self.sleepTimer = nil;
		[self.sleepBtn setTitle:@"Hẹn giờ" forState:UIControlStateNormal];
		if (self.isPlaying) [self onPlayPause];
		self.statusLabel.text = @"Đã tự tắt theo hẹn giờ";
		return;
	}
	NSInteger m = (self.sleepSecondsLeft + 59) / 60;
	[self.sleepBtn setTitle:[NSString stringWithFormat:@"%ldp", (long)m] forState:UIControlStateNormal];
}

@end
