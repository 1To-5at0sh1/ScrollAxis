#import "ScrollAxisPrefPane.h"
#import <signal.h>

static NSString * const kSADaemonCommandNotification = @"org.scrollaxis.notification.daemonCommand";
static const CGFloat kSALauncherWidth = 668.0;
static const CGFloat kSALauncherHeight = 320.0;

@interface SALauncherCardView : NSView
@property (nonatomic, strong, nullable) NSImage *appIcon;
@end

@implementation SALauncherCardView

- (BOOL)isFlipped {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    NSRect cardRect = NSMakeRect(24.0, 24.0, MAX(360.0, self.bounds.size.width - 48.0), 210.0);
    NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:cardRect xRadius:12.0 yRadius:12.0];
    [[NSColor controlBackgroundColor] setFill];
    [cardPath fill];
    [[NSColor separatorColor] setStroke];
    cardPath.lineWidth = 1.0;
    [cardPath stroke];

    if (self.appIcon) {
        [self.appIcon drawInRect:NSMakeRect(46.0, 48.0, 52.0, 52.0)
                        fromRect:NSZeroRect
                       operation:NSCompositingOperationSourceOver
                        fraction:1.0
                  respectFlipped:YES
                           hints:nil];
    }

    NSDictionary *titleAttrs = @{
        NSFontAttributeName: [NSFont boldSystemFontOfSize:17.0],
        NSForegroundColorAttributeName: [NSColor labelColor]
    };
    [@"ScrollAxis  v1.0.0" drawAtPoint:NSMakePoint(112.0, 48.0) withAttributes:titleAttrs];

    NSDictionary *subAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5],
        NSForegroundColorAttributeName: [NSColor secondaryLabelColor]
    };
    [@"双轴滚轮与拇指侧滚轮控制台已在独立原生窗口中打开（与 Apple「密码」面板同款架构）。"
        drawInRect:NSMakeRect(112.0, 75.0, cardRect.size.width - 136.0, 24.0)
    withAttributes:subAttrs];

    [@"• 独立原生窗口零 ViewBridge 卡顿、零白屏、绝不挤压顶部菜单栏图标。\n• 可与「系统设置 › 隐私与安全性 › 系统与 App 保护覆盖」并排打开，一键完成授权。"
        drawInRect:NSMakeRect(48.0, 114.0, cardRect.size.width - 72.0, 48.0)
    withAttributes:subAttrs];
}

@end

@interface ScrollAxisPrefPane ()
@property (nonatomic, strong) NSView *stockMainView;
@property (nonatomic, strong) SALauncherCardView *cardView;
@property (nonatomic, strong) NSButton *openButton;
@end

@implementation ScrollAxisPrefPane

- (BOOL)isDaemonAliveFast {
    NSString *telPath = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/ScrollAxis/telemetry.json"];
    NSData *data = [NSData dataWithContentsOfFile:telPath];
    if (data.length == 0) { return NO; }
    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![dict isKindOfClass:[NSDictionary class]]) { return NO; }
    NSNumber *pidNum = dict[@"daemonPID"];
    if (![pidNum isKindOfClass:[NSNumber class]] || pidNum.intValue <= 0) { return NO; }
    return (kill((pid_t)pidNum.intValue, 0) == 0);
}

- (void)triggerNativeControlWindow {
    @try {
        if ([self isDaemonAliveFast]) {
            [[NSDistributedNotificationCenter defaultCenter] postNotificationName:kSADaemonCommandNotification
                                                                           object:nil
                                                                         userInfo:@{ @"command": @"showSettingsWindow" }
                                                               deliverImmediately:YES];
            return;
        }

        // Launch via `/usr/bin/open -a` so `launchd` assigns `org.scrollaxis.app` as its own TCC responsible identity!
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if ([[NSFileManager defaultManager] fileExistsAtPath:@"/Applications/ScrollAxis.app"]) {
                NSTask *task = [[NSTask alloc] init];
                task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
                task.arguments = @[@"-a", @"/Applications/ScrollAxis.app"];
                task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
                task.standardError = [NSFileHandle fileHandleWithNullDevice];
                [task launchAndReturnError:nil];
            }
        });
    } @catch (NSException *ex) {
        NSLog(@"[ScrollAxisPrefPane] triggerNativeControlWindow exception: %@", ex);
    }
}

- (NSView *)loadMainView {
    NSRect rect = NSMakeRect(0, 0, kSALauncherWidth, kSALauncherHeight);
    NSView *root = [[NSView alloc] initWithFrame:rect];

    SALauncherCardView *card = [[SALauncherCardView alloc] initWithFrame:rect];
    card.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    NSImage *icon = [self.bundle imageForResource:@"AppIcon"];
    if (icon) {
        icon = [icon copy];
        icon.size = NSMakeSize(52.0, 52.0);
    }
    card.appIcon = icon;

    NSButton *btn = [NSButton buttonWithTitle:@"打开 ScrollAxis 控制台窗口"
                                       target:self
                                       action:@selector(handleOpenButtonClicked:)];
    btn.bezelStyle = NSBezelStyleRounded;
    btn.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
    btn.frame = NSMakeRect(46.0, 178.0, 260.0, 32.0);
    [card addSubview:btn];

    [root addSubview:card];
    self.stockMainView = root;
    self.cardView = card;
    self.openButton = btn;

    NSWindow *prefWindow = [[NSWindow alloc] initWithContentRect:rect
                                                       styleMask:NSWindowStyleMaskTitled
                                                         backing:NSBackingStoreBuffered
                                                           defer:YES];
    [prefWindow setReleasedWhenClosed:NO];
    [prefWindow setContentSize:rect.size];
    [prefWindow setContentView:root];

    [self setInitialKeyView:btn];
    [self setFirstKeyView:btn];
    [self setLastKeyView:btn];

    @try {
        [self setValue:prefWindow forKey:@"_window"];
        [self assignMainView];
    } @catch (NSException *ex) {}
    if ([self mainView] != root) {
        [prefWindow setContentView:nil];
        [self setMainView:root];
    }

    [self mainViewDidLoad];
    return [self mainView];
}

- (void)willSelect {
    if (self.stockMainView && self.stockMainView.window == nil &&
        (self.stockMainView.frame.size.width < kSALauncherWidth || self.stockMainView.frame.size.height < kSALauncherHeight)) {
        [self.stockMainView setFrame:NSMakeRect(0, 0, kSALauncherWidth, kSALauncherHeight)];
        [self.cardView setFrame:NSMakeRect(0, 0, kSALauncherWidth, kSALauncherHeight)];
    }
    [super willSelect];
}

- (void)didSelect {
    [super didSelect];
    [self.cardView setNeedsDisplay:YES];
    [self triggerNativeControlWindow];
}

- (void)didUnselect {
    [super didUnselect];
    if (self.stockMainView && self.stockMainView.window == nil) {
        [self.stockMainView setFrame:NSMakeRect(0, 0, kSALauncherWidth, kSALauncherHeight)];
        [self.cardView setFrame:NSMakeRect(0, 0, kSALauncherWidth, kSALauncherHeight)];
    }
}

- (void)handleOpenButtonClicked:(id)sender {
    [self triggerNativeControlWindow];
}

@end
