#import <Cocoa/Cocoa.h>
#import <PreferencePanes/PreferencePanes.h>

int main(int argc, const char * argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage: verify_pane <path-to-prefPane>\n");
            return 1;
        }
        [NSApplication sharedApplication];
        NSString *path = [NSString stringWithUTF8String:argv[1]];
        NSBundle *b = [NSBundle bundleWithPath:path];
        NSError *err = nil;
        if (![b loadAndReturnError:&err]) {
            fprintf(stderr, "Load failed: %s\n", err.localizedDescription.UTF8String);
            return 1;
        }
        Class cls = [b principalClass];
        if (![cls isSubclassOfClass:[NSPreferencePane class]]) {
            fprintf(stderr, "Invalid principalClass\n");
            return 1;
        }
        NSPreferencePane *pane = [[cls alloc] initWithBundle:b];
        NSView *v = [pane loadMainView];
        if (!v || ![v isMemberOfClass:[NSView class]]) {
            fprintf(stderr, "mainView must be stock NSView!\n");
            return 1;
        }
        for (int cycle = 0; cycle < 12; cycle++) {
            [pane willSelect];
            if (v.frame.size.width < 668.0 || v.frame.size.height < 320.0) {
                fprintf(stderr, "Cycle %d: detached frame stayed 0x0 on willSelect!\n", cycle);
                return 1;
            }
            NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, v.frame.size.width, v.frame.size.height)
                                                        styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskResizable)
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
            win.contentView = v;
            [v displayIfNeeded];
            [pane willUnselect];
            [v setFrameSize:NSMakeSize(0, 0)];
            win.contentView = nil;
            [pane didUnselect];
        }
        printf("    Verified lightweight System Settings launcher seat (668x320) across 12 unselect/reselect cycles!\n");
    }
    return 0;
}
