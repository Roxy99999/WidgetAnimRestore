//
//  小组件动画恢复 — Tweak.x   (v1.1.0 启动链对齐版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.9 日志（war_diag(5)）决定性证据：
//  - 152 条 DISALLOW orig=(nil)、64 条 ALLOWTAP orig=1
//    → 系统点击闸门从来没拦过，"强制放行"是白改
//  - 16 次成功的 widget 启动全部是 AVOCADO requestLaunch → LAUNCH，
//    没有一次经过 iconTapped；而 8 次失败点击全是只有 TAP iconTapped、无 LAUNCH
//  - 普通图标(widget=0)则是 iconTapped → LAUNCH 同步紧随
//
//  根因：widget 与普通图标的启动链天生不同。
//    普通图标：iconTapped → launchFromIconView（同一条链）
//    widget：iconTapped 故意不启动，必须等 widget 托管层发 requestLaunch
//            → SBHIconManager avocadoHostViewController:requestsLaunchWithAction:
//            → launchFromIconView
//  返回桌面动画期间托管层触摸被取消，AVOCADO 链断开 → 只剩 iconTapped 空转。
//
//  本版方案：widget 的 iconTapped 之后，若系统没有触发 launch，主动补发一次。
//  因成功点击从不走 iconTapped（日志证明两者互斥），补发不会与正常启动重复；
//  再用 warLastLaunch 时间戳做二次去重，彻底防重复启动。
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;
static double warLastLaunch = 0;

// 缓存最近一次真实成功的 widget 启动参数（vc + action），作为补发兜底
static id warCachedAvocadoVC = nil;
static id warCachedLaunchAction = nil;

static void WARReloadPrefs(void) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDomain);
    CFPropertyListRef raw = CFPreferencesCopyAppValue(
        CFSTR("enabled"), (__bridge CFStringRef)kDomain);
    if (raw && CFGetTypeID(raw) == CFBooleanGetTypeID()) {
        warEnabled = CFBooleanGetValue((CFBooleanRef)raw);
    } else {
        warEnabled = YES;
    }
    if (raw) CFRelease(raw);
}

static int warLines = 0;
static double warT0 = 0;
static void WARLog(const char *fmt, ...) {
    if (warLines++ >= 600) return;
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "a");
    if (!f) return;
    double t = CFAbsoluteTimeGetCurrent() - warT0;
    fprintf(f, "[%8.3f] ", t);
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = @selector(customIconImageViewController);
    if (![view respondsToSelector:sel]) return NO;
    return ((id (*)(id, SEL))objc_msgSend)(view, sel) != nil;
}

// ── SBIconView：保留已验证安全的 hitTest 门控（让 widget 能收到 tap）───
%hook SBIconView

- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    if (warEnabled) {
        %orig(NO);
    } else {
        %orig(disabled);
    }
}

- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

%end

// ── SBHIconManager：对齐 widget 启动链 ─────────────────────────
%hook SBHIconManager

// 记录任何一次真实启动的时间，用于去重
- (void)launchFromIconView:(id)view withActions:(id)actions {
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    WARLog("LAUNCH widget=%d", WARIsWidgetView(view));
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    WARLog("AVOCADO requestLaunch");
    // 缓存真实成功的启动参数：补发时原样重放最可靠
    if (vc) warCachedAvocadoVC = vc;
    if (action) warCachedLaunchAction = action;
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);
    WARLog("TAP iconTapped widget=%d", widget);

    // 先执行系统原逻辑：普通图标在这里就会启动；widget 不会。
    %orig;

    if (warEnabled && widget) {
        double now = CFAbsoluteTimeGetCurrent();
        // 若系统刚刚已经启动过（本次点击走了 AVOCADO 链），不重复补发
        if (now - warLastLaunch > 0.25) {
            // 方案 1：用 launchActionsForIconView: 生成 actions（普通图标同款）
            id actions = ((id (*)(id, SEL, id))objc_msgSend)(
                self, @selector(launchActionsForIconView:), icon);
            if (actions) {
                WARLog("RELAUNCH via launchActions (gap=%.3f)", now - warLastLaunch);
                warLastLaunch = CFAbsoluteTimeGetCurrent();
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    self, @selector(launchFromIconView:withActions:), icon, actions);
            }
            // 方案 2：兜底，原样重放最近一次真实成功的 AVOCADO 启动
            else if (warCachedAvocadoVC && warCachedLaunchAction) {
                WARLog("RELAUNCH via cached AVOCADO (gap=%.3f)", now - warLastLaunch);
                warLastLaunch = CFAbsoluteTimeGetCurrent();
                ((void (*)(id, SEL, id, id))objc_msgSend)(
                    self, @selector(avocadoHostViewController:requestsLaunchWithAction:),
                    warCachedAvocadoVC, warCachedLaunchAction);
            } else {
                WARLog("RELAUNCH SKIP: no actions and no cache");
            }
        } else {
            WARLog("RELAUNCH SKIP: recent launch (gap=%.3f)", now - warLastLaunch);
        }
    }
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.1.0 launch-chain alignment ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
