#!/usr/bin/env python3
"""build 138 时间线稳定性回放（只读源码不变量 + 纯函数数值镜像，无需 Xcode）。

镜像并核对 HarnessMobile 内 build 138 的四组稳定性不变量：
1. 底部遮挡与 indicator：
   - ChatView 统一命名坐标空间 `hmChatRoot`（chatRootHeight / bottomColumnMinYInRoot / bottomColumnHeight），
     合成 `uikitBottomObstruction`（HMChatScrollPolicy.bottomObstruction，与 legacy bottomColumnGap 解耦）；
   - uikitMessagesArea 的列表配置 / 回底按钮使用 uikitBottomObstruction；48ms 防抖补滚与补滚条件；
   - `bottomObstruction` / `offsetAfterBottomInsetChange` / `bottomOffsetY` / `verticalScrollIndicatorInsets` 数值镜像；
   - `applyBottomObstructionImmediately` 顺序（layout → 写 inset/indicator → layout → 条件写 offset）与
     `shouldAdjustOffset` 门控；`pinBottomSynchronously` 不嵌套 layout、`layoutAndPinBottom` 单独存在；
     `viewDidLayoutSubviews` 异步重启 initial reveal 的 generation / pending 守卫与首次 reveal bounds 守卫。
2. 行观察：ChatTimelineRowContentView 去 `@ObservedObject store`（保留 `let store: Store`、
   `@ObservedObject disclosure`、`@EnvironmentObject settings`）；G1 `nonOfficialActivity` token 与官方行短路。
3. 高度缓存与守卫：HMChatRowHeightCacheEntry 字段、`shouldReuseCachedRowHeight` 数值镜像、
   各失效路径清缓存、epoch / disclosure publisher / onMeasuredSize / reusesPrefilledMeasurement 接线、
   `performIdleRepaint` 走 `shouldRunIdleRepaint` 数值镜像、`HMChatRowDiffToken.isEqual` self 短路。
4. 测试与文件约束：HMChatTimelinePolicyTests 新增 7 个方法且共 56 例、HarnessMobileTests 全目录共 338 个
   `func test`、全部改动 Swift 文件行数严格 < 1200。脚本不检查 docs / version / project.yml（文档尚未同步）。
"""
from __future__ import annotations

import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
HM = os.path.join(ROOT, "HarnessMobile")
TESTS = os.path.join(ROOT, "HarnessMobileTests")

MAX_SWIFT_LINES = 1200  # 严格小于 1200
CHECK_COUNT = 0


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def require_tokens(src: str, tokens: tuple[str, ...] | list[str], label: str) -> None:
    for token in tokens:
        require(token in src, f"{label} 缺少源码片段: {token!r}")


def forbid_tokens(src: str, tokens: tuple[str, ...] | list[str], label: str) -> None:
    for token in tokens:
        require(token not in src, f"{label} 不应包含源码片段: {token!r}")


def read_text(path: str) -> str:
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def strip_line_comments(src: str) -> str:
    """去掉 // 行注释（保留 :// URL），避免注释文字干扰负向断言。"""
    lines = []
    for line in src.splitlines():
        idx = 0
        while True:
            pos = line.find("//", idx)
            if pos < 0:
                break
            if pos > 0 and line[pos - 1] == ":":
                idx = pos + 2
                continue
            line = line[:pos]
            break
        lines.append(line)
    return "\n".join(lines)


def slice_between(src: str, start: str, end: str) -> str:
    i = src.index(start)
    j = src.index(end, i + len(start))
    return src[i:j]


def pass_check(label: str) -> None:
    global CHECK_COUNT
    CHECK_COUNT += 1
    print(f"PASS {CHECK_COUNT:02d} {label}")


# ---------- 纯函数数值镜像（对应 HMChatScrollPolicy，Foundation-only） ----------

BOTTOM_THRESHOLD = 25.0
ROW_HEIGHT_CACHE_MAX_ENTRIES = 240
ROW_HEIGHT_CACHE_PRUNE_TARGET = 180


def bottom_offset_y(content_height: float, bounds_height: float,
                    inset_bottom: float, inset_top: float) -> float:
    return max(-inset_top, content_height + inset_bottom - bounds_height)


def short_content_top_inset(content_height: float, bounds_height: float,
                            inset_bottom: float, base_top_inset: float,
                            pins_to_bottom: bool) -> float:
    if not pins_to_bottom:
        return base_top_inset
    return max(base_top_inset, bounds_height - inset_bottom - content_height)


def bottom_obstruction(root_height: float, column_min_y_in_root: float,
                       column_height: float, legacy_gap: float = 0.0) -> float:
    height_part = max(0.0, column_height)
    if not (root_height > 0.5 and column_min_y_in_root >= 0 and column_min_y_in_root < root_height):
        return max(height_part, max(0.0, legacy_gap))
    return max(root_height - column_min_y_in_root, height_part)


def offset_after_bottom_inset_change(old_offset_y: float, old_inset_bottom: float,
                                     new_inset_bottom: float, content_height: float,
                                     bounds_height: float, inset_top: float,
                                     is_following: bool) -> float:
    bottom_offset = bottom_offset_y(content_height, bounds_height, new_inset_bottom, inset_top)
    if not (bounds_height > 0):
        return bottom_offset
    if is_following:
        return bottom_offset
    distance_before = content_height + old_inset_bottom - (old_offset_y + bounds_height)
    if not (distance_before <= BOTTOM_THRESHOLD):
        return old_offset_y
    proposed = old_offset_y + (new_inset_bottom - old_inset_bottom)
    return min(max(proposed, -inset_top), bottom_offset)


def vertical_scroll_indicator_insets(base_top_inset: float, obstruction: float,
                                     bounds_height: float,
                                     min_track_length: float = 80.0) -> tuple[float, float]:
    top = max(0.0, base_top_inset)
    raw_bottom = max(0.0, obstruction)
    if not (bounds_height > 0):
        return (top, raw_bottom)
    max_bottom = max(0.0, bounds_height - top - min_track_length)
    return (top, min(raw_bottom, max_bottom))


def should_run_idle_repaint(is_user_scrolling_active: bool,
                            is_programmatic_scroll_animating: bool,
                            is_jumping: bool,
                            has_pending_prepend: bool = False) -> bool:
    return (not is_user_scrolling_active
            and not is_programmatic_scroll_animating
            and not is_jumping
            and not has_pending_prepend)


def should_reuse_cached_row_height(entry_width: float, offered_width: float,
                                   entry_epoch: str, current_epoch: str,
                                   token_matches: bool, top_gap_matches: bool) -> bool:
    if not (token_matches and top_gap_matches):
        return False
    if not (offered_width > 0 and abs(entry_width - offered_width) < 0.5):
        return False
    return entry_epoch == current_epoch


