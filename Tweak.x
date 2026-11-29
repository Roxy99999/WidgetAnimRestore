//
//  小组件动画恢复 — Tweak.x   (v1.0.9 转场检测修正版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.8 不生效根因（已从真实 SpringBoard 头文件确认）：
//  1. v1.0.6 的诊断用 [SBHIconManager sharedInstance] 拿单例，但 SBHIconManager
//     根本没有这个方法 → 返回 nil → isTransitioning 永远 NO
//     → 日志里 trans=0 全是假数据，方向被带偏到托管层触摸
//  2. v1.0.7/v1.0.8 的 warAnimating 绑在 customIconImageViewHitTestingDisabled 上，
//     该属性只在 widget 堆叠滚动时变化，与"上滑回桌面转场"无关
//     → 拦截代码在真正点击那一下从未触发 → 开关开/关完全没区别
//
//  本版修正：
//  - 从 SBHIconManager 的实例方法里直接保存 self，不再找不存在的单例
//  - 转场状态用真实实例读 isTransitioning / isTransitioningHomeScreenState
//  - 直接强制系统的点击闸门 iconShouldAllowTap=YES / reasonToDisallowTapOnIconView=nil
//    （两个方法均从真实头文件确认存在）
//  - 保留已验证安全的 hitTest 门控强制 NO
//  - 静默日志，万一仍不生效可一次定位真正断点
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 从 SBHIconManager 实例方法里保存的真实实例（不再用不存在的 sharedInstance）
static id warIconManager = nil;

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

static BOOL WARBool(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

static BOOL WARTransitioning(void) {
    if (!warIconManager) return NO;
    BOOL a = WARBool(warIconManager, NSSelectorFromString(@"isTransitioning"));
    BOOL b = WARBool(warIconManager, NSSelectorFromString(@"isTransitioningHomeScreenState"));
    return a || b;
}

static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = NSSelectorFromString(@"customIconImageViewController");
    if (![view respondsToSelector:sel]) return NO;
    return ((id (*)(id, SEL))objc_msgSend)(view, sel) != nil;
}

// ── SBIconView：保留已验证安全的 hitTest 门控 ─────────────────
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

// ── SBHIconManager：修正转场检测 + 强制打开点击闸门 ───────────
%hook SBHIconManager

- (void)iconTapped:(id)icon {
    warIconManager = self;   // 保存真实实例，供全局转场检测使用
    if (warEnabled) {
        WARLog("TAP iconTapped widget=%d trans=%d home=%d expand=%d collapse=%d",
               WARIsWidgetView(icon),
               WARBool(self, NSSelectorFromString(@"isTransitioning")),
               WARBool(self, NSSelectorFromString(@"isTransitioningHomeScreenState")),
               WARBool(self, NSSelectorFromString(@"isPerformingExpandTransition")),
               WARBool(self, NSSelectorFromString(@"isPerformingCancelledCollapseTransition")));
    }
    %orig;
}

// 闸门 1：系统决定是否允许点击 icon。强制 YES，让转场期间也能点。
- (BOOL)iconShouldAllowTap:(id)icon {
    if (warEnabled) {
        BOOL r = %orig;
        WARLog("ALLOWTAP widget=%d orig=%d -> YES", WARIsWidgetView(icon), r);
        return YES;
    }
    return %orig;
}

// 闸门 2：系统给出不允许点击的理由。强制 nil（=没有理由=允许）。
- (id)reasonToDisallowTapOnIconView:(id)view {
    if (warEnabled) {
        id r = %orig;
        WARLog("DISALLOW widget=%d orig=%s -> nil", WARIsWidgetView(view),
               r ? [[r description] UTF8String] : "(nil)");
        return nil;
    }
    return %orig;
}

- (void)launchFromIconView:(id)view withActions:(id)actions {
    if (warEnabled) WARLog("LAUNCH widget=%d trans=%d", WARIsWidgetView(view), WARTransitioning());
    %orig;
}

- (void)iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c {
    if (warEnabled) WARLog("DEEP launchIcon trans=%d", WARTransitioning());
    %orig;
}

// widget 托管层直接请求启动的入口，也记录一下
- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    if (warEnabled) WARLog("AVOCADO requestLaunch trans=%d", WARTransitioning());
    %orig;
}

%end

// ── 托管层：转场期间不取消 widget 触摸（用修正后的转场检测）───
%hook CHUISAvocadoHostViewController

- (void)setAvocadoViewShouldShareTouchesWithHost:(BOOL)enabled {
    if (warEnabled) {
        %orig(YES);
    } else {
        %orig(enabled);
    }
}

- (id)cancelTouchesForCurrentEventInHostedContent {
    if (warEnabled && WARTransitioning()) {
        WARLog("HOST cancelTouches SKIPPED (trans)");
        return nil;
    }
    return %orig;
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.0.9 fixed transition detection ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
