//
//  小组件动画恢复 — Tweak.x   (v1.0.5 根因修复版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  v1.0.4 日志锁定根因：
//  - 点 widget 后，系统把 SBIconView 的 customIconImageViewHitTestingDisabled
//    设为 YES，动画结束才恢复 NO；动画期间这道门控让 widget 收不到点击。
//  - 普通 App 图标没有 custom icon image view，不受这道门控影响，所以能连点。
//  - 日志同时证明：点击链 _handleTap → iconTapped → launchFromIconView →
//    iconModel:launchIcon 在门控放行时是完整走通的，手势门控系统本就放行。
//
//  修复：只把这道 widget 独有的门控强制保持 NO，其余一律不动。
//  - 不碰 userInteractionEnabled、不碰手势门控 → 避免 v1.0.1/1.0.2 的背景变黑
//  - 用 Logos %hook（不是 method_exchangeImplementations）
//    → 避免 v1.0.4 在 arm64e 上破坏 PAC 导致的安全模式
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#include <stdio.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

// 极简诊断日志：只记录启动是否触发，不刷屏
static void WARNote(const char *tag) {
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "a");
    if (f) { fprintf(f, "%s\n", tag); fclose(f); }
}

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

%hook SBIconView

// 根因门控：系统动画期间设为 YES，这里强制保持 NO
- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    if (warEnabled) {
        %orig(NO);
    } else {
        %orig(disabled);
    }
}

// getter 双保险：即便系统绕过 setter，读取时也是 NO
- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

%end

%hook SBHIconManager

// 诊断：确认每次点击是否真的触发了启动
- (void)launchFromIconView:(id)view withActions:(id)actions {
    if (warEnabled) WARNote("LAUNCH triggered");
    %orig;
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    WARNote("=== v1.0.5 hitTest fix (Logos) ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
