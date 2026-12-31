#import "SceneDelegate.h"
#import "PlasmaIosHost.h"
#import "PlasmaViewController.h"

@implementation SceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {
    (void)session;
    (void)connectionOptions;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    UIWindowScene *windowScene = (UIWindowScene *)scene;

    NSURL *dataDir = PlasmaIosDataDirectoryURL();
    NSURL *snapshotURL = [dataDir URLByAppendingPathComponent:@"session_hint.txt"];

    // Support `--demo` launch argument in Xcode schemes for instant offline demo preview.
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    if ([args containsObject:@"--demo"]) {
        NSString *demoHint = @"plasma_ios_v1\nhomeserver=https://matrix.org\ndemo=1\ndark=1\n";
        [demoHint writeToURL:snapshotURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }

    UIWindow *window = [[UIWindow alloc] initWithWindowScene:windowScene];
    window.rootViewController = [[PlasmaViewController alloc] initWithSnapshotURL:snapshotURL];
    [window makeKeyAndVisible];
    self.window = window;
}

- (void)sceneDidDisconnect:(UIScene *)scene {
    (void)scene;
    if ([self.window.rootViewController isKindOfClass:BloodViewController.class]) {
        [(BloodViewController *)self.window.rootViewController closeSession];
    }
}

@end
