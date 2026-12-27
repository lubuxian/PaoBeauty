#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import "PBUpdateChecker.h"

@interface PBAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSTextField *versionBadge;
@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSProgressIndicator *progressBar;
@property (nonatomic, strong) NSTextView *logView;
@property (nonatomic, strong) NSButton *primaryButton;
@property (nonatomic, strong) NSButton *checkButton;
@property (nonatomic, strong) NSButton *githubButton;
@property (nonatomic, strong) NSButton *restartFCPButton;

@property (nonatomic, copy) NSString *currentVersion;
@property (nonatomic, strong, nullable) PBReleaseInfo *latestRelease;
@property (nonatomic, assign) BOOL hasUpdate;
@property (nonatomic, assign) BOOL isUpdating;
@property (nonatomic, assign) BOOL updateSucceeded;
@end

@implementation PBAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    _currentVersion = PBCurrentBundleVersionString([NSBundle mainBundle]);
    [self buildWindow];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self checkForUpdates];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender;
    (void)flag;
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (!_isUpdating) {
        [self checkForUpdates];
    }
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 560, 410);
    NSWindowStyleMask style = NSWindowStyleMaskTitled |
                              NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable;
    _window = [[NSWindow alloc] initWithContentRect:frame
                                          styleMask:style
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"虚空光脸 · PaoBeauty 更新器";
    [_window center];

    NSView *content = _window.contentView;

    NSTextField *brand = [NSTextField labelWithString:@"虚空光脸 · Final Cut Pro 插件"];
    brand.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    brand.textColor = [NSColor tertiaryLabelColor];
    brand.frame = NSMakeRect(28, 370, 360, 18);
    [content addSubview:brand];

    NSTextField *title = [NSTextField labelWithString:@"PaoBeauty"];
    title.font = [NSFont systemFontOfSize:26 weight:NSFontWeightSemibold];
    title.frame = NSMakeRect(28, 332, 220, 34);
    [content addSubview:title];

    _versionBadge = [NSTextField labelWithString:[NSString stringWithFormat:@"当前版本 v%@", _currentVersion]];
    _versionBadge.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
    _versionBadge.textColor = [NSColor secondaryLabelColor];
    _versionBadge.alignment = NSTextAlignmentRight;
    _versionBadge.frame = NSMakeRect(340, 340, 192, 20);
    [content addSubview:_versionBadge];

    NSTextField *hint = [NSTextField labelWithString:@"使用路径：效果 → 虚空光脸 → PaoBeauty（关闭本窗口不影响插件运行）"];
    hint.font = [NSFont systemFontOfSize:12];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.frame = NSMakeRect(28, 306, 504, 18);
    [content addSubview:hint];

    NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(28, 294, 504, 1)];
    sep.boxType = NSBoxSeparator;
    [content addSubview:sep];

    _statusLabel = [NSTextField wrappingLabelWithString:@"正在连接 GitHub 检查最新版本…"];
    _statusLabel.font = [NSFont systemFontOfSize:14 weight:NSFontWeightMedium];
    _statusLabel.textColor = [NSColor labelColor];
    _statusLabel.frame = NSMakeRect(28, 258, 504, 28);
    [content addSubview:_statusLabel];

    _progressBar = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(28, 236, 504, 14)];
    _progressBar.minValue = 0.0;
    _progressBar.maxValue = 6.0;
    _progressBar.indeterminate = YES;
    _progressBar.hidden = YES;
    [content addSubview:_progressBar];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(28, 72, 504, 154)];
    scroll.borderType = NSBezelBorder;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;

    _logView = [[NSTextView alloc] initWithFrame:scroll.bounds];
    _logView.editable = NO;
    _logView.selectable = YES;
    _logView.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    _logView.textContainerInset = NSMakeSize(8, 8);
    _logView.backgroundColor = [NSColor textBackgroundColor];
    _logView.textColor = [NSColor labelColor];
    _logView.autoresizingMask = NSViewWidthSizable;
    scroll.documentView = _logView;
    [content addSubview:scroll];

    _githubButton = [NSButton buttonWithTitle:@"GitHub 发布页"
                                       target:self
                                       action:@selector(openGitHubReleases)];
    _githubButton.bezelStyle = NSBezelStyleRounded;
    _githubButton.frame = NSMakeRect(28, 22, 118, 32);
    [content addSubview:_githubButton];

    _checkButton = [NSButton buttonWithTitle:@"重新检查"
                                      target:self
                                      action:@selector(checkForUpdates)];
    _checkButton.bezelStyle = NSBezelStyleRounded;
    _checkButton.frame = NSMakeRect(152, 22, 96, 32);
    [content addSubview:_checkButton];

    _restartFCPButton = [NSButton buttonWithTitle:@"重启 Final Cut Pro"
                                           target:self
                                           action:@selector(restartFinalCutPro)];
    _restartFCPButton.bezelStyle = NSBezelStyleRounded;
    _restartFCPButton.frame = NSMakeRect(256, 22, 140, 32);
    _restartFCPButton.hidden = YES;
    [content addSubview:_restartFCPButton];

    _primaryButton = [NSButton buttonWithTitle:@"一键更新"
                                        target:self
                                        action:@selector(startOneClickUpdate)];
    _primaryButton.bezelStyle = NSBezelStyleRounded;
    _primaryButton.keyEquivalent = @"\r";
    _primaryButton.enabled = NO;
    _primaryButton.frame = NSMakeRect(404, 22, 128, 32);
    [content addSubview:_primaryButton];
}

