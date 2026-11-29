//
//  小组件动画恢复 — Tweak.x
//  目标：iOS 15.4.1 / Dopamine (rootless)
//  效果：从 App 上滑返回主屏幕的转场期间，桌面小组件也能立刻再次点击，
//        表现和普通 App 图标一样可以随时开关。
//
//  原理：widget 比普通 App 图标多一层「自定义图标视图控制器」（custom
//  icon image view controller）。转场期间 SpringBoard 会把这层 hitTest /
//  交互关掉，导致 widget 点不动；普通图标没有这层所以不受影响。
//  这里强制把 widget 那层的 hitTest 与交互始终打开，仅限 widget。
//

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;

static void WARReloadPrefs() {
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

// 判断一个 icon / iconView 是不是桌面小组件
static BOOL WARIsWidget(id obj) {
    if (!obj) return NO;
    Class widgetIcon = objc_getClass("SBWidgetIcon");
    if (widgetIcon && [obj isKindOfClass:widgetIcon]) return YES;
    Class iconViewCls = objc_getClass("SBIconView");
    if (iconViewCls && [obj isKindOfClass:iconViewCls]) {
        id icon = [obj valueForKey:@"icon"];
        if (widgetIcon && [icon isKindOfClass:widgetIcon]) return YES;
    }
    return NO;
}

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);

    %init;
}

// ---------- 1. widget 堆叠视图：hitTest / 交互始终开启 ----------
%hook SBHWidgetStackViewController

- (BOOL)isWidgetHitTestingDisabled {
    if (warEnabled) return NO;
    return %orig;
}

- (void)setWidgetHitTestingDisabled:(BOOL)disabled {
    %orig(warEnabled ? NO : disabled);
}

- (BOOL)isUserInteractionEnabled {
    if (warEnabled) return YES;
    return %orig;
}

- (void)setUserInteractionEnabled:(BOOL)enabled {
    %orig(warEnabled ? YES : enabled);
}

%end

// ---------- 2. Today View / 其他 surface 的 widget 包装视图 ----------
%hook SBHMultiplexingWrapperViewController

- (BOOL)isUserInteractionEnabled {
    if (warEnabled) return YES;
    return %orig;
}

- (void)setUserInteractionEnabled:(BOOL)enabled {
    %orig(warEnabled ? YES : enabled);
}

%end

// ---------- 3. SBIconView：只对 widget 打开自定义图标视图的 hitTest ----------
%hook SBIconView

- (BOOL)isCustomIconImageViewHitTestingDisabled {
    if (warEnabled && WARIsWidget(self)) return NO;
    return %orig;
}

- (void)setCustomIconImageViewHitTestingDisabled:(BOOL)disabled {
    %orig(warEnabled && WARIsWidget(self) ? NO : disabled);
}

- (BOOL)allowsPassthroughHitTesting {
    if (warEnabled && WARIsWidget(self)) return YES;
    return %orig;
}

%end

// ---------- 4. tap 决策层：只对 widget 放宽，避免转场期间被拒 ----------
%hook SBHIconManager

- (BOOL)iconShouldAllowTap:(id)icon {
    if (warEnabled && WARIsWidget(icon)) return YES;
    return %orig;
}

- (id)reasonToDisallowTapOnIconView:(id)view {
    if (warEnabled && WARIsWidget(view)) return nil;
    return %orig;
}

%end
