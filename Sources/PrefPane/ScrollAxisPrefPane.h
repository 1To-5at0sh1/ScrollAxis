#import <Cocoa/Cocoa.h>
#import <PreferencePanes/PreferencePanes.h>

NS_ASSUME_NONNULL_BEGIN

/// Pure Objective-C + Classic AppKit `NSPreferencePane` principal class (Tuxera NTFS / MySQL architecture).
/// - Zero Swift runtime, zero SwiftUI (`NSHostingView`), zero Metal/RenderBox layers, zero Auto Layout constraints.
/// - Never overrides `-[NSView setFrameSize:]` so macOS 27 `ViewBridge` geometry fences pass 100% unmodified,
///   while protecting subview coordinates across transient `(0, 0)` sub-page transitions (e.g. returning from Override).
@interface ScrollAxisPrefPane : NSPreferencePane <NSTabViewDelegate, NSTextFieldDelegate>
@end

NS_ASSUME_NONNULL_END
