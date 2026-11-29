//
//  小组件动画恢复 — Tweak.x   (v1.1.9  发布干净版)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  功能：让桌面小组件像普通 App 图标一样可以随时连续开关，
//        返回主屏幕转场期间也能立刻再次点击重新打开 App。
//
//  实现要点：
//    - 点 widget 后若系统未启动，延迟 30ms 补发无参 requestLaunch
//      （系统自己生成新 action，不重放一次性 BSAction，避免安全模式）
//    - 递增令牌 + 0.3s 冷却，防止连击重复补发导致黑底/快照错乱
//    - 负一屏（Today View）完全隔离，走系统原生逻辑
//    - 主开关关闭时完全走系统原逻辑
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;
static BOOL warPendingTap = NO;
static double warLastRelaunch = 0;        // 上次"主动补发"时间（冷却用）
static unsigned long warLaunchToken = 0;  // 补发令牌：每次补发 +1，废弃排队中的旧 block
static __weak id warCachedHostVC = nil;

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

static BOOL WARIsWidgetView(id view) {
    if (!view) return NO;
    SEL sel = @selector(customIconImageViewController);
    if (![view respondsToSelector:sel]) return NO;
    return ((id (*)(id, SEL))objc_msgSend)(view, sel) != nil;
}

// 判断被点击的 SBIconView 是否位于负一屏（Today View）。
// 真机 SpringBoard 二进制确认存在 SBHTodayViewController；沿响应链
// UIView → superview → 宿主 VC 上行，遇到 Today 控制器即为负一屏。
static BOOL WARIsTodayViewIcon(id iconView) {
    if (!iconView) return NO;

    static Class sTodayClasses[2];
    static unsigned long sTodayCount = 0;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const char *names[] = { "SBHTodayViewController", "SBTodayViewController" };
        for (unsigned long i = 0; i < 2; i++) {
            Class c = objc_getClass(names[i]);
            if (c) sTodayClasses[sTodayCount++] = c;
        }
    });
    if (sTodayCount == 0) return NO;

    id resp = iconView;
    for (int hop = 0; resp && hop < 32; hop++) {
        for (unsigned long i = 0; i < sTodayCount; i++) {
            if ([resp isKindOfClass:sTodayClasses[i]]) return YES;
        }
        if (![resp respondsToSelector:@selector(nextResponder)]) break;
        id next = ((id (*)(id, SEL))objc_msgSend)(resp, @selector(nextResponder));
        if (next == resp) break;
        resp = next;
    }
    return NO;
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

// ── SBHIconManager：走 AVOCADO 链补发（无参 requestLaunch）────
%hook SBHIconManager

- (void)launchFromIconView:(id)view withActions:(id)actions {
    warPendingTap = NO;
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    // 弱引用缓存 host VC：补发时用同一个 VC 的无参 requestLaunch。
    // 不缓存 action（一次性 BSAction，重放会崩）。
    if (vc) warCachedHostVC = vc;
    warPendingTap = NO;
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);

    // 先执行系统原逻辑：普通图标在这里就启动；widget 不启动。
    %orig;

    if (!warEnabled || !widget) return;

    // 负一屏完全隔离，不补发、走系统原生行为。
    if (WARIsTodayViewIcon(icon)) return;

    warPendingTap = YES;
    unsigned long token = warLaunchToken;  // 捕获本次点击时的令牌

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (!warEnabled || !warPendingTap) return;

        // 期间已发生过补发 → 本 block 是连击产生的冗余补发，丢弃。
        if (token != warLaunchToken) {
            warPendingTap = NO;
            return;
        }

        // 兜底冷却：0.3s 内已经补发过就不再补发。
        double now = CFAbsoluteTimeGetCurrent();
        if (warLastRelaunch > 0 && now - warLastRelaunch < 0.30) {
            warPendingTap = NO;
            return;
        }

        warPendingTap = NO;

        id vc = warCachedHostVC;
        if (!vc) return;
        if (![vc respondsToSelector:@selector(requestLaunch)]) return;

        // 先推进令牌，再发起补发：同一时刻排队的其它 block 会看到令牌已变而跳过。
        warLaunchToken++;
        warLastRelaunch = CFAbsoluteTimeGetCurrent();

        // 无参入口：系统自己生成新的 action，不重放失效 BSAction。
        ((void (*)(id, SEL))objc_msgSend)(vc, @selector(requestLaunch));
    });
}

%end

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
}