- (void)setLogText:(NSString *)text {
    _logView.string = text ?: @"";
    [_logView scrollToEndOfDocument:nil];
}

- (void)appendLogLine:(NSString *)line {
    if (line.length == 0) return;
    NSString *existing = _logView.string ?: @"";
    NSString *next = existing.length > 0 ? [existing stringByAppendingFormat:@"\n%@", line] : line;
    _logView.string = next;
    [_logView scrollToEndOfDocument:nil];
}

- (void)openGitHubReleases {
    NSURL *url = _latestRelease.htmlURL ?: [NSURL URLWithString:PBGitHubReleasesPageURL];
    [[NSWorkspace sharedWorkspace] openURL:url];
}

- (void)checkForUpdates {
    if (_isUpdating) return;
    _updateSucceeded = NO;
    _restartFCPButton.hidden = YES;
    _checkButton.enabled = NO;
    _primaryButton.enabled = NO;
    _statusLabel.textColor = [NSColor labelColor];
    _statusLabel.stringValue = @"正在连接 GitHub 检查最新版本…";
    _progressBar.hidden = NO;
    _progressBar.indeterminate = YES;
    [_progressBar startAnimation:nil];

    NSString *ver = _currentVersion;
    PBCheckLatestGitHubRelease(ver, ^(PBReleaseInfo * _Nullable info, BOOL hasUpdate, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_progressBar stopAnimation:nil];
            self->_progressBar.hidden = YES;
            self->_checkButton.enabled = YES;

            if (error || !info) {
                self->_statusLabel.textColor = [NSColor systemOrangeColor];
                self->_statusLabel.stringValue = [NSString stringWithFormat:@"检查更新失败：%@",
                                                  error.localizedDescription ?: @"无法连接 GitHub"];
                [self setLogText:@"请检查网络连接后点击“重新检查”，或点击“GitHub 发布页”手动查看。"];
                return;
            }

            self->_latestRelease = info;
            self->_hasUpdate = hasUpdate;
            if (hasUpdate) {
                self->_statusLabel.textColor = [NSColor systemBlueColor];
                self->_statusLabel.stringValue = [NSString stringWithFormat:@"发现新版本 v%@（当前 v%@），可点击一键更新！",
                                                  info.versionString, self->_currentVersion];
                self->_primaryButton.title = @"一键更新";
                self->_primaryButton.enabled = YES;
            } else {
                self->_statusLabel.textColor = [NSColor systemGreenColor];
                self->_statusLabel.stringValue = [NSString stringWithFormat:@"当前已是最新版本 v%@。",
                                                  self->_currentVersion];
                self->_primaryButton.title = @"重新安装当前版本";
                self->_primaryButton.enabled = YES;
            }

            NSString *notes = info.releaseNotes.length > 0 ? info.releaseNotes : @"（此版本未填写更新说明）";
            [self setLogText:[NSString stringWithFormat:@"%@\n\n%@", info.releaseTitle ?: info.tagName, notes]];
        });
    });
}

