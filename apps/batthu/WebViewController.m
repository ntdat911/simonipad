#import "WebViewController.h"

@interface WebViewController ()
@property (strong, nonatomic) UIWebView *webView;
@end

@implementation WebViewController

- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor colorWithRed:0.973 green:0.973 blue:0.941 alpha:1.0];

	UIWebView *wv = [[UIWebView alloc] initWithFrame:self.view.bounds];
	wv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	wv.backgroundColor = self.view.backgroundColor;
	wv.opaque = YES;
	wv.scrollView.bounces = NO;
	wv.scrollView.scrollEnabled = NO;
	self.webView = wv;
	[self.view addSubview:wv];

	NSString *htmlPath = [[NSBundle mainBundle] pathForResource:@"index" ofType:@"html" inDirectory:@"web"];
	if (htmlPath) {
		NSURL *fileURL = [NSURL fileURLWithPath:htmlPath];
		[wv loadRequest:[NSURLRequest requestWithURL:fileURL]];
	}
}

- (BOOL)prefersStatusBarHidden {
	return YES;
}

@end
