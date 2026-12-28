// Plugs Shadow's screens into the LiveContainer engine as tabs.
// The host's classes are looked up at runtime, so nothing links against it.

@import UIKit;
@import ObjectiveC;
#import "ShadowAddOn.h"
#import <ShadowAddOn/ShadowAddOn-Swift.h>

@protocol ShadowHostTabs <NSObject>
+ (void)registerTabBarItem:(UIViewController *(^)(void))builder tag:(NSString *)tag
                tabBarText:(NSString *)text tabBarSystemImage:(NSString *)image;
+ (BOOL)selectTab:(NSString *)tag;
@end

@protocol ShadowHostUtils <NSObject>
+ (NSString *)appGroupID;
@end

@interface NSUserDefaults (ShadowHost)
+ (NSString *)lcAppUrlScheme;
@end

void ShadowSelectTab(NSString *tag) {
    Class<ShadowHostTabs> tabs = objc_getClass("LCUITweakHelper");
    [tabs selectTab:tag];
}

NSString *ShadowLibraryGroup(void) {
    Class<ShadowHostUtils> utils = objc_getClass("LCSharedUtils");
    NSString *group = [utils appGroupID];
    return [group isEqualToString:@"Unknown"] ? nil : group;
}

NSUserDefaults *ShadowLibraryDefaults(void) {
    NSString *group = ShadowLibraryGroup();
    return group ? [[NSUserDefaults alloc] initWithSuiteName:group] : nil;
}

__attribute__((constructor))
static void ShadowStart(void) {
    // Only the main copy manages apps.
    if (![[NSUserDefaults lcAppUrlScheme] isEqualToString:@"livecontainer"]) return;

    // Starting layout. Anything you change in Settings wins over these.
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"LCTabOrder": @[@"shadow", @"apps", @"setup", @"tweaks", @"settings"],
        @"LCHiddenTabs": @[@"tweaks"],
        @"LCStartupTab": @"shadow",
        @"LCAddOnEnabled.LCSourceManagerAddOn": @NO,
    }];

    Class<ShadowHostTabs> tabs = objc_getClass("LCUITweakHelper");
    [tabs registerTabBarItem:^{ return [ShadowScreens apps]; }
                         tag:@"shadow" tabBarText:@"Shadow" tabBarSystemImage:@"moon.fill"];
    [tabs registerTabBarItem:^{ return [ShadowScreens setup]; }
                         tag:@"setup" tabBarText:@"Setup" tabBarSystemImage:@"checklist"];
    [ShadowScreens launch];
}