- (BOOL)hasCommandLineTools {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/xcode-select";
    task.arguments = @[@"-p"];
    task.standardOutput = [NSPipe pipe];
    task.standardError = [NSPipe pipe];
    @try {
        [task launch];
        [task waitUntilExit];
        return task.terminationStatus == 0;
    } @catch (NSException *exception) {
        (void)exception;
        return NO;
    }
}

- (void)startOneClickUpdate {
    if (_isUpdating || !_latestRelease || !_latestRelease.tarballURL) return;

    if (![self hasCommandLineTools]) {
        _statusLabel.textColor = [NSColor systemRedColor];
        _statusLabel.stringValue = @"未检测到 Xcode Command Line Tools，无法自动编译安装。";
        [self setLogText:@"请在终端运行以下命令安装编译工具后重试：\n\nxcode-select --install"];
        return;
    }

    _isUpdating = YES;
    _updateSucceeded = NO;
    _primaryButton.enabled = NO;
    _checkButton.enabled = NO;
    _restartFCPButton.hidden = YES;
    _statusLabel.textColor = [NSColor systemBlueColor];
    _statusLabel.stringValue = [NSString stringWithFormat:@"正在下载 v%@ 源码包…", _latestRelease.versionString];
    _progressBar.hidden = NO;
    _progressBar.indeterminate = YES;
    [_progressBar startAnimation:nil];
    [self setLogText:[NSString stringWithFormat:@"开始更新至 %@ …\n下载来源：%@",
                      _latestRelease.tagName, _latestRelease.tarballURL.absoluteString]];

    NSURL *tarURL = _latestRelease.tarballURL;
    NSString *targetVersion = _latestRelease.versionString;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:tarURL];
    [req setValue:[NSString stringWithFormat:@"PaoBeauty/%@", _currentVersion] forHTTPHeaderField:@"User-Agent"];

    NSURLSessionDownloadTask *dl = [[NSURLSession sharedSession]
        downloadTaskWithRequest:req
              completionHandler:^(NSURL * _Nullable location, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error || !location) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"下载失败：%@", error.localizedDescription ?: @"未知错误"]];
            });
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (http && (http.statusCode < 200 || http.statusCode >= 300)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"下载失败：HTTP %ld", (long)http.statusCode]];
            });
            return;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"PaoBeauty-Update-%@", [NSUUID UUID].UUIDString]];
        NSError *fsErr = nil;
        if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:&fsErr]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"创建临时目录失败：%@", fsErr.localizedDescription]];
            });
            return;
        }

        NSString *archivePath = [tmpDir stringByAppendingPathComponent:@"release.tar.gz"];
        if (![fm copyItemAtURL:location toURL:[NSURL fileURLWithPath:archivePath] error:&fsErr]) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"保存安装包失败：%@", fsErr.localizedDescription]];
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_statusLabel.stringValue = @"正在解压源码并执行本地编译安装…";
            [self appendLogLine:@"解压源码包…"];
        });

        [self extractAndRunBuildInDir:tmpDir archivePath:archivePath targetVersion:targetVersion];
    }];
    [dl resume];
}

