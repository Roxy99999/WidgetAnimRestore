//
//  小组件动画恢复 — Tweak.x   (v1.1.1 移除崩溃源版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.1.0 真机反馈："快要成了，但动画中再点小组件会进安全模式"。
//  安全模式 = SpringBoard 崩溃。最可能元凶是 v1.1.0 的方案 2 兜底：
//  缓存 CHUISAvocadoRequestLaunchAction（一次性 BSAction）并原样重放。
//  返回动画期间 vc 状态已变，重放失效 action 会触发内部断言崩溃。
//
//  日志证据：16 次成功启动全部走方案 1（launchActionsForIconView →
//  launchFromIconView:withActions:），方案 2 只是兜底，从未被证明必要。
//  v1.1.1 直接删除方案 2，只保留方案 1 —— 保住"快要成了"的效果，
//  同时去掉最可疑的崩溃源。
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

// ── SBHIconManager：对齐 widget 启动链（只保留安全的方案 1）────
%hook SBHIconManager

- (void)launchFromIconView:(id)view withActions:(id)actions {
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    WARLog("LAUNCH widget=%d", WARIsWidgetView(view));
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    WARLog("AVOCADO requestLaunch");
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);
    WARLog("TAP iconTapped widget=%d", widget);

    // 先执行系统原逻辑：普通图标在这里就会启动；widget 不会。
    %orig;

    if (!warEnabled || !widget) return;

    double now = CFAbsoluteTimeGetCurrent();
    // 若系统刚刚已经启动过（本次点击走了 AVOCADO 链），不重复补发
    if (now - warLastLaunch <= 0.25) {
        WARLog("RELAUNCH SKIP: recent launch (gap=%.3f)", now - warLastLaunch);
        return;
    }

    // 只走方案 1：用 launchActionsForIconView: 生成 actions（普通图标同款）。
    // 已删除 v1.1.0 的方案 2（重放缓存 AVOCADO action），那是安全模式最可疑元凶。
    id actions = ((id (*)(id, SEL, id))objc_msgSend)(
        self, @selector(launchActionsForIconView:), icon);
    if (!actions) {
        WARLog("RELAUNCH SKIP: actions=nil");
        return;
    }

    WARLog("RELAUNCH via launchActions (gap=%.3f)", now - warLastLaunch);
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    ((void (*)(id, SEL, id, id))objc_msgSend)(
        self, @selector(launchFromIconView:withActions:), icon, actions);
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.1.1 safe relaunch (no cached action) ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
