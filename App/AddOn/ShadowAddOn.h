#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Switches to one of the host's tabs: shadow, apps (the Library), setup, settings.
void ShadowSelectTab(NSString *tag);

/// Settings the Library shares between its parts.
NSUserDefaults *_Nullable ShadowLibraryDefaults(void);
NSString *_Nullable ShadowLibraryGroup(void);

NS_ASSUME_NONNULL_END