- (void)extractAndRunBuildInDir:(NSString *)tmpDir
                    archivePath:(NSString *)archivePath
                  targetVersion:(NSString *)targetVersion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        // 1. Extract archive
        NSTask *tar = [[NSTask alloc] init];
        tar.launchPath = @"/usr/bin/tar";
        tar.arguments = @[@"-xzf", archivePath, @"-C", tmpDir];
        NSPipe *tarErr = [NSPipe pipe];
        tar.standardError = tarErr;
        @try {
            [tar launch];
            [tar waitUntilExit];
        } @catch (NSException *exception) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO version:targetVersion
                                      message:[NSString stringWithFormat:@"解压失败：%@", exception.reason]];
            });
            return;
        }
        if (tar.terminationStatus != 0) {
            NSData *errData = [tarErr.fileHandleForReading readDataToEndOfFile];
            NSString *errText = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"";
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self appendLogLine:errText];
                [self finishUpdateWithSuccess:NO version:targetVersion message:@"解压源码包失败。"];
            });
            return;
        }

        // 2. Locate extracted folder containing scripts/build_and_install.sh
        NSString *sourceRoot = nil;
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:tmpDir error:nil];
        for (NSString *name in items) {
            NSString *candidate = [tmpDir stringByAppendingPathComponent:name];
            NSString *script = [candidate stringByAppendingPathComponent:@"scripts/build_and_install.sh"];
            if ([fm fileExistsAtPath:script]) {
                sourceRoot = candidate;
                break;
            }
        }
        if (!sourceRoot) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO version:targetVersion
                                      message:@"源码包中未找到 scripts/build_and_install.sh。"];
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_progressBar.indeterminate = NO;
            self->_progressBar.doubleValue = 0.2;
            [self appendLogLine:@"开始执行 scripts/build_and_install.sh…"];
        });

        // 3. Execute build_and_install.sh and stream stdout/stderr
        NSTask *build = [[NSTask alloc] init];
        build.launchPath = @"/bin/bash";
        build.currentDirectoryPath = sourceRoot;
        build.arguments = @[[sourceRoot stringByAppendingPathComponent:@"scripts/build_and_install.sh"]];
        NSMutableDictionary *env = [NSProcessInfo processInfo].environment.mutableCopy;
        env[@"PATH"] = @"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
        build.environment = env;

        NSPipe *outPipe = [NSPipe pipe];
        build.standardOutput = outPipe;
        build.standardError = outPipe;

        NSFileHandle *readHandle = outPipe.fileHandleForReading;
        NSMutableString *buffer = [NSMutableString string];
        readHandle.readabilityHandler = ^(NSFileHandle *handle) {
            NSData *chunk = handle.availableData;
            if (chunk.length == 0) return;
            NSString *text = [[NSString alloc] initWithData:chunk encoding:NSUTF8StringEncoding];
            if (!text) return;
            @synchronized (buffer) {
                [buffer appendString:text];
                NSRange nl;
                while ((nl = [buffer rangeOfString:@"\n"]).location != NSNotFound) {
                    NSString *line = [buffer substringToIndex:nl.location];
                    [buffer deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self handleBuildOutputLine:line];
                    });
                }
            }
        };

        @try {
            [build launch];
            [build waitUntilExit];
        } @catch (NSException *exception) {
            readHandle.readabilityHandler = nil;
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self finishUpdateWithSuccess:NO version:targetVersion
                                      message:[NSString stringWithFormat:@"启动编译脚本失败：%@", exception.reason]];
            });
            return;
        }

        readHandle.readabilityHandler = nil;
        NSString *tail = nil;
        @synchronized (buffer) {
            if (buffer.length > 0) tail = [buffer copy];
        }
        int status = build.terminationStatus;
        [fm removeItemAtPath:tmpDir error:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (tail.length > 0) {
                [self appendLogLine:tail];
            }
            if (status == 0) {
                [self finishUpdateWithSuccess:YES
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"已成功更新至 v%@！请重启 Final Cut Pro 使新版本生效。", targetVersion]];
            } else {
                [self finishUpdateWithSuccess:NO
                                      version:targetVersion
                                      message:[NSString stringWithFormat:@"编译安装失败（退出码 %d），请查看上方日志。", status]];
            }
        });
    });
}