def main() -> None:
    chat_view = read_text(os.path.join(HM, "ChatView.swift"))
    uikit_view = read_text(os.path.join(HM, "ChatView+UIKitTimeline.swift"))
    row_view = read_text(os.path.join(HM, "ChatTimelineRowView.swift"))
    policy_src = read_text(os.path.join(HM, "HMChatTimelinePolicy.swift"))
    vc_src = read_text(os.path.join(HM, "HMChatListViewController.swift"))
    scroll_src = read_text(os.path.join(HM, "HMChatListViewController+ScrollEngine.swift"))
    cell_src = read_text(os.path.join(HM, "HMChatHostingCell.swift"))
    bridge_src = read_text(os.path.join(HM, "HMChatTimelineListBridge.swift"))
    tests_src = read_text(os.path.join(TESTS, "HMChatTimelinePolicyTests.swift"))

    # ================= 1. 底部遮挡 / indicator / inset-offset =================

    # 1.1 统一命名坐标空间与三个 @State 几何量
    require_tokens(chat_view, [
        ".coordinateSpace(name: \"hmChatRoot\")",
        "@State internal var chatRootHeight: CGFloat = 0",
        "@State internal var bottomColumnMinYInRoot: CGFloat = -1",
        "@State internal var bottomColumnHeight: CGFloat = 0",
        "$0.frame(in: .named(\"hmChatRoot\")).minY",
        "bottomColumnMinYInRoot = newMinY",
        "bottomColumnHeight = newHeight",
        "chatRootHeight = newHeight",
        ".ignoresSafeArea(.container, edges: .bottom)",
    ], "ChatView.swift hmChatRoot 几何")
    require(chat_view.index(".coordinateSpace(name: \"hmChatRoot\")")
            < chat_view.index(".ignoresSafeArea(.container, edges: .bottom)"),
            "hmChatRoot coordinateSpace 应挂在 ignoresSafeArea(.container, bottom) 同一根链上")
    pass_check("ChatView hmChatRoot coordinateSpace + rootHeight/minY/columnHeight geometry")

    # 1.2 uikitBottomObstruction 计算属性接 HMChatScrollPolicy.bottomObstruction
    uikit_obstruction_block = slice_between(
        chat_view, "internal var uikitBottomObstruction: CGFloat {", "/// 远程显式翻页")
    require_tokens(uikit_obstruction_block, [
        "HMChatScrollPolicy.bottomObstruction(",
        "rootHeight: chatRootHeight,",
        "columnMinYInRoot: bottomColumnMinYInRoot,",
        "columnHeight: bottomColumnHeight,",
        "legacyGap: bottomColumnGap",
    ], "ChatView.uikitBottomObstruction")
    pass_check("ChatView.uikitBottomObstruction delegates to bottomObstruction with legacyGap fallback")

    # 1.3 bottomObstruction 纯函数源码公式与 Foundation-only 约束
    require(policy_src.startswith("import Foundation\n"), "HMChatTimelinePolicy 应保持 Foundation-only")
    forbid_tokens(strip_line_comments(policy_src), ["import SwiftUI", "import UIKit", "import Combine"],
                  "HMChatTimelinePolicy Foundation-only")
    require_tokens(policy_src, ["static let bottomThreshold: CGFloat = 25"],
                   "HMChatTimelinePolicy.bottomThreshold")
    require_tokens(policy_src, [
        "static func bottomObstruction(rootHeight: CGFloat,",
        "columnMinYInRoot: CGFloat,",
        "columnHeight: CGFloat,",
        "legacyGap: CGFloat = 0",
        "let heightPart = max(0, columnHeight)",
        "guard rootHeight > 0.5, columnMinYInRoot >= 0, columnMinYInRoot < rootHeight else {",
        "return max(heightPart, max(0, legacyGap))",
        "return max(rootHeight - columnMinYInRoot, heightPart)",
    ], "HMChatScrollPolicy.bottomObstruction")
    pass_check("HMChatTimelinePolicy stays Foundation-only; bottomThreshold=25 and bottomObstruction formula")

    # 1.4 bottomObstruction 数值镜像：34pt 回归 / 列底高 34 / 乱序兜底 / root=0 兜底 / 边界输入
    fixed = bottom_obstruction(852, 754, 98, 64)
    require(fixed == 98 and fixed != 64, f"build 137 34pt 回归复现应得 98 而非 legacy 64，实际 {fixed}")
    last_message_bottom = 852 - fixed - 19
    require(last_message_bottom < 754 + 4, f"末条底 {last_message_bottom} 必须在列顶+4 之上")
    require(bottom_obstruction(852, 720, 98, 64) == 132, "列底高 34pt 机型遮挡应为 852-720=132")
    require(bottom_obstruction(852, 794, 98, 58) == 98, "几何回调乱序时列高 max 兜底应为 98")
    require(bottom_obstruction(0, -1, 98, 64) == 98, "rootHeight=0 未就绪时应回退 max(列高, legacy)=98")
    require(bottom_obstruction(852, -1, 0, 64) == 64, "minY 未就绪且列高 0 时应回退 legacyGap=64")
    require(bottom_obstruction(0, -1, 0, 0) == 0, "全 0 兜底应为 0")
    require(bottom_obstruction(-10, -5, -20, -1) == 0, "负输入应安全归 0")
    require(bottom_obstruction(0.5, 10, 98, 64) == 98, "rootHeight<=0.5 应走兜底 max(98,64)")
    require(bottom_obstruction(852, 852, 20, 64) == 64, "columnMinYInRoot>=rootHeight 越界应走兜底")
    require(bottom_obstruction(852, 700, 20, 10) == 152, "列高小于 root-minY 时应取 root-minY 较大者")
    pass_check(f"bottomObstruction numeric mirror (11 cases: 34pt regression fixed={fixed}, 132, out-of-order/fallback/bounds)")

    # 1.5 uikitMessagesArea 与配置使用 uikitBottomObstruction（不混 legacy bottomColumnGap）
    uikit_area = slice_between(uikit_view, "internal var uikitMessagesArea: some View {",
                               "private func makeUIKitListConfiguration")
    uikit_area_code = strip_line_comments(uikit_area)
    require_tokens(uikit_area_code, [
        ".ignoresSafeArea(.container, edges: .bottom)",
        ".padding(.bottom, uikitBottomObstruction + 12)",
    ], "uikitMessagesArea")
    forbid_tokens(uikit_area_code, ["bottomColumnGap"], "uikitMessagesArea 有效代码")
    uikit_config = slice_between(uikit_view, "private func makeUIKitListConfiguration",
                                 "private func makeUIKitLayoutEpoch")
    require_tokens(uikit_config, ["bottomObstruction: uikitBottomObstruction,"], "makeUIKitListConfiguration")
    forbid_tokens(strip_line_comments(uikit_config), ["bottomColumnGap"], "makeUIKitListConfiguration")
    # legacy SwiftUI 路径保持原 bottomColumnGap 语义未被改动
    legacy_timeline = read_text(os.path.join(HM, "ChatView+Timeline.swift"))
    require("bottomColumnGap" in legacy_timeline, "legacy 路径 bottomColumnGap 语义应保留")
    pass_check("uikitMessagesArea config + back-to-bottom use uikitBottomObstruction (no legacy bottomColumnGap)")

    # 1.6 48ms 防抖补滚与条件
    state_events = slice_between(uikit_view, "private func uikitTimelineStateEvents",
                                 "private var canRescrollUIKitForBottomObstruction")
    require(".onChange(of: uikitBottomObstruction)" in state_events,
            "uikitTimelineStateEvents 必须挂 onChange(of: uikitBottomObstruction)")
    rescroll_block = slice_between(uikit_view, ".onChange(of: uikitBottomObstruction)",
                                   "/// UIKit 列高补滚条件")
    require_tokens(rescroll_block, [
        "{ oldGap, newGap in",
        "guard canRescrollUIKitForBottomObstruction, abs(newGap - oldGap) > 0.5 else { return }",
        "bottomColumnRescrollToken &+= 1",
        "let token = bottomColumnRescrollToken",
        "Task { @MainActor in",
        "Task.sleep(for: .milliseconds(48))",
        "guard !Task.isCancelled, token == bottomColumnRescrollToken,",
        "canRescrollUIKitForBottomObstruction else { return }",
        "sendUIKitCommand(.scrollToBottom(animated: false))",
    ], "uikitBottomObstruction 48ms 补滚")
    require(rescroll_block.index("Task.sleep(for: .milliseconds(48))")
            < rescroll_block.index("sendUIKitCommand(.scrollToBottom(animated: false))"),
            "48ms 补滚必须在 sleep 之后发 scrollToBottom")
    can_rescroll = slice_between(uikit_view, "private var canRescrollUIKitForBottomObstruction",
                                 "private func uikitTimelineKeyboardEvents")
    require_tokens(can_rescroll, [
        "followBottom && !isJumpScrolling && !isKeyboardVisible && !isTimelineScrolling",
        "Date().timeIntervalSince(keyboardLastChangedAt) > 0.6",
    ], "canRescrollUIKitForBottomObstruction")
    pass_check("ChatView+UIKitTimeline 48ms onChange(uikitBottomObstruction) debounce rescroll (incl. !isTimelineScrolling)")

    # 1.7 offsetAfterBottomInsetChange 源码公式与数值镜像（三态）
    require_tokens(policy_src, [
        "static func offsetAfterBottomInsetChange(oldOffsetY: CGFloat,",
        "let bottomOffset = bottomOffsetY(contentHeight: contentHeight,",
        "guard boundsHeight > 0 else { return bottomOffset }",
        "if isFollowing { return bottomOffset }",
        "let distanceBefore = contentHeight + oldInsetBottom - (oldOffsetY + boundsHeight)",
        "guard distanceBefore <= bottomThreshold else { return oldOffsetY }",
        "let proposed = oldOffsetY + (newInsetBottom - oldInsetBottom)",
        "return min(max(proposed, -insetTop), bottomOffset)",
        "static func bottomOffsetY(contentHeight: CGFloat,",
        "max(-insetTop, contentHeight + insetBottom - boundsHeight)",
    ], "HMChatScrollPolicy.offsetAfterBottomInsetChange / bottomOffsetY")
    ch, bh, top = 2000.0, 852.0, 68.0
    old_in, new_in = 64.0, 98.0
    old_bot = bottom_offset_y(ch, bh, old_in, top)
    new_bot = bottom_offset_y(ch, bh, new_in, top)
    require(old_bot == 1212 and new_bot == 1246, (old_bot, new_bot))
    # following：无论原位置在哪都直接到新底
    for start_y in (old_bot, 300.0, -top):
        require(offset_after_bottom_inset_change(start_y, old_in, new_in, ch, bh, top, True) == new_bot,
                f"following 应从 {start_y} 贴到新底 {new_bot}")
    # 近底（≤25）非 following：补偿 Δ=34 并夹紧
    require(offset_after_bottom_inset_change(old_bot, old_in, new_in, ch, bh, top, False) == new_bot,
            "恰贴底非 following 补偿后仍贴新底")
    require(ch - new_bot == bh - new_in, "补偿后内容底必须落在新遮挡边界 boundsHeight - newInset")
    slightly_above = old_bot - 10
    require(offset_after_bottom_inset_change(slightly_above, old_in, new_in, ch, bh, top, False)
            == slightly_above + 34, "近底 10pt 应补偿 34pt 增量")
    exactly_25 = old_bot - 25
    require(offset_after_bottom_inset_change(exactly_25, old_in, new_in, ch, bh, top, False)
            == min(exactly_25 + 34, new_bot), "距底恰好 25pt（≤ bottomThreshold）属于近底")
    # 浏览中段（>25）不动
    for above in (25.01, 26.0, 400.0, 1500.0):
        browsing_y = old_bot - above
        require(offset_after_bottom_inset_change(browsing_y, old_in, new_in, ch, bh, top, False)
                == browsing_y, f"距底 {above}pt 浏览中段 offset 不应移动")
    # inset 缩小：近底补偿负增量并夹紧 -insetTop / bottomOffset；短内容不低于 -insetTop
    require(offset_after_bottom_inset_change(-top, 64, 200, 100, bh, top, True) == -top,
            "短内容 inset 增大 following 不低于 -insetTop")
    require(offset_after_bottom_inset_change(-top, 64, 200, 100, bh, top, False) == -top,
            "短内容 -insetTop 处非 following 补偿也被夹在 [-insetTop, bottomOffset]")
    old_bot_in98 = bottom_offset_y(ch, bh, 98, top)
    require(offset_after_bottom_inset_change(old_bot_in98 - 20, 98, 64, ch, bh, top, False)
            == (old_bot_in98 - 20) - 34, "近底 inset 减小时应向下补偿 -34")
    require(offset_after_bottom_inset_change(500, old_in, new_in, ch, 0, top, True)
            == bottom_offset_y(ch, 0, new_in, top),
            "boundsHeight=0 时返回 bottomOffset")
    pass_check("offsetAfterBottomInsetChange numeric mirror (following / near-bottom<=25 / browsing unchanged / clamps)")

    # 1.8 短内容 top inset + 底部 offset 边界不越过新遮挡线（对应新 XCTest 第 3 方法）
    require_tokens(policy_src, [
        "static func shortContentTopInset(contentHeight: CGFloat,",
        "guard pinsToBottom else { return baseTopInset }",
        "return max(baseTopInset, boundsHeight - insetBottom - contentHeight)",
    ], "shortContentTopInset")
    for inset_bottom in (64.0, 98.0, 132.0):
        for content_height in (0.0, 50.0, 300.0, 600.0, 640.0, 1000.0, 2000.0):
            t_in = short_content_top_inset(content_height, 800, inset_bottom, 68, True)
            off = bottom_offset_y(content_height, 800, inset_bottom, t_in)
            require(content_height - off <= 800 - inset_bottom + 0.5,
                    f"短内容底越过遮挡边界: C={content_height}, insetB={inset_bottom}")
    pass_check("shortContentTopInset + bottomOffsetY keep last message above boundsHeight-insetBottom")

    # 1.9 verticalScrollIndicatorInsets 源码与数值镜像（top=68 bottom=98；390/350→242）
    require_tokens(policy_src, [
        "static func verticalScrollIndicatorInsets(baseTopInset: CGFloat,",
        "minTrackLength: CGFloat = 80",
        "let top = max(0, baseTopInset)",
        "let rawBottom = max(0, obstruction)",
        "guard boundsHeight > 0 else { return (top, rawBottom) }",
        "let maxBottom = max(0, boundsHeight - top - minTrackLength)",
        "return (top, min(rawBottom, maxBottom))",
    ], "verticalScrollIndicatorInsets")
    require(vertical_scroll_indicator_insets(68, 98, 852) == (68.0, 98.0), "正常 indicator 应为 top=68 bottom=98")
    tight = vertical_scroll_indicator_insets(68, 350, 390, 80)
    require(tight == (68.0, 242.0), f"极端 bounds=390 obstruction=350 应得 bottom=242，实际 {tight}")
    require(390 - tight[0] - tight[1] >= 80.0 - 1e-9, "极端夹紧后轨道长度不得小于 minTrackLength=80")
    require(vertical_scroll_indicator_insets(-10, -20, 0) == (0.0, 0.0), "负输入且 bounds=0 应归 (0,0)")
    require(vertical_scroll_indicator_insets(68, 120, 0) == (68.0, 120.0), "bounds=0 未就绪返回非负原值")
    require(vertical_scroll_indicator_insets(68, 500, 200) == (68.0, 52.0), "极小 bounds 也不使 bottom 为负")
    pass_check("verticalScrollIndicatorInsets numeric mirror (top=68 bottom=98; tight 390/350 -> bottom=242)")

    # 1.10 applyBottomObstructionImmediately 顺序与 shouldAdjustOffset 门控
    apply_bot = slice_between(vc_src, "func applyBottomObstructionImmediately() {",
                              "/// 同步短内容顶部留白")
    require_tokens(apply_bot, [
        "let targetBottom = max(0, config.bottomObstruction)",
        "let targetIndicator = currentVerticalScrollIndicatorInsets(bottom: targetBottom)",
        "guard bottomChanged || indicatorChanged else { return }",
        "let shouldAdjustOffset = bottomChanged && boundsHeight > 0",
        "&& !isUserScrollingActive && !isJumpScrolling",
        "HMChatScrollPolicy.offsetAfterBottomInsetChange(",
        "isFollowing: policy.mode == .following",
        "CATransaction.setDisableActions(true)",
        "UIView.performWithoutAnimation {",
        "self.isUpdatingInsets = true",
        "self.collectionView.contentInset = UIEdgeInsets(",
        "bottom: targetBottom,",
        "self.collectionView.verticalScrollIndicatorInsets = targetIndicator",
        "self.collectionView.layoutIfNeeded()",
        "if let targetOffsetY {",
        "self.moveOffset(to: targetOffsetY)",
        "self.isUpdatingInsets = false",
    ], "applyBottomObstructionImmediately")
    i_first_layout = apply_bot.index("collectionView.layoutIfNeeded()")
    i_read_offset = apply_bot.index("let offsetBefore = collectionView.contentOffset.y")
    i_read_content = apply_bot.index("let contentHeight = collectionView.contentSize.height")
    i_write_inset = apply_bot.index("self.collectionView.contentInset = UIEdgeInsets(")
    i_write_ind = apply_bot.index("self.collectionView.verticalScrollIndicatorInsets = targetIndicator")
    i_second_layout = apply_bot.index("self.collectionView.layoutIfNeeded()", i_write_ind)
    i_move_offset = apply_bot.index("self.moveOffset(to: targetOffsetY)")
    require(i_first_layout < i_read_offset < i_write_inset < i_write_ind < i_second_layout < i_move_offset,
            "applyBottomObstructionImmediately 顺序必须为 layout → 读 offset/contentSize → 写 inset/indicator → layout → offset")
    require(i_first_layout < i_read_content, "读 contentSize 前必须先 flush layoutIfNeeded")
    require(apply_bot.index("let shouldAdjustOffset") < i_write_inset,
            "targetOffsetY 必须在写 inset 前基于 fresh 布局决策")
    forbid_tokens(apply_bot, ["pinBottomSynchronously()", "layoutAndPinBottom()"],
                  "applyBottomObstructionImmediately 不直接硬贴底")
    pass_check("applyBottomObstructionImmediately order layout->inset/indicator->layout->offset and shouldAdjustOffset")

    # 1.11 indicator 写入统一走 currentVerticalScrollIndicatorInsets（top=baseTopInset 而非 shortContentTopInset）
    cur_ind = slice_between(vc_src, "private func currentVerticalScrollIndicatorInsets(",
                            "func applyBottomObstructionImmediately()")
    require_tokens(cur_ind, [
        "baseTopInset: baseTopInset(),",
        "obstruction: bottom ?? collectionView.contentInset.bottom,",
        "boundsHeight: collectionView.bounds.height",
        "UIEdgeInsets(top: pair.top, left: 0, bottom: pair.bottom, right: 0)",
    ], "currentVerticalScrollIndicatorInsets")
    sync_short = slice_between(vc_src, "func syncShortContentTopInset() -> Bool {",
                               "func resetForSessionChange")
    require_tokens(sync_short, [
        "collectionView.verticalScrollIndicatorInsets = currentVerticalScrollIndicatorInsets()",
        "return true",
    ], "syncShortContentTopInset")
    reset_sess = slice_between(vc_src, "func resetForSessionChange(to newSessionKey: String) {",
                               "// MARK: - 高度自报告驱动局部失效")
    require("collectionView.verticalScrollIndicatorInsets = currentVerticalScrollIndicatorInsets()" in reset_sess,
            "resetForSessionChange 的 indicator 也应使用 currentVerticalScrollIndicatorInsets")
    forbid_tokens(vc_src, ["verticalScrollIndicatorInsets = collectionView.contentInset"],
                  "VC 不得再把 contentInset 整体赋给 indicator（top 会随短内容放大）")
    pass_check("indicator top=baseTopInset bottom=obstruction everywhere; legacy contentInset assignment removed")

    # 1.12 非布局入口 layoutAndPinBottom 单独存在；pinBottomSynchronously 不嵌套 layout
    pin_sync = slice_between(scroll_src, "func pinBottomSynchronously() {", "/// 非布局回调入口")
    require_tokens(pin_sync, [
        "guard isViewLoaded, collectionView.bounds.height > 0 else { return }",
        "moveOffset(to: bottomOffsetY())",
    ], "pinBottomSynchronously")
    forbid_tokens(pin_sync, ["layoutIfNeeded"], "pinBottomSynchronously 不得嵌套 layoutIfNeeded")
    layout_pin = slice_between(scroll_src, "func layoutAndPinBottom() {", "func makeScrollMetrics(")
    require_tokens(layout_pin, [
        "guard isViewLoaded, collectionView.bounds.height > 0 else { return }",
        "collectionView.layoutIfNeeded()",
        "moveOffset(to: bottomOffsetY())",
    ], "layoutAndPinBottom")
    require(layout_pin.index("collectionView.layoutIfNeeded()") < layout_pin.index("moveOffset(to: bottomOffsetY())"),
            "layoutAndPinBottom 必须先 layoutIfNeeded 再写 offset")
    ext_cmd = slice_between(scroll_src, "func executeExternalCommand(", "func startInitialBottomReveal()")
    require(".scrollToBottom(let animated):" in ext_cmd and "layoutAndPinBottom()" in ext_cmd,
            "外部 scrollToBottom 非动画分支应走 layoutAndPinBottom")
    require("self.layoutAndPinBottom()" in scroll_src, "animateToBottom completion 应走 layoutAndPinBottom")
    require("case .pinBottom:\n                pinBottomSynchronously()" in scroll_src,
            "滚动策略内部 pinBottom 命令仍走纯 offset 的 pinBottomSynchronously")
    pass_check("pinBottomSynchronously has no layoutIfNeeded; layoutAndPinBottom separate for external non-animated pin")

    # 1.13 applyConfigurationNow / update 链路调用 applyBottomObstructionImmediately 与非结构二次 layout
    update_fn = slice_between(vc_src, "func update(configuration: HMChatListConfiguration,",
                              "func configurationPrepends(")
    apply_now = slice_between(vc_src, "func applyConfigurationNow(", "func deduplicatedItems(")
    require("applyBottomObstructionImmediately()" in update_fn and "applyBottomObstructionImmediately()" in apply_now,
            "update 与 applyConfigurationNow 都应立即同步 bottom/indicator")
    require(update_fn.rindex("self.config = configuration") < update_fn.index("applyBottomObstructionImmediately()"),
            "同会话 update 应先更新 self.config 再同步 bottom inset")
    require("if syncShortContentTopInset() {\n                collectionView.layoutIfNeeded()" in apply_now,
            "非结构分支 shortContentTopInset 改动后必须二次 layout")
    pass_check("update / applyConfigurationNow call applyBottomObstructionImmediately + post-shortContent layout")

    # 1.14 viewDidLayoutSubviews 异步重启 reveal 的 generation/pending 守卫
    layout_sub = slice_between(vc_src, "override func viewDidLayoutSubviews() {", "func configureDataSource()")
    require_tokens(layout_sub, [
        "let boundsChanged = abs(collectionView.bounds.height - lastBoundsHeight) > 0.5",
        "super.viewDidLayoutSubviews()",
        "guard !isUpdatingInsets else { return }",
        "if boundsChanged, collectionView.bounds.height > 0, hasPendingInitialPin {",
        "let generation = sessionChangeGeneration",
        "DispatchQueue.main.async { [weak self] in",
        "guard let self, self.sessionChangeGeneration == generation,",
        "self.hasPendingInitialPin else { return }",
        "self.startInitialBottomReveal()",
    ], "viewDidLayoutSubviews 异步重启 initial reveal")
    require(layout_sub.index("let boundsChanged") < layout_sub.index("super.viewDidLayoutSubviews()")
            < layout_sub.index("DispatchQueue.main.async"),
            "boundsChanged 计算 → super 布局 → 异步重启 reveal 的顺序")
    require("pinBottomSynchronously()" in layout_sub and "layoutAndPinBottom()" not in layout_sub,
            "viewDidLayoutSubviews 内只能用无嵌套 layout 的 pinBottomSynchronously")
    pass_check("viewDidLayoutSubviews async reveal restart guarded by generation + hasPendingInitialPin")

    # 1.15 首次 reveal bounds 守卫与有限收敛
    reveal = slice_between(scroll_src, "func startInitialBottomReveal() {", "// MARK: - 轮次跳转")
    require_tokens(reveal, [
        "initialPinTask?.cancel()",
        "hasPendingInitialPin = true",
        "isInitialLanding = true",
        "guard policy.mode == .following else {",
        "guard isViewLoaded, collectionView.bounds.height > 0 else { return }",
        "let generation = sessionChangeGeneration",
        "collectionView.layoutIfNeeded()",
        "syncShortContentTopInset()",
        "pinBottomSynchronously()",
        "if currentBottomDistance() <= 1.5 {",
        "hasPendingInitialPin = false",
        "for _ in 0..<6",
        "guard self.sessionChangeGeneration == generation,",
        "try? await Task.sleep(for: .milliseconds(40))",
    ], "startInitialBottomReveal")
    i_keep_pending = reveal.index("hasPendingInitialPin = true")
    i_bounds_guard = reveal.index("guard isViewLoaded, collectionView.bounds.height > 0 else { return }")
    i_layout = reveal.index("collectionView.layoutIfNeeded()")
    require(i_keep_pending < i_bounds_guard < i_layout,
            "bounds=0 时必须在 layout/贴底前 return 并保留 hasPendingInitialPin=true 锁")
    pass_check("startInitialBottomReveal bounds>0 guard keeps pending/landing locks + generation 40ms convergence")

    # ================= 2. 行观察 =================

    # 2.1 ChatTimelineRowContentView 去 @ObservedObject store
    row_decl = slice_between(row_view, "struct ChatTimelineRowContentView<Store: ConversationStoreProtocol>: View {",
                             "var body: some View")
    require_tokens(row_decl, [
        "let store: Store",
        "@ObservedObject var disclosure: HMChatRowDisclosureStore",
        "@EnvironmentObject private var settings: AppSettings",
    ], "ChatTimelineRowContentView 声明区")
    forbid_tokens(row_decl, ["@ObservedObject var store"], "ChatTimelineRowContentView 声明区")
    forbid_tokens(row_view, ["@ObservedObject var store"], "ChatTimelineRowView.swift 全文")
    pass_check("ChatTimelineRowContentView uses plain let store; keeps @ObservedObject disclosure + settings")

    # 2.2 nonOfficialActivity token 字段、官方行短路与传入
    token_struct = slice_between(uikit_view, "struct HMChatUIKitRowToken", "struct HMChatUIKitBarToken")
    require("var nonOfficialActivity: ConversationActivityGroup?" in token_struct,
            "HMChatUIKitRowToken 必须包含 nonOfficialActivity: ConversationActivityGroup? 字段（参与 Equatable）")
    noa_block = slice_between(uikit_view, "let nonOfficialActivity: ConversationActivityGroup? = context == nil",
                              "diffKeys[.message(message.id)] = HMChatRowDiffToken(token)")
    require_tokens(noa_block, [
        "let nonOfficialActivity: ConversationActivityGroup? = context == nil",
        "? (store.conversationRow(for: message)?.messageActivity ?? store.activityGroup(for: message))",
        ": nil",
        "nonOfficialActivity: nonOfficialActivity",
        "HMChatUIKitRowToken(",
    ], "nonOfficialActivity 构造与注入 token")
    i_ctx_guard = noa_block.index("context == nil")
    i_activity_read = noa_block.index("store.activityGroup(for: message)")
    require(i_ctx_guard < i_activity_read, "官方行（context != nil）必须三元短路为 nil，不读 store.activityGroup")
    pass_check("G1 HMChatUIKitRowToken.nonOfficialActivity field, context==nil ternary short-circuit, token wiring")

    # 2.3 行构造仍传 store / disclosure / actions，不依赖 cell 级 store 订阅
    row_init = slice_between(uikit_view, "let row = ChatTimelineRowContentView(",
                             "return uikitColumn(row)")
    require_tokens(row_init, [
        "store: store,",
        "disclosure: uikitTimelineDisclosure,",
        "snapshot: plan.snapshot,",
        "rowIndex: plan.rowIndex,",
        "actions: HMChatRowActions(",
    ], "ChatTimelineRowContentView 调用点")
    pass_check("UIKit cell contentBuilder still passes store/disclosure/snapshot/rowIndex/actions")

    # ================= 3. 高度缓存 / 守卫 =================

    # 3.1 HMChatRowHeightCacheEntry 字段与 VC 缓存状态
    entry_struct = slice_between(vc_src, "struct HMChatRowHeightCacheEntry {", "}\n")
    for field in ("var width: CGFloat", "var size: CGSize", "var topGap: CGFloat",
                  "var layoutEpoch: String", "var diffToken: HMChatRowDiffToken?",
                  "var lastUsedAt: UInt64"):
        require(field in entry_struct, f"HMChatRowHeightCacheEntry 缺字段 {field}")
    require_tokens(vc_src, [
        "var rowHeightCache: [HMChatListItem: HMChatRowHeightCacheEntry] = [:]",
        "var rowHeightCacheClock: UInt64 = 0",
        "var resolvedHeightCacheEpoch = \"\"",
        "var heightCacheInvalidationCancellable: AnyCancellable?",
    ], "VC rowHeightCache 状态")
    pass_check("HMChatRowHeightCacheEntry has all 6 fields (width/size/topGap/layoutEpoch/diffToken/lastUsedAt)")

    # 3.2 shouldReuseCachedRowHeight 源码与数值镜像（命中/0.5 宽度差/epoch/token/topGap）
    require_tokens(policy_src, [
        "static let rowHeightCacheMaxEntries: Int = 240",
        "static let rowHeightCachePruneTarget: Int = 180",
        "static func shouldReuseCachedRowHeight(entryWidth: CGFloat,",
        "guard tokenMatches, topGapMatches else { return false }",
        "guard offeredWidth > 0, abs(entryWidth - offeredWidth) < 0.5 else { return false }",
        "return entryEpoch == currentEpoch",
    ], "shouldReuseCachedRowHeight 源码")
    require(0 < ROW_HEIGHT_CACHE_PRUNE_TARGET < ROW_HEIGHT_CACHE_MAX_ENTRIES, "裁剪目标必须满足 0 < target < max")
    require(should_reuse_cached_row_height(393, 393, "e1", "e1", True, True), "同宽同 epoch 同 token/topGap 应命中")
    require(should_reuse_cached_row_height(393, 393.49, "e1", "e1", True, True), "0.49pt 宽度差容差内应命中")
    require(should_reuse_cached_row_height(393, 392.51, "e1", "e1", True, True), "负向 0.49pt 宽度差容差内应命中")
    for bad_width in (393.5, 392.5, 0.0, -1.0):
        require(not should_reuse_cached_row_height(393, bad_width, "e1", "e1", True, True),
                f"宽度 {bad_width} 不应命中（差>=0.5 或非正宽度）")
    require(not should_reuse_cached_row_height(393, 393, "e1", "e2", True, True), "epoch 不同不应命中")
    require(not should_reuse_cached_row_height(393, 393, "e1", "e1", False, True), "token 不同不应命中")
    require(not should_reuse_cached_row_height(393, 393, "e1", "e1", True, False), "topGap 不同不应命中")
    pass_check("shouldReuseCachedRowHeight numeric mirror (hit / 0.49 vs 0.5 width / epoch / token / topGap)")

    # 3.3 configureCell 接线：epoch、onMeasuredSize 回写、命中预填 reusesPrefilledMeasurement
    cfg_cell = slice_between(vc_src, "func configureCell(_ cell: HMChatHostingCell, for item: HMChatListItem) {",
                             "// MARK: - 外部更新入口")
    require_tokens(cfg_cell, [
        "cell.invalidateMeasurement()",
        "refreshHeightCacheEpochIfNeeded()",
        "let topGap = config.topGaps[item] ?? 0",
        "let token = config.itemDiffKeys[item]",
        "let epoch = resolvedHeightCacheEpoch",
        "cell.onMeasuredSize = { [weak self] cellRef, size, measuredWidth in",
        "guard let self, cellRef.representedItem == item else { return }",
        "self.storeRowHeightMeasurement(",
        "if offeredWidth > 0.5, let entry = rowHeightCache[item] {",
        "entry.diffToken?.isEqual(to: token) ?? (token == nil)",
        "HMChatScrollPolicy.shouldReuseCachedRowHeight(",
        "cell.measurement = (width: entry.width, size: entry.size)",
        "cell.reusesPrefilledMeasurement = true",
        "touched.lastUsedAt = rowHeightCacheClock",
    ], "configureCell 高度缓存接线")
    i_set_meas = cfg_cell.index("cell.onMeasuredSize =")
    i_lookup = cfg_cell.index("rowHeightCache[item]")
    require(i_set_meas < i_lookup, "先挂 onMeasuredSize 回写闭包再查缓存预填")
    pass_check("configureCell onMeasuredSize writeback (item guard) + cache prefill and lastUsedAt update")

    # 3.4 HMChatHostingCell：reusesPrefilledMeasurement 与 reusesMeasurement 独立且回调清标记
    require_tokens(cell_src, [
        "var reusesPrefilledMeasurement = false",
        "var onMeasuredSize: ((HMChatHostingCell, CGSize, CGFloat) -> Void)?",
    ], "HMChatHostingCell 字段")
    inv_meas = slice_between(cell_src, "func invalidateMeasurement() {", "override func prepareForReuse()")
    require_tokens(inv_meas, ["measurement = nil", "reusesPrefilledMeasurement = false"], "invalidateMeasurement")
    prep_reuse = slice_between(cell_src, "override func prepareForReuse() {",
                               "override func preferredLayoutAttributesFitting")
    require_tokens(prep_reuse, [
        "reusesMeasurement = false",
        "reusesPrefilledMeasurement = false",
        "onMeasuredSize = nil",
    ], "prepareForReuse")
    fitting = slice_between(cell_src, "override func preferredLayoutAttributesFitting", "\n}\n")
    require_tokens(fitting, [
        "if (reusesMeasurement || reusesPrefilledMeasurement),",
        "let measured = super.preferredLayoutAttributesFitting(attributes)",
        "reusesPrefilledMeasurement = false",
        "onMeasuredSize?(self, measured.frame.size, offeredWidth)",
    ], "preferredLayoutAttributesFitting")
    require(fitting.index("if (reusesMeasurement || reusesPrefilledMeasurement),")
            < fitting.index("let measured = super.preferredLayoutAttributesFitting(attributes)")
            < fitting.index("onMeasuredSize?(self, measured.frame.size, offeredWidth)"),
            "命中预填直接返回 attributes；未命中走 super 实测后再回调写缓存")
    pass_check("HMChatHostingCell independent reusesPrefilledMeasurement flag, reset hooks, post-super callback")

    # 3.4b 命中预填一次性消费：return copy 前清 reusesPrefilledMeasurement，不动 reusesMeasurement
    hit_branch = slice_between(fitting, "if (reusesMeasurement || reusesPrefilledMeasurement),",
                               "isMeasuring = true")
    hit_code = strip_line_comments(hit_branch)
    require_tokens(hit_code, [
        "copy.frame.size = cached.size",
        "reusesPrefilledMeasurement = false",
        "return copy",
    ], "prefilled 命中分支")
    forbid_tokens(hit_code, ["reusesMeasurement = false", "measurement = nil"],
                  "prefilled 命中分支不得清 reusesMeasurement 或 measurement")
    require(hit_code.index("copy.frame.size = cached.size")
            < hit_code.index("reusesPrefilledMeasurement = false")
            < hit_code.index("return copy"),
            "prefilled 命中分支必须在 return copy 前清零 reusesPrefilledMeasurement（一次性消费）")
    super_branch = slice_between(fitting, "let measured = super.preferredLayoutAttributesFitting(attributes)",
                                 "onMeasuredSize?(self, measured.frame.size, offeredWidth)")
    require("reusesPrefilledMeasurement = false" in super_branch,
            "super 实测分支仍须清 reusesPrefilledMeasurement")
    pass_check("HMChatHostingCell prefilled hit consumes flag once before return copy (keeps reusesMeasurement/measurement)")

    # 3.5 reconfigure / reload 与 session reset 清缓存
    apply_now = slice_between(vc_src, "func applyConfigurationNow(", "func deduplicatedItems(")
    require_tokens(apply_now, [
        "refreshHeightCacheEpochIfNeeded()",
        "bindHeightCacheInvalidation(from: configuration)",
        "for item in Set(reconfigured).union(configuration.reloadItems) {",
        "rowHeightCache.removeValue(forKey: item)",
    ], "applyConfigurationNow 缓存失效")
    require_tokens(reset_sess, [
        "rowHeightCache.removeAll()",
        "rowHeightCacheClock = 0",
        "cell.measurement = nil",
    ], "resetForSessionChange 缓存清空")
    pass_check("reconfigure/reload per-item cache eviction; resetForSessionChange clears cache and clock")

    # 3.6 noteReportedRowHeight / performPendingHeightInvalidations / idleRepaint 清缓存
    report_h = slice_between(vc_src, "func noteReportedRowHeight(", "func performPendingHeightInvalidations()")
    require_tokens(report_h, [
        "rowHeightCache.removeValue(forKey: item)",
        "cell.invalidateMeasurement()",
        "self?.performPendingHeightInvalidations()",
    ], "noteReportedRowHeight 缓存失效")
    require(report_h.index("rowHeightCache.removeValue(forKey: item)")
            < report_h.index("cell.invalidateMeasurement()"), "自报告高度偏离先作废缓存再失效 cell measurement")
    pend_inv = slice_between(vc_src, "func performPendingHeightInvalidations() {",
                             "func currentHeightCacheEpoch()")
    require_tokens(pend_inv, [
        "for item in items {",
        "rowHeightCache.removeValue(forKey: item)",
        "cell.invalidateMeasurement()",
    ], "performPendingHeightInvalidations 缓存失效")
    pass_check("noteReportedRowHeight and performPendingHeightInvalidations evict rowHeightCache entries")

    # 3.7 epoch 刷新与 trait / 设置签名
    epoch_block = slice_between(vc_src, "func currentHeightCacheEpoch()", "func bindHeightCacheInvalidation(")
    require_tokens(epoch_block, [
        "traitCollection.preferredContentSizeCategory.rawValue",
        "traitCollection.legibilityWeight",
        "traitCollection.displayScale",
        "return \"\\(config.layoutEpoch)|\\(category)|\\(legibility)|\\(scale)\"",
        "func refreshHeightCacheEpochIfNeeded() {",
        "guard epoch != resolvedHeightCacheEpoch else { return }",
        "let hadEpoch = !resolvedHeightCacheEpoch.isEmpty",
        "guard hadEpoch else { return }",
        "rowHeightCache.removeAll()",
        "cell.invalidateMeasurement()",
    ], "currentHeightCacheEpoch / refreshHeightCacheEpochIfNeeded")
    require_tokens(vc_src, [
        "registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self])",
        "controller.refreshHeightCacheEpochIfNeeded()",
        "resolvedHeightCacheEpoch = currentHeightCacheEpoch()",
    ], "trait 变化刷新 epoch 注册")
    layout_epoch_fn = slice_between(uikit_view, "private func makeUIKitLayoutEpoch() -> String {",
                                    "private func makeUIKitListCallbacks()")
    require_tokens(layout_epoch_fn, [
        "settings.chatTextSize.rawValue",
        "settings.chatFontScale",
        "settings.showsWorkProcess(for: backend)",
        "settings.workStepsMode(for: backend).rawValue",
        "settings.collapseTiming(for: backend).rawValue",
        "settings.foldedReplies(for: backend).rawValue",
        ".joined(separator: \"|\")",
    ], "makeUIKitLayoutEpoch 设置签名")
    uikit_cfg = slice_between(uikit_view, "private func makeUIKitListConfiguration",
                              "private func makeUIKitLayoutEpoch")
    require_tokens(uikit_cfg, [
        "layoutEpoch: makeUIKitLayoutEpoch(),",
        "heightCacheInvalidationPublisher: uikitTimelineDisclosure.objectWillChange.eraseToAnyPublisher()",
    ], "makeUIKitListConfiguration 注入 epoch/publisher")
    pass_check("layoutEpoch combines settings signature + Dynamic Type/bold/scale; trait refresh evicts cache")

    # 3.8 disclosure publisher 绑定失效与 LRU 有界写入
    bind_block = slice_between(vc_src, "func bindHeightCacheInvalidation(from configuration: HMChatListConfiguration) {",
                               "func storeRowHeightMeasurement(")
    require_tokens(bind_block, [
        "configuration.heightCacheInvalidationPublisher?.sink { [weak self] _ in",
        "Task { @MainActor [weak self] in",
        "self.rowHeightCache.removeAll()",
        "cell.reusesPrefilledMeasurement = false",
    ], "bindHeightCacheInvalidation disclosure 失效")
    store_block = slice_between(vc_src, "func storeRowHeightMeasurement(", "func markRecentlyReconfigured(")
    require_tokens(store_block, [
        "guard width > 0.5, size.height > 0.5, epoch == resolvedHeightCacheEpoch else { return }",
        "HMChatScrollPolicy.rowHeightCacheMaxEntries",
        "HMChatScrollPolicy.rowHeightCachePruneTarget",
        "rowHeightCache.sorted { $0.value.lastUsedAt < $1.value.lastUsedAt }",
    ], "storeRowHeightMeasurement 有界写入")
    # 有界 LRU 锯齿模型：仅当 count > 240 时按 lastUsedAt 裁到 180（故稳态数量 ∈ [180, 240]）
    cache_sim: dict[int, int] = {}
    clock = 0
    pruned_once = False
    for i in range(250):
        clock += 1
        cache_sim[i] = clock
        if len(cache_sim) > ROW_HEIGHT_CACHE_MAX_ENTRIES:
            pruned_once = True
            target_n = ROW_HEIGHT_CACHE_PRUNE_TARGET
            oldest = sorted(cache_sim.items(), key=lambda kv: kv[1])
            for k, _ in oldest[:max(0, len(cache_sim) - target_n)]:
                del cache_sim[k]
        require(len(cache_sim) <= ROW_HEIGHT_CACHE_MAX_ENTRIES, "缓存条数不得超过 240 上限")
    require(pruned_once and len(cache_sim) == 189, f"第 241 条触发裁到 180 后再写 9 条应为 189，实际 {len(cache_sim)}")
    require(set(cache_sim.keys()) == set(range(61, 250)), "LRU 必须淘汰最旧的 0..<61 并保留最新 61..<250")
    # 仅写满 241 条时恰好裁到 180 条、保留最新 180 个 key
    require(ROW_HEIGHT_CACHE_PRUNE_TARGET < ROW_HEIGHT_CACHE_MAX_ENTRIES, "pruneTarget < maxEntries")
    pass_check("disclosure objectWillChange clears cache and prefills; storeRowHeightMeasurement LRU 240->180 sawtooth mirror")

    # 3.9 Bridge config 字段与 HMChatRowDiffToken self 短路
    require_tokens(bridge_src, [
        "import Combine",
        "var layoutEpoch: String",
        "var heightCacheInvalidationPublisher: AnyPublisher<Void, Never>?",
        "layoutEpoch: String = \"\"",
        "heightCacheInvalidationPublisher: AnyPublisher<Void, Never>? = nil",
    ], "HMChatListConfiguration 新字段与默认参数")
    diff_eq = slice_between(bridge_src, "func isEqual(to other: HMChatRowDiffToken?) -> Bool {", "\n    }\n}")
    require_tokens(diff_eq, [
        "guard let other else { return false }",
        "if self === other { return true }",
        "return compare(other.box)",
    ], "HMChatRowDiffToken.isEqual")
    require(diff_eq.index("if self === other { return true }") < diff_eq.index("return compare(other.box)"),
            "HMChatRowDiffToken.isEqual 必须先 self === other 短路再 compare(box)")
    pass_check("HMChatListConfiguration new defaults and HMChatRowDiffToken.isEqual self short-circuit")

    # 3.10 shouldRunIdleRepaint 纯函数数值镜像（16 组合）与源码
    require_tokens(policy_src, [
        "static func shouldRunIdleRepaint(isUserScrollingActive: Bool,",
        "!isUserScrollingActive",
        "&& !isProgrammaticScrollAnimating",
        "&& !isJumping",
        "&& !hasPendingPrepend",
    ], "shouldRunIdleRepaint 源码")
    flags = (False, True)
    combos = 0
    for a in flags:
        for b in flags:
            for c in flags:
                for d in flags:
                    combos += 1
                    require(should_run_idle_repaint(a, b, c, d) == (not (a or b or c or d)),
                            f"shouldRunIdleRepaint 组合失败: {(a, b, c, d)}")
    require(combos == 16, "应覆盖全部 16 种布尔组合")
    pass_check("shouldRunIdleRepaint numeric mirror 16/16 combinations (any blocker forbids, mode-independent)")

    # 3.11 performIdleRepaint 使用 shouldRunIdleRepaint 并传齐手势/动画/前插参数（有效前插锚点按 expiresAt）
    idle_fn = slice_between(vc_src, "func performIdleRepaint() {", "func cellIsPresentingSheet(")
    require_tokens(idle_fn, [
        "guard isViewLoaded, !isApplyingSnapshot else { return }",
        "let now = CACurrentMediaTime()",
        "let hasActivePrependAnchor = pendingPrependAnchor.map { $0.expiresAt > now } ?? false",
        "guard HMChatScrollPolicy.shouldRunIdleRepaint(",
        "isUserScrollingActive: isUserScrollingActive || isUserGestureActive,",
        "isProgrammaticScrollAnimating: isProgrammaticScrollAnimating,",
        "isJumping: isJumpScrolling,",
        "hasPendingPrepend: deferredPrependPending || hasActivePrependAnchor",
        "guard !recentlyReconfiguredAt.isEmpty else { return }",
        "snapshot.reloadItems(present)",
    ], "performIdleRepaint 守卫")
    forbid_tokens(strip_line_comments(idle_fn), [
        "policy.mode != .following || !isUserScrollingActive",
        "pendingPrependAnchor != nil",
    ], "performIdleRepaint 旧守卫必须移除")
    guard_idx = idle_fn.index("guard isViewLoaded, !isApplyingSnapshot else { return }")
    policy_guard_idx = idle_fn.index("guard HMChatScrollPolicy.shouldRunIdleRepaint(")
    require(guard_idx < policy_guard_idx < idle_fn.index("snapshot.reloadItems(present)"),
            "isViewLoaded/isApplyingSnapshot 外层 guard 与 shouldRunIdleRepaint 守卫均须先于 reloadItems")
    idle_else_branch = slice_between(idle_fn, "hasPendingPrepend: deferredPrependPending || hasActivePrependAnchor",
                                     "let inset = collectionView.adjustedContentInset")
    require_tokens(idle_else_branch, [
        ") else {",
        "recentlyReconfiguredAt = recentlyReconfiguredAt.mapValues { _ in now }",
        "if !recentlyReconfiguredAt.isEmpty {",
        "scheduleIdleRepaint(delay: 0.45)",
        "return",
        "}",
        "recentlyReconfiguredAt = recentlyReconfiguredAt.filter { now - $0.value < 2.0 }",
        "guard !recentlyReconfiguredAt.isEmpty else { return }",
    ], "performIdleRepaint 守卫失败重排与 TTL filter")
    require(idle_else_branch.index("mapValues { _ in now }")
            < idle_else_branch.index("scheduleIdleRepaint(delay: 0.45)")
            < idle_else_branch.index("return")
            < idle_else_branch.index("filter { now - $0.value < 2.0 }")
            < idle_else_branch.index("guard !recentlyReconfiguredAt.isEmpty else { return }"),
            "顺序：守卫失败刷时间戳并按 0.45s 重排后 return；放行后才 TTL filter 与非空 guard")
    pass_check("performIdleRepaint uses active prepend anchor expiresAt, outer guards and reloadItems ordering")

    # 3.11b scheduleIdleRepaint(delay:) 参数化延迟 + 守卫失败 0.45s 短重试 TTL 续期数值镜像
    schedule_fn = slice_between(vc_src, "func scheduleIdleRepaint(", "func performIdleRepaint() {")
    require_tokens(schedule_fn, [
        "func scheduleIdleRepaint(delay: TimeInterval = 0.6) {",
        "idleRepaintTask?.cancel()",
        "try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))",
        "guard !Task.isCancelled, let self else { return }",
        "self.performIdleRepaint()",
    ], "scheduleIdleRepaint(delay:)")
    # 锚点有效期镜像：nil / 已过期（expiresAt <= now）不算 pending，未过期才算。
    def has_active_prepend(expires_at, now_ts):
        return False if expires_at is None else (expires_at > now_ts)
    require(not has_active_prepend(None, 100.0), "无 pendingPrependAnchor 不应阻塞 idle")
    require(has_active_prepend(105.0, 100.0), "expiresAt > now 的活跃前插锚点应阻塞 idle")
    require(not has_active_prepend(100.0, 100.0), "expiresAt == now 已到期不应继续阻塞 idle")
    require(not has_active_prepend(99.0, 100.0), "expiresAt < now 过期锚点不应阻塞 idle")
    # 持续阻塞 5s（远超 2.0s TTL）：失败分支刷新时间戳保证待刷项不被 TTL 丢弃，解除阻塞后立即处理。
    recently = {"m1": 100.0}
    now_ts = 100.0
    blocked_until = 105.0
    steps = 0
    while True:
        blocked = now_ts < blocked_until
        if blocked:
            recently = {k: now_ts for k in recently}
            if recently:
                delay = 0.45
            else:
                break
        else:
            recently = {k: ts for k, ts in recently.items() if now_ts - ts < 2.0}
            require("m1" in recently, "阻塞期间 mapValues 续期应防止 >2s TTL 丢弃")
            break
        now_ts += delay
        steps += 1
        require(steps < 20, "应在阻塞解除后有限步内退出重试")
    require(idle_fn.count("rowHeightCache.removeValue(forKey: item)") >= 2,
            "idle repaint 清理 stale/present 缓存")
    pass_check("scheduleIdleRepaint(delay:) 0.6/0.45s sleep + active-anchor expiry and TTL refresh mirror")

    # ================= 4. 测试与文件约束 =================

    # 4.1 7 个新增测试方法名存在
    new_methods = (
        "testBottomObstructionSameSpaceAndFallbacks",
        "testOffsetAfterBottomInsetChangeModes",
        "testShortContentBottomNeverCrossesBottomInsetBoundary",
        "testVerticalScrollIndicatorInsetsRule",
        "testIdleRepaintGuardModesAndSpecificBlockers",
        "testIdleRepaintGuardExhaustiveCombinations",
        "testCachedRowHeightReuseRules",
    )
    for name in new_methods:
        require(f"func {name}()" in tests_src, f"HMChatTimelinePolicyTests 缺少新增测试 {name}")
    bottom_new = [m for m in new_methods if m in new_methods[:4]]
    idle_new = [m for m in new_methods if m in new_methods[4:6]]
    cache_new = [m for m in new_methods if m == new_methods[6]]
    require(len(bottom_new) == 4 and len(idle_new) == 2 and len(cache_new) == 1, "新增测试分类应为底部4+idle2+cache1")
    pass_check("HMChatTimelinePolicyTests contains all 7 new methods (bottom 4 + idle 2 + cache 1)")

    # 4.2 HMChatTimelinePolicyTests 56 例、全 HarnessMobileTests 338 例
    policy_test_count = len(re.findall(r"(?m)^\s*func test\w*\s*\(", tests_src))
    require(policy_test_count == 56, f"HMChatTimelinePolicyTests 应为 56 例，实际 {policy_test_count}")
    total_tests = 0
    test_files = sorted(f for f in os.listdir(TESTS) if f.endswith(".swift"))
    for fname in test_files:
        src = read_text(os.path.join(TESTS, fname))
        total_tests += len(re.findall(r"(?m)^\s*func test\w*\s*\(", src))
    require(total_tests == 338, f"HarnessMobileTests 全部 {len(test_files)} 个文件应共 338 个 func test，实际 {total_tests}")
    pass_check(f"Test counts: HMChatTimelinePolicyTests=56, HarnessMobileTests={total_tests} across {len(test_files)} files")

    # 4.3 改动 Swift 文件行数严格 < 1200（不检查 docs / version / project.yml）
    changed_swift = [
        "ChatView.swift",
        "ChatView+UIKitTimeline.swift",
        "ChatTimelineRowView.swift",
        "HMChatHostingCell.swift",
        "HMChatListViewController+ScrollEngine.swift",
        "HMChatListViewController.swift",
        "HMChatTimelineListBridge.swift",
        "HMChatTimelinePolicy.swift",
    ]
    line_report = []
    for name in changed_swift:
        n = len(read_text(os.path.join(HM, name)).splitlines())
        require(n < MAX_SWIFT_LINES, f"{name} 行数 {n} 必须严格 < {MAX_SWIFT_LINES}")
        line_report.append(f"{name}={n}")
    test_lines = len(tests_src.splitlines())
    require(test_lines < MAX_SWIFT_LINES, f"HMChatTimelinePolicyTests.swift 行数 {test_lines} 必须 < {MAX_SWIFT_LINES}")
    line_report.append(f"HMChatTimelinePolicyTests.swift={test_lines}")
    pass_check("All 9 changed Swift files strictly < 1200 lines: " + ", ".join(line_report))

    print(f"Timeline stability replay summary: {CHECK_COUNT} checks passed, "
          f"HMChatTimelinePolicyTests={policy_test_count}, HarnessMobileTests={total_tests}, all Swift < {MAX_SWIFT_LINES} lines")
    print("ALL TIMELINE STABILITY REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
