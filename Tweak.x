//
//  小组件动画恢复 — Tweak.x   (v1.1.8  负一屏隔离 / 延迟 30ms)
//  iOS 15.4.1 / Dopamine (rootless)
//
//  ── 版本演进与证据 ──────────────────────────────────────
//  v1.1.2/1.1.5：补发改走 AVOCADO 链的无参 requestLaunch（系统自己生成
//    新 action，不重放一次性 BSAction → 避开 v1.1.0 安全模式）。已真机成功。
//
//  v1.1.5 遗留两个视觉 bug（用户真机视频）：
//    bug1：触发效果后连续点按多次 → App 卡片浮起时背景变纯黑（正常应是模糊桌面）
//    bug2：负一屏打断动画 → 其他 widget 短暂变空白/粉色块，之后自动恢复
//    共同根因：iconTapped 每次点击都挂一个独立 60ms dispatch_after，
//    每个 block 只看全局 warPendingTap。点击间隔 >60ms（人手必然）时，
//    前一次 block 补发完把 warPendingTap 置 NO，后一次点击又置 YES →
//    同一次转场里 requestLaunch 被调用 N 次 → 启动动画反复触发 →
//    转场 snapshot 反复失效 → 黑底 / 其他 widget 快照错乱（转场结束后重绘恢复）。
//
//  v1.1.6 修复：递增令牌（warLaunchToken）
//    - 点击时捕获当前令牌到 block；补发后令牌 +1
//    - 排队中的旧 block 执行时令牌不匹配 → 直接丢弃
//    - 一次连击（无论次数/间隔）只有第一次补发生效
//    - 真实启动（launchFromIconView / avocado）不改令牌 →
//      "点开→上滑→再点"的正常打断不受影响
//    - 另加 0.3s 补发冷却兜底，覆盖令牌时序的边界情况
//
//  v1.1.7：补发等待窗口 60ms → 30ms（用户反馈 60ms 仍可感知延迟）。
//    这 60ms 是"等系统自己启动"的纯等待窗口（系统正常启动约 180ms），
//    不是状态判断；调小不改变令牌去重/冷却逻辑，只让补发提前。
//    保留最小异步窗口（30ms≈2帧），不做同步补发，避免与 %orig 系统链
//    在同一调用栈竞争而重新引入黑底。
//
//  v1.1.8：负一屏（Today View）完全隔离 —— 用户反馈负一屏用打断动画时
//    其他 widget 短暂变空白/粉色块（快照竞态，属 CHUIS 渲染层）。精细调
//    补发时机无法根除，改为负一屏不补发、完全走系统原逻辑；桌面（主屏）
//    补发链一丝不动，核心打断功能保持。判断用响应链检测 SBHTodayViewController
//    （真机 sbh.bin 确认存在），与转场状态无关，避免 v1.1.4 那种误判。
//
//  主开关关闭时完全走系统原逻辑。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdarg.h>

static NSString *const kDomain = @"com.roxy.widgetanimrestore";
static BOOL warEnabled = YES;
static double warLastLaunch = 0;          // 任意真实启动时间（含补发后系统回调）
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

// 判断被点击的 SBIconView 是否位于负一屏（Today View）。
// 真机 sbh.bin 确认存在 SBHTodayViewController（iOS 15 负一屏宿主控制器）；
// 沿响应链 UIView → superview → 宿主 VC 上行，遇到 Today 控制器即为负一屏。
// 该判断只看 view 归属，与转场状态无关，避免 v1.1.4 那种误判。
static BOOL WARIsTodayViewIcon(id iconView, BOOL *didCheck) {
    if (didCheck) *didCheck = NO;
    if (!iconView) return NO;

    // 候选类名：iOS 15.4.1 是 SBHTodayViewController，SBTodayViewController 作兼容兜底。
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
    if (didCheck) *didCheck = YES;
    if (sTodayCount == 0) return NO;

    // nextResponder：UIView → 父 view → 宿主 UIViewController → window → app。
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
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    // 注意：不动 warLaunchToken —— 真实启动不应让正在等待的补发 block 失效，
    // 否则"点开→上滑→再点"的正常打断会被吞掉。
    WARLog("LAUNCH widget=%d", WARIsWidgetView(view));
    %orig;
}

