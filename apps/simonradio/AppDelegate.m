#import "AppDelegate.h"
#import "RadioViewController.h"
#import <AVFoundation/AVFoundation.h>

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
	AVAudioSession *session = [AVAudioSession sharedInstance];
	[session setCategory:AVAudioSessionCategoryPlayback error:nil];
	[session setActive:YES error:nil];
	[application beginReceivingRemoteControlEvents];

	self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
	RadioViewController *vc = [[RadioViewController alloc] init];
	UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
	nav.navigationBar.barTintColor = [UIColor colorWithRed:0.941 green:0.910 blue:0.847 alpha:1.0];
	nav.navigationBar.tintColor = [UIColor colorWithRed:0.475 green:0.310 blue:0.153 alpha:1.0];
	nav.navigationBar.titleTextAttributes = @{NSForegroundColorAttributeName: [UIColor colorWithRed:0.475 green:0.310 blue:0.153 alpha:1.0]};
	self.window.rootViewController = nav;
	[self.window makeKeyAndVisible];
	return YES;
}

@end
