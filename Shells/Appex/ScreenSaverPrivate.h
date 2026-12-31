// Declares the ScreenSaver.framework classes that Apple exports but leaves out
// of the public headers. Only what we use; see ScreenSaver.tbd in the SDK.
#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@interface ScreenSaverExtension : NSObject
@end

@interface ScreenSaverViewController : NSViewController
@end

NS_ASSUME_NONNULL_END
