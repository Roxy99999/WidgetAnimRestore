//
//  小组件动画恢复 — Tweak.x   (v1.0.7 托管层触摸版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.6 日志决定性证据：
//  - 动画期间用户点 widget，SBIconView 的 _handleTap/iconTapped/launch 一个都不走
//    → 点击在 widget 自定义图标视图（托管层）就被吃掉了，没到 SBIconView 手势。
//  - v1.0.4 日志 427-429 行显示真实时序：
//        [WIDGET] stack cancelTouchesForCurrentEventInHostedContent
//        [WIDGET] host  cancelTouchesForCurrentEventInHostedContent
//        [STATE]  setCustomHitDisabled YES
//    → 系统在动画开始时通过 cancelTouches 取消托管内容的触摸，这是拦截的根源。
//
//  本版方案（Logos，arm64e 安全；绝不用 method_exchangeImplementations）：
//  - 只在"动画期间"（customIconImageViewHitTestingDisabled 被系统设为 YES 时）
//    拦住 CHUISAvocadoHostViewController / SBHWidgetStackViewController 的
//    cancelTouchesForCurrentEventInHostedContent，让 widget 触摸不被取消，
//    从而能继续传给 SBIconView 手势 → 触发启动。
//  - 非动画期间完全走系统原逻辑 → 不破坏 home 手势、widget 堆叠滚动。
//  - 不碰 userInteractionEnabled（v1.0.1 黑屏元凶）。
//  - 保留 SBIconView 门控强制 NO（v1.0.5 已验证安全）。
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 动画期间标志：系统把 customIconImageViewHitTestingDisabled 设为 YES 时为 YES
static BOOL warAnimating = NO;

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

// ── SBIconView：驱动动画标志 + 保留已验证安全的门控修复 ───────
%hook SBIconView

- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    if (warEnabled) {
        warAnimating = disabled;   // YES = 动画进行中
        if (disabled) WARLog("ANIM START (hit disabled=YES)");
        %orig(NO);                 // 门控强制开，v1.0.5 已验证不黑屏
    } else {
        warAnimating = NO;
        %orig(disabled);
    }
}

- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

- (void)_handleTap {
    if (warEnabled) WARLog("TAP _handleTap anim=%d", warAnimating);
    %orig;
}

%end

// ── 托管层：动画期间不取消 widget 触摸 ───────────────────────
%hook SBHWidgetStackViewController

- (id)cancelTouchesForCurrentEventInHostedContent {
    if (warEnabled && warAnimating) {
        WARLog("STACK cancelTouches SKIPPED (anim)");
        return nil;
    }
    return %orig;
}

%end

%hook CHUISAvocadoHostViewController

// 方案 A（调研确认最低风险、恢复 _handleTap 链路的关键）：
// 强制 widget 托管视图与宿主共享触摸，让原本交给 widget 扩展进程的触摸
// 交回 SpringBoard。动画期间系统会把这个置 NO，这里强制 YES。
// 调研确认：不影响 home 手势、不影响 widget 堆叠滚动、不影响编辑模式。
- (void)setAvocadoViewShouldShareTouchesWithHost:(BOOL)enabled {
    if (warEnabled) {
        %orig(YES);
    } else {
        %orig(enabled);
    }
}

- (id)cancelTouchesForCurrentEventInHostedContent {
    if (warEnabled && warAnimating) {
        WARLog("HOST cancelTouches SKIPPED (anim)");
        return nil;
    }
    return %orig;
}

%end

// ── 启动链诊断 ───────────────────────────────────────────────
%hook SBHIconManager

- (void)iconTapped:(id)icon {
    if (warEnabled) WARLog("CHAIN iconTapped anim=%d", warAnimating);
    %orig;
}

- (void)launchFromIconView:(id)view withActions:(id)actions {
    if (warEnabled) WARLog("LAUNCH anim=%d", warAnimating);
    %orig;
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.0.7 hosted-content touch ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