- (void)handleBuildOutputLine:(NSString *)line {
    [self appendLogLine:line];
    NSRange r = [line rangeOfString:@"=== ["];
    if (r.location != NSNotFound && line.length > r.location + 6) {
        unichar ch = [line characterAtIndex:r.location + 5];
        if (ch >= '0' && ch <= '6') {
            double step = (double)(ch - '0');
            _progressBar.indeterminate = NO;
            _progressBar.doubleValue = step;
            _statusLabel.stringValue = [NSString stringWithFormat:@"正在安装（步骤 %d / 6）…", (int)step];
        }
    }
}

- (void)finishUpdateWithSuccess:(BOOL)ok version:(NSString *)version message:(NSString *)message {
    _isUpdating = NO;
    [_progressBar stopAnimation:nil];
    _checkButton.enabled = YES;
    _primaryButton.enabled = YES;

    if (ok) {
        _updateSucceeded = YES;
        _hasUpdate = NO;
        _currentVersion = version;
        _versionBadge.stringValue = [NSString stringWithFormat:@"当前版本 v%@", _currentVersion];
        _progressBar.indeterminate = NO;
        _progressBar.doubleValue = 6.0;
        _statusLabel.textColor = [NSColor systemGreenColor];
        _statusLabel.stringValue = message;
        _primaryButton.title = @"重新安装当前版本";
        _restartFCPButton.hidden = NO;
    } else {
        _progressBar.hidden = YES;
        _statusLabel.textColor = [NSColor systemRedColor];
        _statusLabel.stringValue = message;
    }
}

- (void)restartFinalCutPro {
    NSURL *fcpURL = [NSURL fileURLWithPath:@"/Applications/Final Cut Pro.app"];
    NSArray<NSRunningApplication *> *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.FinalCut"];
    if (apps.count == 0) {
        [self launchFCPAtURL:fcpURL];
        return;
    }

    _restartFCPButton.enabled = NO;
    _statusLabel.textColor = [NSColor systemBlueColor];
    _statusLabel.stringValue = @"正在退出并重启 Final Cut Pro…";
    for (NSRunningApplication *app in apps) {
        [app terminate];
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL exited = NO;
        for (int i = 0; i < 40; i++) {
            NSArray *remaining = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.FinalCut"];
            if (remaining.count == 0) {
                exited = YES;
                break;
            }
            usleep(250000);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_restartFCPButton.enabled = YES;
            if (exited) {
                [self launchFCPAtURL:fcpURL];
            } else {
                self->_statusLabel.textColor = [NSColor systemOrangeColor];
                self->_statusLabel.stringValue = @"Final Cut Pro 仍在等待退出（如有未保存弹窗请先处理），完成后手动重新打开即可。";
            }
        });
    });
}

- (void)launchFCPAtURL:(NSURL *)fcpURL {
    NSWorkspaceOpenConfiguration *config = [NSWorkspaceOpenConfiguration configuration];
    config.activates = YES;
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:fcpURL
                                          configuration:config
                                      completionHandler:^(NSRunningApplication * _Nullable app, NSError * _Nullable error) {
        (void)app;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                self->_statusLabel.textColor = [NSColor systemOrangeColor];
                self->_statusLabel.stringValue = [NSString stringWithFormat:@"未能自动启动 Final Cut Pro：%@", error.localizedDescription];
            } else {
                self->_statusLabel.textColor = [NSColor systemGreenColor];
                self->_statusLabel.stringValue = @"Final Cut Pro 已重新启动！";
            }
        });
    }];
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