- (void)avocadoHostViewController:(id)vc requestsLaunchWithAction:(id)action {
    // 弱引用缓存 host VC：补发时用同一个 VC 的无参 requestLaunch。
    // 不缓存 action（一次性 BSAction，重放会崩）。
    if (vc) warCachedHostVC = vc;
    warLastLaunch = CFAbsoluteTimeGetCurrent();
    warPendingTap = NO;
    WARLog("AVOCADO requestLaunch vc=%s", vc ? class_getName([vc class]) : "nil");
    %orig;
}

- (void)iconTapped:(id)icon {
    BOOL widget = WARIsWidgetView(icon);
    WARLog("TAP iconTapped widget=%d", widget);

    // 先执行系统原逻辑：普通图标在这里就启动；widget 不启动。
    %orig;

    if (!warEnabled || !widget) return;

    // v1.1.8：负一屏（Today View）完全隔离，不补发、走系统原生行为。
    // 桌面 widget 不受影响，核心打断功能照常。
    BOOL didCheck = NO;
    BOOL today = WARIsTodayViewIcon(icon, &didCheck);
    WARLog("TAP today=%d checked=%d", today, didCheck);
    if (today) {
        WARLog("RELAUNCH SKIP: today view (native behavior)");
        return;
    }

    warPendingTap = YES;
    unsigned long token = warLaunchToken;  // 捕获本次点击时的令牌

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (!warEnabled || !warPendingTap) return;

        // 期间已发生过补发 → 本 block 是连击产生的冗余补发，丢弃。
        if (token != warLaunchToken) {
            WARLog("RELAUNCH SKIP: stale token (%lu != %lu)", token, warLaunchToken);
            warPendingTap = NO;
            return;
        }

        double now = CFAbsoluteTimeGetCurrent();
        // 兜底冷却：0.3s 内已经补发过就不再补发。
        if (warLastRelaunch > 0 && now - warLastRelaunch < 0.30) {
            WARLog("RELAUNCH SKIP: cooldown (gap=%.3f)", now - warLastRelaunch);
            warPendingTap = NO;
            return;
        }

        warPendingTap = NO;

        id vc = warCachedHostVC;
        if (!vc) {
            WARLog("RELAUNCH SKIP: hostVC=nil");
            return;
        }
        if (![vc respondsToSelector:@selector(requestLaunch)]) {
            WARLog("RELAUNCH SKIP: vc has no requestLaunch");
            return;
        }

        // 先推进令牌，再发起补发：同一时刻排队的其它 block 会看到令牌已变而跳过。
        warLaunchToken++;
        warLastRelaunch = CFAbsoluteTimeGetCurrent();
        warLastLaunch = warLastRelaunch;

        WARLog("RELAUNCH via requestLaunch token=%lu", warLaunchToken);
        // 无参入口：系统自己生成新的 action，不重放失效 BSAction。
        ((void (*)(id, SEL))objc_msgSend)(vc, @selector(requestLaunch));
    });
}

%end

%ctor {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (![bid isEqualToString:@"com.apple.springboard"]) return;

    warT0 = CFAbsoluteTimeGetCurrent();
    FILE *f = fopen("/var/jb/tmp/war_diag.txt", "w");
    if (f) fclose(f);
    warLines = 0;
    WARLog("=== v1.1.8 today-view isolated, delay 30ms ===");

    WARReloadPrefs();
    CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,
        (CFNotificationCallback)WARReloadPrefs,
        CFSTR("com.roxy.widgetanimrestore/prefschanged"),
        NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
