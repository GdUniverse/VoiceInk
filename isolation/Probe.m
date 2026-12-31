// 专用低版本测试宿主。只使用临时包内的测试配置和回环更新源，
// 通过 Sparkle 回调记录拒绝、正常退出及重启结果，不执行 VoiceInk 的业务代码。
#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

// 结果写在包外，确保替换过程中能够判断旧进程是否正常退出。
static void record(NSString *file, NSString *text) {
    NSString *root = [NSBundle.mainBundle objectForInfoDictionaryKey:@"ProbeDirectory"];
    NSError *error = nil;
    if (![text writeToFile:[root stringByAppendingPathComponent:file] atomically:YES
                  encoding:NSUTF8StringEncoding error:&error]) {
        NSLog(@"无法写入验收结果：%@", error);
        exit(1);
    }
}

@interface Probe : NSObject <NSApplicationDelegate, SPUUpdaterDelegate>
@property(nonatomic, strong) SPUStandardUpdaterController *controller;
@property(nonatomic, copy) NSString *scenario;
@property(nonatomic, copy) NSString *result;
@end

@implementation Probe
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSString *token = [NSBundle.mainBundle objectForInfoDictionaryKey:@"ProbeToken"];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([_scenario isEqualToString:@"tampered-feed"]) {
        [defaults setObject:token forKey:@"UpgradeProbeToken"];
        [defaults setBool:NO forKey:@"enableAnnouncements"];
        record(@"started", token);
    }
    if (![[defaults stringForKey:@"UpgradeProbeToken"] isEqualToString:token]) {
        NSLog(@"升级丢失合成偏好");
        exit(1);
    }
    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    if (![build hasPrefix:@"0.0."]) {
        record(@"relaunched", token);
        // 等外部观察者确认 Launch Services 已经完成启动，再请求正常退出。
        return;
    }

    _controller = [[SPUStandardUpdaterController alloc] initWithStartingUpdater:NO
        updaterDelegate:self userDriverDelegate:nil];
    SPUUpdater *updater = _controller.updater;
    NSError *error = nil;
    if (![updater startUpdater:&error] || !updater.automaticallyChecksForUpdates ||
        !updater.automaticallyDownloadsUpdates) {
        NSLog(@"无法启动自动更新：%@", error);
        exit(1);
    }
    [updater checkForUpdatesInBackground];
}

// 等待框架实际校验和准备安装完成，只有立即安装场景主动交还重启回调。
- (BOOL)updater:(SPUUpdater *)updater willInstallUpdateOnQuit:(SUAppcastItem *)item
        immediateInstallationBlock:(void (^)(void))install {
    if ([_scenario isEqualToString:@"restart"]) {
        _result = @"restart";
        install();
        return YES;
    }
    if (![_scenario isEqualToString:@"quit"]) {
        NSLog(@"错误地接受了未授权的更新");
        exit(1);
    }
    _result = @"quit";
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
    return NO;
}

- (void)updater:(SPUUpdater *)updater didFinishUpdateCycleForUpdateCheck:(SPUUpdateCheck)check
          error:(NSError *)error {
    if (!error && _result) return;
    // 明确要求签名校验失败，不能把下载故障、解析故障或无可用更新算作成功。
    for (NSError *cause = error; cause; cause = cause.userInfo[NSUnderlyingErrorKey]) {
        if ([cause.domain isEqualToString:SUSparkleErrorDomain] &&
            (cause.code == SUValidationError || cause.code == SUSignatureError)) {
            _result = @"rejected";
            [NSApp terminate:nil];
            return;
        }
    }
    NSLog(@"未观察到预期的安装或拒绝：%@", error);
    exit(1);
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    if (_result) record(@"result", _result);
}
@end

// 托管 Runner 上仅按临时安装路径识别应用，避免操作其他相同名称的进程。
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 3 && (!strcmp(argv[1], "status") || !strcmp(argv[1], "finish"))) {
            NSString *target = [NSString stringWithUTF8String:argv[2]].stringByResolvingSymlinksInPath;
            for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
                if (![app.bundleURL.path.stringByResolvingSymlinksInPath isEqualToString:target]) continue;
                if (!app.finishedLaunching) {
                    puts("starting");
                    return 0;
                }
                if (!strcmp(argv[1], "finish") && ![app terminate]) return 1;
                puts("ready");
                return 0;
            }
            puts("absent");
            return 0;
        }
        [NSApplication sharedApplication];
        Probe *delegate = [[Probe alloc] init];
        if (argc == 2) delegate.scenario = [NSString stringWithUTF8String:argv[1]];
        NSApp.delegate = delegate;
        [NSApp run];
    }
    return 0;
}
