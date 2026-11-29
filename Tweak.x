//
//  小组件动画恢复 — Tweak.x   (v1.0.6 精准诊断版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.5 现状：不进安全模式（Logos 正确），日志 30 次 LAUNCH triggered，
//  但"返回动画期间再点"仍不生效。缺时间戳/转场状态，无法区分
//  这 30 次里哪些是正常点击、哪些是动画期间那次点击，也就无法判断
//  断点是"点击没到"还是"launch 被系统吞掉"。
//
//  本版用 Logos（不用 method_exchangeImplementations，避免 arm64e PAC 安全模式），
//  在 tap → launch 链上打时间戳 + 转场状态 + widget 识别，一次钉死断点。
//  —— 保留 v1.0.5 的 hitTest 强制 NO（已验证不黑屏、不崩溃）。
//  —— 所有替换方法只记录、不改行为（除了既有 hitTest 门控）。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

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

// 带相对时间戳的日志；ctor 时清空，上限 500 行
static int warLines = 0;
static double warT0 = 0;
static void WARLog(const char *fmt, ...) {
    if (warLines++ >= 500) return;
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

// 运行时读 BOOL getter（objc_msgSend 不破坏 PAC，安全）
static BOOL WARBool(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

// 安全获取 SBHIconManager 单例（方法名不一致时返回 nil，不崩）
static id WARIconManager(void) {
    Class cls = %c(SBHIconManager);
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sel]) return nil;
    return ((id (*)(Class, SEL))objc_msgSend)(cls, sel);
}

// SpringBoard 是否处于转场中（两种状态都记）
static BOOL WARTransitioning(void) {
    id mgr = WARIconManager();
    BOOL a = WARBool(mgr, NSSelectorFromString(@"isTransitioning"));
    BOOL b = WARBool(mgr, NSSelectorFromString(@"isTransitioningHomeScreenState"));
    return a || b;
}

// SBIconView 是否为 widget（有自定义图标视图控制器）
static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = NSSelectorFromString(@"customIconImageViewController");
    if (![view respondsToSelector:sel]) return NO;
    id civ = ((id (*)(id, SEL))objc_msgSend)(view, sel);
    return civ != nil;
}

%hook SBIconView

// v1.0.5 的根因修复：动画期间系统把这道门控设 YES，强制保持 NO
- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    if (warEnabled) {
        if (disabled) {
            WARLog("GATE set YES (widget=%d trans=%d) -> forced NO",
                   WARIsWidgetView(self), WARTransitioning());
        }
        %orig(NO);
    } else {
        %orig(disabled);
    }
}

- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

// tap 入口：记录每次点击的时间与转场状态
- (void)_handleTap {
    if (warEnabled) {
        WARLog("TAP _handleTap widget=%d trans=%d",
               WARIsWidgetView(self), WARTransitioning());
    }
    %orig;
}

- (void)performTap {
    if (warEnabled) {
        WARLog("TAP performTap widget=%d trans=%d",
               WARIsWidgetView(self), WARTransitioning());
    }
    %orig;
}

%end

%hook SBHIconManager

- (void)iconTapped:(id)icon {
    if (warEnabled) {
        WARLog("CHAIN iconTapped widget=%d trans=%d",
               WARIsWidgetView(icon), WARTransitioning());
    }
    %orig;
}

// 启动决策：这一层是否被调用 = 点击有没有走到 launch
- (void)launchFromIconView:(id)view withActions:(id)actions {
    if (warEnabled) {
        WARLog("LAUNCH viewWidget=%d trans=%d",
               WARIsWidgetView(view), WARTransitioning());
    }
    %orig;
}

// 更下游的启动链，确认是否真的进入启动
- (void)iconModel:(id)m launchIcon:(id)i fromLocation:(id)l context:(id)c {
    if (warEnabled) {
        WARLog("DEEP launchIcon trans=%d", WARTransitioning());
    }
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
    WARLog("=== v1.0.6 trace: t=秒, trans=转场中, widget=是否小组件 ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
