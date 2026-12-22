#import <Cocoa/Cocoa.h>

@interface PBAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSWindow *window;
@end

@implementation PBAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    NSRect frame = NSMakeRect(0, 0, 460, 240);
    NSWindowStyleMask style = NSWindowStyleMaskTitled |
                              NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable;
    _window = [[NSWindow alloc] initWithContentRect:frame
                                          styleMask:style
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"虚空光脸 · PaoBeauty";
    [_window center];

    NSView *content = _window.contentView;

    NSTextField *brand = [NSTextField labelWithString:@"虚空光脸"];
    brand.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    brand.textColor = [NSColor tertiaryLabelColor];
    brand.frame = NSMakeRect(32, 194, 396, 18);
    [content addSubview:brand];

    NSTextField *title = [NSTextField labelWithString:@"PaoBeauty"];
    title.font = [NSFont systemFontOfSize:24 weight:NSFontWeightSemibold];
    title.frame = NSMakeRect(32, 160, 396, 32);
    [content addSubview:title];

    NSTextField *subtitle = [NSTextField wrappingLabelWithString:
        @"Apple Silicon 原生 FxPlug 4 人像精修插件（MIT 开源）。\n"
        @"请在 Final Cut Pro 中打开：\n"
        @"效果 → 虚空光脸 → PaoBeauty\n\n"
        @"关闭本窗口不会影响插件运行。"];
    subtitle.font = [NSFont systemFontOfSize:13];
    subtitle.textColor = [NSColor secondaryLabelColor];
    subtitle.frame = NSMakeRect(32, 66, 396, 86);
    [content addSubview:subtitle];

    NSButton *quitButton = [NSButton buttonWithTitle:@"确定"
                                              target:NSApp
                                              action:@selector(terminate:)];
    quitButton.bezelStyle = NSBezelStyleRounded;
    quitButton.keyEquivalent = @"\r";
    quitButton.frame = NSMakeRect(332, 22, 96, 30);
    [content addSubview:quitButton];

    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        PBAppDelegate *delegate = [[PBAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
