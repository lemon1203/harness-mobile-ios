#!/usr/bin/env python3
"""build 141 flipped UITableView 回退路径时间线稳定性回放（只读源码不变量 + 纯函数数值镜像，无需 Xcode）。

build 142 起默认路径为 HMNative 原生固定高度时间线（由 native_timeline_replay.py 覆盖），本脚本检查的旧 UIKit 路径仍保留为 fallback；覆盖冻结后的 build 140/141 架构不变量与 build 146 全库测试计数：
A. 翻转架构：HMChatHostingCell: UITableViewCell，只反翻转 contentView；HMChatFlippedTableView scaleY:-1 +
   automaticDimension + estimatedRowHeight + contentInsetAdjustmentBehavior=.never + frame/center 布局；无
   UICollectionView/compositional/preferredLayoutAttributesFitting/measurement/reusesMeasurement/rowHeightCache/
   layoutEpoch；无前插 preShift/稳定循环/applyPreservingPosition；SwiftUI 不做 scaleEffect 反翻转。
B. 数据顺序与间距：plan.items 显示序 newest→oldest（running → liveActivity → reversed messages → emptyState →
   historyBar 恒末，无 bottomAnchor）；topGaps 按 chronologicalItems 时间序用 topGapForItem 计算并按 item 携带；
   core 用 config.topGaps[item]；空态行 minHeight（可用视口高）与 handleAsyncLayoutFollowUp 定向 reconfigure。
C. 行预计算与 G1：HMChatPrecomputedRowData 三字段；richRow 仅 context==nil 预计算、officialExists 仅 context==nil；
   非官方 richRow 用预计算（nil 不回退），官方行 lazy store.conversationRow；G1 复用 richRow。
D. flipped 纯几何：inset.top=bottomObstruction（视觉底）、inset.bottom=headerInset（视觉顶）；bottomOffsetY=-max(0,insetTop)-1
   （0→-1 出口）、maxOffsetY、distanceFromBottom/Top、pullOverscroll、clampedOffset、offsetAfterBottomInsetChange
   (oldInsetTop/newInsetTop)、verticalScrollIndicatorInsets(bottomObstruction/headerInset)、bottomObstruction 11 组、
   canApplySnapshot、isPureHistoryAppend、anchorRestoredOffset、jumpOffsetY、topGapForItem、shouldRunIdleRepaint
   数值镜像；旧 shortContentTopInset / oldInsetBottom 等签名反向 forbid。
E. apply 钟控：canApplySnapshot 门控 flushPendingConfiguration；settleUserScroll 停稳 flush；applyConfigurationNow
   preserveAnchor 跳过纯历史 append；applySnapshotWithPositionRestore（following pinBottomNow / browsing 双遍
   restorePositionAnchor，commit 后复位 isApplyingSnapshot 并补排 height recheck）；锚捕获/恢复走 convert(rectForRow,to:)。
F. 崩溃修复与安全：applyBottomObstructionImmediately 无 layoutIfNeeded；viewDidLayoutSubviews 仅 bounds/center +
   scheduleLayoutFollowUp；Bridge updateUIViewController 只 update + 先 serial 再 main.async 带
   expectedSessionKey/expectedGeneration 的 executeExternalCommand；切会话经 main.async commitPendingSessionSwitchIfNeeded；
   VoiceOver accessibilityScroll（up=+pageHeight、down=-pageHeight、clamp、端点无副作用消费仅播报、token/0.55s 兜底）；
   scrollViewShouldScrollToTop 先 interruptJump/cancelAccessibilityScroll 再滚到 maxContentOffsetY() 返回 false。
G. 行高重核与闲置 reload：noteReportedRowHeight / performPendingHeightRechecks 定向 snapshot.reconfigureItems +
   applySnapshotWithPositionRestore（build 141 P0：diffable 禁止直接 reconfigureRows/reloadRows；异步空闲，
   lastHeightRecheckValue 防循环、0.08s 间隔、120/180ms 重试）；无 performBatchUpdates；idleRepaint hasDeferredApply。
H. 测试与行数：PolicyTests=47、全库=368（20 文件）；相关 Swift 与脚本自身行数严格 <1200（实测，不硬编码行数）。
不检查 docs / version / project.yml / HANDOFF。
"""
from __future__ import annotations

import math
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
HM = os.path.join(ROOT, "HarnessMobile")
TESTS = os.path.join(ROOT, "HarnessMobileTests")

MAX_SWIFT_LINES = 1200
BOTTOM_THRESHOLD = 25.0
CHECK_COUNT = 0


def require(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def require_tokens(src: str, tokens: list[str] | tuple[str, ...], label: str) -> None:
    for token in tokens:
        require(token in src, f"{label} missing token: {token!r}")


def forbid_tokens(src: str, tokens: list[str] | tuple[str, ...], label: str) -> None:
    for token in tokens:
        require(token not in src, f"{label} forbidden token present: {token!r}")


def read_text(path: str) -> str:
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def strip_line_comments(src: str) -> str:
    out = []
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
        out.append(line)
    return "\n".join(out)


def slice_between(src: str, start: str, end: str) -> str:
    i = src.index(start)
    j = src.index(end, i + len(start))
    return src[i:j]


def slice_code(src: str, start: str, end: str) -> str:
    return strip_line_comments(slice_between(src, start, end))


def pass_check(label: str) -> None:
    global CHECK_COUNT
    CHECK_COUNT += 1
    print(f"PASS {CHECK_COUNT:02d} {label}")


# ---------- flipped 纯函数数值镜像（HMChatScrollPolicy） ----------

def bottom_offset_y(inset_top: float) -> float:
    return -max(0.0, inset_top) - 1.0


def max_offset_y(ch: float, bh: float, it: float, ib: float) -> float:
    return max(bottom_offset_y(it), ch + ib - bh)


def distance_from_bottom(offset_y: float, inset_top: float) -> float:
    return offset_y - bottom_offset_y(inset_top)


def distance_from_top(offset_y: float, ch: float, bh: float, it: float, ib: float) -> float:
    return max_offset_y(ch, bh, it, ib) - offset_y


def pull_overscroll(offset_y: float, ch: float, bh: float, it: float, ib: float) -> float:
    return max(0.0, offset_y - max_offset_y(ch, bh, it, ib))


def clamped_offset(proposed: float, ch: float, bh: float, it: float, ib: float) -> float:
    lower = bottom_offset_y(it)
    upper = max_offset_y(ch, bh, it, ib)
    return min(max(proposed, lower), max(lower, upper))


def bottom_obstruction(root_h: float, col_min_y: float, col_h: float, legacy_gap: float = 0.0) -> float:
    hp = max(0.0, col_h)
    if not (root_h > 0.5 and 0 <= col_min_y < root_h):
        return max(hp, max(0.0, legacy_gap))
    return max(root_h - col_min_y, hp)


def offset_after_bottom_inset_change(old_y: float, old_it: float, new_it: float,
                                     ch: float, bh: float, ib: float, following: bool) -> float:
    s_old, s_new = max(0.0, old_it), max(0.0, new_it)
    dist_before = distance_from_bottom(old_y, s_old)
    proposed = (bottom_offset_y(s_new) + dist_before) if (following or dist_before <= BOTTOM_THRESHOLD) else old_y
    return clamped_offset(proposed, ch, bh, s_new, ib)


def vertical_scroll_indicator_insets(bottom_obstruction: float, header_inset: float,
                                     bh: float, min_track: float = 80.0) -> tuple[float, float]:
    top, bottom = max(0.0, bottom_obstruction), max(0.0, header_inset)
    if not (bh > 0):
        return (top, bottom)
    return (min(top, max(0.0, bh - bottom - min_track)), bottom)


def can_apply_snapshot(t: bool, d: bool, dec: bool, a: bool, j: bool = False, f: bool = False) -> bool:
    if a or t or d:
        return False
    if (dec or j) and not f:
        return False
    return True


def is_pure_history_append(old_ids: list[str], new_ids: list[str],
                           chrome: set[str] | None = None) -> bool:
    c = {"hm-history-bar"} if chrome is None else chrome
    oc, nc = [x for x in old_ids if x not in c], [x for x in new_ids if x not in c]
    return bool(oc) and len(nc) >= len(oc) and nc[:len(oc)] == oc


def anchor_restored_offset(offset_before: float, old_min_y: float, new_min_y: float,
                           ch: float, bh: float, it: float, ib: float) -> float:
    return clamped_offset(offset_before - (new_min_y - old_min_y), ch, bh, it, ib)


def jump_offset_y(cur_offset: float, conv_min_y: float, top_inset: float,
                  ch: float, bh: float, it: float, ib: float, headroom: float = 10.0) -> float:
    return clamped_offset(cur_offset + (top_inset + headroom - conv_min_y), ch, bh, it, ib)


def top_gap_for_item(index: int, items: list[tuple[str, str]],
                     first_id: str | None = None, last_id: str | None = None,
                     flow_gap: float = 16.0, user_extra: float = 4.0) -> float:
    if not (0 < index < len(items)):
        return 0.0
    fid = first_id if first_id is not None else items[0][0]
    lid = last_id if last_id is not None else items[-1][0]
    pid, prole = items[index - 1]
    cid, crole = items[index]
    gap = flow_gap
    if prole == "user" and pid != lid:
        gap += user_extra
    if crole == "user" and cid != fid:
        gap += user_extra
    return gap


def should_run_idle_repaint(u: bool, p: bool, j: bool, deferred: bool = False) -> bool:
    return not (u or p or j or deferred)


def plan_display_items_model(msgs: list[str], bar: bool, empty: bool, live: bool, running: bool) -> list:
    out: list = []
    if running:
        out.append("runningStatus")
    if live:
        out.append("liveActivity")
    out.extend(("msg", m) for m in reversed(msgs))
    if empty:
        out.append("emptyState")
    if bar:
        out.append("historyBar")
    return out


def command_session_guard_ok(expected_key: str | None, expected_gen: int | None,
                             cur_gen: int, requested_key: str | None, current_key: str | None) -> bool:
    if expected_gen is not None and cur_gen != expected_gen:
        return False
    if expected_key is not None:
        target = requested_key if requested_key is not None else current_key
        return target == expected_key
    return True


def main() -> None:
    chat_view = read_text(os.path.join(HM, "ChatView.swift"))
    uikit_view = read_text(os.path.join(HM, "ChatView+UIKitTimeline.swift"))
    row_view = read_text(os.path.join(HM, "ChatTimelineRowView.swift"))
    policy_src = read_text(os.path.join(HM, "HMChatTimelinePolicy.swift"))
    vc_src = read_text(os.path.join(HM, "HMChatListViewController.swift"))
    scroll_src = read_text(os.path.join(HM, "HMChatListViewController+ScrollEngine.swift"))
    anchoring_src = read_text(os.path.join(HM, "HMChatListViewController+Anchoring.swift"))
    cell_src = read_text(os.path.join(HM, "HMChatHostingCell.swift"))
    bridge_src = read_text(os.path.join(HM, "HMChatTimelineListBridge.swift"))
    tests_src = read_text(os.path.join(TESTS, "HMChatTimelinePolicyTests.swift"))

    vc_code = strip_line_comments(vc_src)
    scroll_code = strip_line_comments(scroll_src)
    anchoring_code = strip_line_comments(anchoring_src)
    cell_code = strip_line_comments(cell_src)
    policy_code = strip_line_comments(policy_src)

    # ================= A. 架构翻转与旧机制清零 =================

    require("final class HMChatHostingCell: UITableViewCell" in cell_code, "cell 必须继承 UITableViewCell")
    require_tokens(cell_code, [
        'static let reuseIdentifier = "HMChatHostingCell"',
        "override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?)",
        "contentView.transform = CGAffineTransform(scaleX: 1, y: -1)",
        "override func prepareForReuse()",
        "lastHeightRecheckValue = 0",
        "cell.onTraitSizeChange?(cell)",
    ], "HMChatHostingCell 基本结构")
    require(cell_code.count("transform") == cell_code.count("contentView.transform") == 2,
            "cell 内 transform 仅 2 处且均为 contentView.transform（不翻 cell 整体）")
    cell_cls = slice_code(cell_src, "final class HMChatHostingCell: UITableViewCell {", "/// SwiftUI 高度自报告")
    forbid_tokens(cell_cls, ["UICollectionViewCell", "scaleEffect", "preferredLayoutAttributesFitting",
                             "measurement", "reusesMeasurement"], "cell 不得自测量缓存或翻自身")
    pass_check("HMChatHostingCell is UITableViewCell with contentView-only counter-flip (idempotent in init/reuse/config)")

    load_view = slice_code(vc_src, "override func loadView() {", "override func viewDidLoad()")
    require_tokens(load_view, [
        "let listView = HMChatFlippedTableView(frame: root.bounds, style: .plain)",
        "listView.autoresizingMask = [.flexibleWidth, .flexibleHeight]",
        "listView.contentInsetAdjustmentBehavior = .never",
        "listView.rowHeight = UITableView.automaticDimension",
        "listView.estimatedRowHeight = HMChatScrollPolicy.estimatedRowHeight",
        "listView.transform = CGAffineTransform(scaleX: 1, y: -1)",
    ], "loadView flipped table")
    require_tokens(vc_code, [
        "final class HMChatFlippedTableView: UITableView",
        "final class HMChatListViewController: UIViewController, UITableViewDelegate",
        "var tableView: HMChatFlippedTableView!",
        "UITableViewDiffableDataSource<HMChatListSection, HMChatListItem>",
    ], "VC table 类型")
    require_tokens(scroll_code, ["func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {",
                                 "UITableView.automaticDimension"], "heightForRow automaticDimension")
    forbid_tokens(vc_code, ["UICollectionView", "NSCollectionLayout"], "VC 不得残留 UICollectionView")
    all_code_lower = (vc_code + scroll_code + anchoring_code + cell_code + policy_code).lower()
    forbid_tokens(all_code_lower, ["uicollectionview", "compositionalayout", "preferredlayoutattributesfitting",
                                   "reusesmeasurement", "rowheightcache", "layoutepoch", "measurement"],
                  "build 140 全局 forbid 自测量/缓存/collection/epoch 符号")
    pass_check("HMChatFlippedTableView + automaticDimension + estimatedRowHeight + .never; zero collection/cache symbols")

    container_code = "\n".join([vc_code, scroll_code, anchoring_code, policy_code])
    forbid_tokens(container_code, [
        "estimatedPrependShift", "preShift", "deferredPrependPending",
        "stabilizePendingPrependAnchorIfNeeded", "startPendingPrependStabilizationLoop",
        "pendingPrependAnchor", "pendingPrependStabilizeTask", "convergeOffsetPreservingAnchor",
        "applyPreservingPosition",
    ], "前插预补偿/稳定循环/旧 apply 残留")
    require("func applySnapshotWithPositionRestore(" in anchoring_src, "应有 applySnapshotWithPositionRestore")
    forbid_tokens(row_view, ["scaleEffect"], "RowView 不得有 scaleEffect")
    forbid_tokens(cell_src, ["scaleEffect"], "HostingCell 不得有 scaleEffect")
    forbid_tokens(uikit_view, ["scaleEffect(-1", "scaleEffect(y: -1", "height: -1)", "scaleX: -1"], "禁止负 scale 翻转")
    require(uikit_view.count("scaleEffect") == 1 and ".scaleEffect(active && pulsing ? 1.06 : 1)" in uikit_view,
            "UIKitTimeline 仅保留回底按钮 1.06 呼吸 scaleEffect")
    pass_check("no prepend preShift/stabilization/applyPreservingPosition; no SwiftUI counter-flip scaleEffect")

    require_tokens(chat_view, [
        ".coordinateSpace(name: \"hmChatRoot\")",
        "@State internal var chatRootHeight: CGFloat = 0",
        "@State internal var bottomColumnMinYInRoot: CGFloat = -1",
        "@State internal var bottomColumnHeight: CGFloat = 0",
        "$0.frame(in: .named(\"hmChatRoot\")).minY",
        "chatRootHeight = newHeight",
        "bottomColumnMinYInRoot = newMinY",
        "bottomColumnHeight = newHeight",
    ], "ChatView hmChatRoot")
    uikit_ob = slice_code(chat_view, "internal var uikitBottomObstruction: CGFloat {", "/// 远程显式翻页")
    require_tokens(uikit_ob, [
        "HMChatScrollPolicy.bottomObstruction(",
        "rootHeight: chatRootHeight,",
        "columnMinYInRoot: bottomColumnMinYInRoot,",
        "columnHeight: bottomColumnHeight,",
        "legacyGap: bottomColumnGap",
    ], "uikitBottomObstruction")
    pass_check("ChatView hmChatRoot coordinateSpace geometry and uikitBottomObstruction synthesis")

    uikit_area = slice_code(uikit_view, "internal var uikitMessagesArea: some View {", "private func makeUIKitListConfiguration")
    require_tokens(uikit_area, [".ignoresSafeArea(.container, edges: .bottom)", ".padding(.bottom, uikitBottomObstruction + 12)"],
                   "uikitMessagesArea")
    forbid_tokens(uikit_area, ["bottomColumnGap"], "uikitMessagesArea 不得用 legacy bottomColumnGap")
    require("bottomObstruction: uikitBottomObstruction," in uikit_view, "配置 bottomObstruction 用 uikitBottomObstruction")
    res_block = slice_between(uikit_view, ".onChange(of: uikitBottomObstruction)", "/// UIKit 列高补滚条件")
    require_tokens(res_block, [
        "guard canRescrollUIKitForBottomObstruction, abs(newGap - oldGap) > 0.5 else { return }",
        "bottomColumnRescrollToken &+= 1",
        "Task.sleep(for: .milliseconds(48))",
        "guard !Task.isCancelled, token == bottomColumnRescrollToken,",
        "canRescrollUIKitForBottomObstruction else { return }",
        "sendUIKitCommand(.scrollToBottom(animated: false))",
    ], "48ms 防抖补滚")
    can_rescroll = slice_code(uikit_view, "private var canRescrollUIKitForBottomObstruction",
                              "func uikitTimelineKeyboardEvents<Base: View>")
    require_tokens(can_rescroll, [
        "followBottom && !isJumpScrolling && !isKeyboardVisible && !isTimelineScrolling",
        "Date().timeIntervalSince(keyboardLastChangedAt) > 0.6",
    ], "canRescrollUIKitForBottomObstruction")
    pass_check("uikitBottomObstruction consumers + 48ms debounce rescroll incl. !isTimelineScrolling and keyboard>0.6s")

    # ================= B. 数据顺序、topGaps 与空态 minHeight =================

    items_build = slice_code(uikit_view, "var items: [HMChatListItem] = []", "// 行 diff token")
    require_tokens(items_build, [
        "if showRunningStatus { items.append(.runningStatus) }",
        "if showLiveActivity { items.append(.liveActivity) }",
        "items.append(contentsOf: visibleMessages.reversed().map { HMChatListItem.message($0.id) })",
        "if snapshot.messages.isEmpty && !store.isSending { items.append(.emptyState) }",
        "if showBar { items.append(.historyBar) }",
    ], "plan.items 显示序")
    forbid_tokens(items_build, [".bottomAnchor", "chronologicalItems"], "items 不含 bottomAnchor/chronologicalItems")
    require(items_build.index(".runningStatus") < items_build.index(".liveActivity")
            < items_build.index("visibleMessages.reversed()") < items_build.index(".emptyState")
            < items_build.index(".historyBar"), "items 构造顺序断言")
    require("for item in items where item != .bottomAnchor && seen.insert(item).inserted {" in vc_code,
            "deduplicatedItems 防御过滤 .bottomAnchor")
    pass_check("plan.items newest->oldest order (running/live prefix, historyBar last, bottomAnchor never emitted)")

    chron_block = slice_code(uikit_view, "var chronologicalItems: [HMChatListItem] = []",
                             "// build 140 flipped UITableView")
    require_tokens(chron_block, [
        "if showBar { chronologicalItems.append(.historyBar) }",
        "if snapshot.messages.isEmpty && !store.isSending { chronologicalItems.append(.emptyState) }",
        "for message in visibleMessages { chronologicalItems.append(.message(message.id)) }",
        "if showLiveActivity { chronologicalItems.append(.liveActivity) }",
        "if showRunningStatus { chronologicalItems.append(.runningStatus) }",
    ], "chronologicalItems")
    gaps_block = slice_code(uikit_view, "let gapItems: [HMChatScrollPolicy.GapItem] = chronologicalItems.map",
                            "// 图片 id 集合变化")
    require_tokens(gaps_block, [
        "role: .chrome",
        "topGaps[chronologicalItems[index]] = HMChatScrollPolicy.topGapForItem(",
        "at: index, in: gapItems, firstUserID: firstStr, lastUserID: lastStr",
    ], "topGaps 字典")
    require("let topGap = config.topGaps[item] ?? 0" in vc_code, "core 直接取 config.topGaps[item]")
    require(".padding(.top, max(0, topGap))" in cell_code, "rowContent .padding(.top, max(0, topGap))")
    pass_check("topGaps computed in chronological time order via topGapForItem and carried per item")

    combos = 0
    msgs3 = ["m_old", "m_mid", "m_new"]
    for b in (False, True):
        for e in (False, True):
            for l in (False, True):
                for r in (False, True):
                    for sending in (False, True):
                        combos += 1
                        empty_eff = e and not sending
                        running_eff = r or sending
                        out = plan_display_items_model(msgs3, b, empty_eff, l, running_eff)
                        prefix = (["runningStatus"] if running_eff else []) + (["liveActivity"] if l else [])
                        require(out[:len(prefix)] == prefix and "bottomAnchor" not in out, f"前缀不变量失败 {out}")
                        rest = out[len(prefix):]
                        if b:
                            require(rest and rest[-1] == "historyBar", f"historyBar 恒末 {out}")
                            rest = rest[:-1]
                        if empty_eff:
                            require(rest and rest[-1] == "emptyState", f"emptyState 位置 {out}")
                            rest = rest[:-1]
                        require(rest == [("msg", m) for m in reversed(msgs3)], f"消息严格倒序 {out}")
    require(combos == 32, "32 组标志组合")
    require(plan_display_items_model([], True, True, False, False) == ["emptyState", "historyBar"], "纯空态 items")
    pass_check("plan display-order model invariant across 32 flag combinations (superset of 28 chrome combos)")

    require_tokens(policy_src, [
        "static func topGapForItem(at index: Int,",
        "guard index > 0, index < items.count else { return 0 }",
        "if previous.isUser, previous.id != lastID {",
        "if current.isUser, current.id != firstID {",
    ], "topGapForItem 源码")
    gi = [("bar", "chrome"), ("u0", "user"), ("a1", "assistant"), ("u1", "user"), ("a2", "assistant")]
    require([top_gap_for_item(i, gi, "u0", "a2") for i in range(5)] == [0.0, 16.0, 20.0, 20.0, 20.0], "topGap 5 项向量")
    ugi = [("u0", "user"), ("u1", "user"), ("u2", "user"), ("a3", "assistant")]
    require(top_gap_for_item(1, ugi) == 24 and top_gap_for_item(2, ugi) == 24, "连续非首 user 24pt")
    require(top_gap_for_item(-1, gi) == 0 and top_gap_for_item(0, []) == 0, "越界 topGap=0")
    roles = [("bar", "chrome"), ("u_old", "user"), ("a_mid", "assistant"), ("u_new", "user")]
    gap_map = {it: top_gap_for_item(i, roles) for i, (it, _) in enumerate(roles)}
    for rev_idx, (it, _) in enumerate(reversed(roles)):
        orig_idx = len(roles) - 1 - rev_idx
        require(gap_map[it] == top_gap_for_item(orig_idx, roles), "重排后 item 对应 topGap 值不变")
    pass_check("topGapForItem numeric mirror matches XCTest and per-item gaps unchanged by display reversal")

    # 空态 minHeight 铺满可用视口（HMChatCellRootView minHeight + diffable follow-up reconfigureItems）
    root_vc = slice_code(cell_src, "struct HMChatCellRootView: View {", "\n}\n")
    require_tokens(root_vc, [
        "var minHeight: CGFloat = 0",
        "Group {",
        "if minHeight > 0.5 {",
        "rowContent.frame(minHeight: minHeight, alignment: .top)",
        "rowContent",
        ".background(HMChatRowHeightReporter(onHeight: onHeight))",
        "private var rowContent: some View {",
        ".padding(.top, max(0, topGap))",
        ".frame(maxWidth: .infinity, alignment: .topLeading)",
    ], "HMChatCellRootView minHeight 结构")
    cfg_cell = slice_code(vc_src, "func configureCell(", "// MARK: - 外部更新入口")
    require_tokens(cfg_cell, [
        "let availableHeight = max(0, tableView.bounds.height - tableView.contentInset.top - tableView.contentInset.bottom)",
        "let minHeight = (item == .emptyState && availableHeight > 0.5) ? availableHeight : 0",
        "HMChatCellRootView(item: item, topGap: topGap, content: content, minHeight: minHeight)",
        "cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)",
    ], "configureCell 空态 minHeight")
    avail = max(0.0, 852.0 - 98.0 - 68.0)
    require(avail == 686.0 and max(0.0, 0 - 98 - 68) == 0.0, "可用视口 minHeight 数值公式")
    pass_check("emptyState row minHeight fills viewport between header and obstruction; non-empty rows minHeight=0")

    # ================= C. 行预计算与 G1 =================

    pre_struct = slice_between(row_view, "struct HMChatPrecomputedRowData {", "struct ChatTimelineRowContentView")
    require_tokens(pre_struct, [
        "let context: HMChatOfficialMessageContext?",
        "let officialExists: Bool",
        "let richRow: ConversationRow?",
    ], "HMChatPrecomputedRowData 字段")
    pre_loop = slice_code(uikit_view, "for originalIndex in visibleIndices {",
                          "diffKeys[.message(message.id)] = HMChatRowDiffToken(token)")
    require_tokens(pre_loop, [
        "let richRow: ConversationRow? = context == nil ? store.conversationRow(for: message) : nil",
        "let officialExists: Bool = {",
        "guard context == nil else { return false }",
        "precomputedRows[message.id] = HMChatPrecomputedRowData(",
        "context: context,",
        "officialExists: officialExists,",
        "richRow: richRow",
    ], "plan 行预计算")
    pass_check("HMChatPrecomputedRowData 3 fields; richRow and officialExists precomputed only when context==nil")

    forbid_tokens(row_view, ["@ObservedObject var store"], "行视图不得 @ObservedObject store")
    require_tokens(slice_code(row_view, "struct ChatTimelineRowContentView<Store: ConversationStoreProtocol>: View {",
                              "var body: some View"), [
        "let store: Store", "@ObservedObject var disclosure: HMChatRowDisclosureStore",
        "var precomputedRowData: HMChatPrecomputedRowData? = nil"], "行声明")
    row_body = slice_code(row_view, "    var body: some View {", "    private var resolvedTurnChoices: Binding")
    require_tokens(row_body, ["if let precomputedRowData {", "context = precomputedRowData.context",
                              "context = builder.context(for: message)"], "row body context")
    forbid_tokens(slice_between(row_body, "if let precomputedRowData {", "} else {"), ["builder.context("], "context 分支不回退")
    pass_check("row context uses precomputedRowData.context directly when provided (no builder fallback in branch)")

    off_fn = slice_code(row_view, "private func officialTimelineMessageItem(", "private func officialFlowSection(")
    off_else = slice_between(off_fn, "let officialExists: Bool = {", "}()")
    require("if let precomputed { return precomputed.officialExists }" in off_else
            and off_else.index("if let precomputed") < off_else.index("snapshot.flow("), "officialExists 优先预计算")
    leg_fn = slice_code(row_view, "private func legacyTimelineMessageItem(", "\n}\n")
    rich_cl = slice_between(leg_fn, "let resolvedRichRow: ConversationRow? = {", "}()")
    require_tokens(rich_cl, [
        "if let precomputed, context == nil {",
        "return precomputed.richRow",
        "return store.conversationRow(for: message)",
    ], "resolvedRichRow 立即闭包")
    forbid_tokens(slice_between(rich_cl, "if let precomputed, context == nil {", "return store.conversationRow("),
                  ["store.conversationRow"], "非官方预计算 richRow 分支不回退")
    require("builder: builder, context: context, precomputed: precomputed" in off_fn,
            "官方行传 context: context 使 richRow lazy 走 store.conversationRow")
    row_init = slice_code(uikit_view, "let row = ChatTimelineRowContentView(", "return uikitColumn(row)")
    require("precomputedRowData: plan.precomputedRows[id]" in row_init, "传 plan.precomputedRows[id]")
    pass_check("row officialExists immediate closure + non-official precomputed richRow vs official lazy conversationRow")

    noa_block = slice_code(uikit_view, "let nonOfficialActivity: ConversationActivityGroup? = context == nil",
                           "diffKeys[.message(message.id)] = HMChatRowDiffToken(token)")
    require_tokens(noa_block, [
        "let nonOfficialActivity: ConversationActivityGroup? = context == nil",
        "? (richRow?.messageActivity ?? store.activityGroup(for: message))",
        ": nil",
        "nonOfficialActivity: nonOfficialActivity",
    ], "G1 串")
    require(pre_loop.count("store.conversationRow(for: message)") == 1,
            "plan 循环内 conversationRow 仅调用 1 次并复用")
    require("var nonOfficialActivity: ConversationActivityGroup?" in uikit_view, "token 含 nonOfficialActivity")
    pass_check("G1 reuses richRow?.messageActivity with context==nil short-circuit and token wiring")

    # ================= D. flipped 纯几何与策略镜像 =================

    require(policy_src.startswith("import Foundation\n"), "Policy Foundation-only")
    forbid_tokens(policy_code, ["import SwiftUI", "import UIKit", "import Combine"], "Policy 不 import UI")
    require_tokens(policy_src, [
        "static let bottomThreshold: CGFloat = 25",
        "static let prefetchLookaheadScreens: CGFloat = 10",
        "static let estimatedRowHeight: CGFloat = 120",
        "static let manualPullThreshold: CGFloat = 56",
        "static let prefetchMinInterval: TimeInterval = 0.20",
        "static let prefetchPageLimit = 8",
    ], "Policy 常量")
    pass_check("Policy Foundation-only and constants (25pt / 6 screens / 200ms / 8 pages / estimatedRowHeight 120 / pull 56)")

    require_tokens(policy_src, [
        "static func bottomOffsetY(insetTop: CGFloat) -> CGFloat {\n        -max(0, insetTop) - 1",
        "max(bottomOffsetY(insetTop: insetTop), contentHeight + insetBottom - boundsHeight)",
        "offsetY - bottomOffsetY(insetTop: insetTop)",
        "static func distanceFromTop(offsetY: CGFloat,",
        "static func pullOverscroll(offsetY: CGFloat,",
        "return min(max(proposed, lower), max(lower, upper))",
    ], "flipped 基础几何源码（P1 -max(0,insetTop)-1）")
    C, B, IT, IB = 8000.0, 1000.0, 100.0, 80.0
    require(bottom_offset_y(IT) == -101 and max_offset_y(C, B, IT, IB) == 7080, "bottom=-101 max=7080")
    require(distance_from_bottom(-101, IT) == 0 and distance_from_top(-101, C, B, IT, IB) == 7181, "真实贴底 -101 距底 0 距顶 7181")
    require(distance_from_bottom(100, IT) == 201 and distance_from_top(100, C, B, IT, IB) == 6980, "offset=100 距底 201 距顶 6980")
    require(distance_from_top(7080, C, B, IT, IB) == 0 and distance_from_bottom(7080, IT) == 7181, "到顶距离")
    require(bottom_offset_y(0) == -1 and bottom_offset_y(-5) == -1 and bottom_offset_y(0.5) == -1.5
            and bottom_offset_y(98) == -99 and bottom_offset_y(100) == -101, "0/负 inset→-1，0.5→-1.5，98→-99，100→-101")
    require(clamped_offset(-1, C, B, 0, 60) == -1 and clamped_offset(-50, C, B, 0, 60) == -1
            and max_offset_y(200, 800, 0, 60) == -1, "insetTop=0 下界 -1")
    require(max_offset_y(200, 800, 120, 68) == -121 and distance_from_top(-121, 200, 800, 120, 68) == 0
            and pull_overscroll(-121, 200, 800, 120, 68) == 0, "短内容 inset=120 maxOffset=-121")
    require(pull_overscroll(7140, C, B, IT, IB) == 60 and pull_overscroll(7000, C, B, IT, IB) == 0
            and pull_overscroll(-50, 200, 800, 120, 68) == 71, "pullOverscroll 短内容 -50 越过 -121 为 71")
    require(clamped_offset(-500, C, B, IT, IB) == -101 and clamped_offset(9000, C, B, IT, IB) == 7080
            and clamped_offset(50, 200, 800, 120, 68) == -121 and clamped_offset(-300, 200, 800, 120, 68) == -121,
            "clampedOffset 下界 -101 / 短内容收敛 -121")
    pass_check("bottomOffsetY(-max(0,insetTop)-1: 0->-1, 100->-101, 120->-121) full geometry mirror")

    require_tokens(policy_src, [
        "static func bottomObstruction(rootHeight: CGFloat,",
        "let heightPart = max(0, columnHeight)",
        "guard rootHeight > 0.5, columnMinYInRoot >= 0, columnMinYInRoot < rootHeight else {",
        "return max(heightPart, max(0, legacyGap))",
        "return max(rootHeight - columnMinYInRoot, heightPart)",
    ], "bottomObstruction 源码")
    fx = bottom_obstruction(852, 754, 98, 64)
    require(fx == 98 and fx != 64 and 852 - fx - 19 < 754 + 4, "34pt 回归固定为 98")
    require(bottom_obstruction(852, 720, 98, 64) == 132 and bottom_obstruction(852, 794, 98, 58) == 98, "132 与乱序 98")
    require(bottom_obstruction(0, -1, 98, 64) == 98 and bottom_obstruction(852, -1, 0, 64) == 64
            and bottom_obstruction(0, -1, 0, 0) == 0 and bottom_obstruction(-10, -5, -20, -1) == 0, "兜底与负值")
    require(bottom_obstruction(0.5, 10, 98, 64) == 98 and bottom_obstruction(852, 852, 20, 64) == 64
            and bottom_obstruction(852, 700, 20, 10) == 152, "边界输入")
    pass_check("bottomObstruction numeric mirror (11 cases incl. 34pt regression and fallbacks)")

    require_tokens(policy_src, [
        "static func offsetAfterBottomInsetChange(oldOffsetY: CGFloat,",
        "oldInsetTop: CGFloat,", "newInsetTop: CGFloat,",
        "let safeOldInsetTop = max(0, oldInsetTop)", "let safeNewInsetTop = max(0, newInsetTop)",
        "let distanceBefore = distanceFromBottom(offsetY: oldOffsetY, insetTop: safeOldInsetTop)",
        "if isFollowing || distanceBefore <= bottomThreshold {",
        "proposed = bottomOffsetY(insetTop: safeNewInsetTop) + distanceBefore", "proposed = oldOffsetY",
        "return clampedOffset(proposed, contentHeight: contentHeight, boundsHeight: boundsHeight,",
    ], "offsetAfterBottomInsetChange 源码")
    tf = offset_after_bottom_inset_change(-65, 64, 98, 5000, 852, 68, True)
    require(tf == -99 and distance_from_bottom(tf, 98) == 0, "真实贴底 -65 (inset 64) → -99 (inset 98) 距底 0")
    tn = offset_after_bottom_inset_change(-55, 64, 98, 5000, 852, 68, False)
    require(tn == -89 and abs(distance_from_bottom(tn, 98) - 10.0) < 1e-9, "近底 +10：-55 → -89 距底仍 +10")
    tf_far = offset_after_bottom_inset_change(-65 + 500, 64, 98, 5000, 852, 68, True)
    require(tf_far == -99 + 500 and abs(distance_from_bottom(tf_far, 98) - 500.0) < 1e-9,
            "源码口径：isFollowing 分支保持 distanceBefore（bottomOffsetY(new) + distanceBefore）")
    require(offset_after_bottom_inset_change(500, 64, 98, 5000, 852, 68, False) == 500, "浏览中段不变")
    require(offset_after_bottom_inset_change(-40, 64, 98, 5000, 852, 68, False) == -74, "距底恰 25 (-40) 补偿到 -74")
    require(offset_after_bottom_inset_change(-39.5, 64, 98, 5000, 852, 68, False) == -39.5, "25.5 不补偿")
    require(offset_after_bottom_inset_change(-101, 100, 0, 5000, 852, 68, True) == -1
            and offset_after_bottom_inset_change(-1, 0, 100, 5000, 852, 68, True) == -101, "真实贴底 inset 0↔100 → -1/-101")
    cr = offset_after_bottom_inset_change(1200, 64, 900, 1000, 852, 68, False)
    require(cr == max_offset_y(1000, 852, 900, 68), "大 inset clamp")
    forbid_tokens(policy_code, ["shortContentTopInset", "bottomOffsetY(contentHeight:", "oldInsetBottom:"], "旧签名残留")
    forbid_tokens(vc_code + anchoring_code + scroll_code, ["shortContentTopInset", "oldInsetBottom:"], "容器调旧签名")
    pass_check("offsetAfterBottomInsetChange(oldInsetTop/newInsetTop) mirror + legacy signatures forbidden")

    require_tokens(policy_src, [
        "static func verticalScrollIndicatorInsets(bottomObstruction: CGFloat,", "headerInset: CGFloat,",
        "let top = max(0, bottomObstruction)", "let bottom = max(0, headerInset)",
        "guard boundsHeight > 0 else { return (top, bottom) }",
        "return (min(top, max(0, boundsHeight - bottom - minTrackLength)), bottom)",
    ], "indicator 源码")
    require(vertical_scroll_indicator_insets(98, 68, 852) == (98.0, 68.0), "indicator 常规 (98, 68)")
    vt = vertical_scroll_indicator_insets(350, 68, 390, 80)
    require(vt == (242.0, 68.0) and 390 - vt[0] - vt[1] == 80.0, "390 高夹紧 top=242 保 80 轨道")
    require(vertical_scroll_indicator_insets(-10, -20, 0) == (0.0, 0.0)
            and vertical_scroll_indicator_insets(98, 68, 0) == (98.0, 68.0), "indicator bounds=0/负值")
    pass_check("verticalScrollIndicatorInsets(bottomObstruction/headerInset) numeric mirror")

    require_tokens(policy_src, [
        "static func canApplySnapshot(isTracking: Bool,",
        "if isApplying || isTracking || isDragging { return false }",
        "if (isDecelerating || isJumping) && !force { return false }",
    ], "canApplySnapshot 源码")
    cnt = 0
    for t in (False, True):
        for d in (False, True):
            for dec in (False, True):
                for a in (False, True):
                    for j in (False, True):
                        for f in (False, True):
                            cnt += 1
                            exp = (not (a or t or d)) and (f or not (dec or j))
                            require(can_apply_snapshot(t, d, dec, a, j, f) == exp, "canApply 组合失败")
                            if t or d or a:
                                require(not can_apply_snapshot(t, d, dec, a, j, f), "t/d/a 恒 false")
    require(cnt == 64, "64 组合")
    pass_check("canApplySnapshot 64-combination mirror (tracking/dragging/applying always false even with force)")

    require_tokens(policy_src, [
        "static func isPureHistoryAppend(oldIDs: [String], newIDs: [String], chromeIDs: Set<String> = [\"hm-history-bar\"]) -> Bool",
        "guard !oldCore.isEmpty, newCore.count >= oldCore.count else { return false }",
        "return Array(newCore.prefix(oldCore.count)) == oldCore",
    ], "isPureHistoryAppend 源码")
    old = ["m3", "m2", "m1", "hm-history-bar"]
    require(is_pure_history_append(old, ["m3", "m2", "m1", "m0a", "m0b", "hm-history-bar"]), "尾部 append 为纯")
    require(not is_pure_history_append(old, ["m4", "m3", "m2", "m1", "hm-history-bar"]), "index0 新消息非纯 append")
    require(not is_pure_history_append(old, ["m2", "m3", "m1"]) and not is_pure_history_append(old, ["m3", "m2"])
            and not is_pure_history_append([], ["m1"]), "重排/删除/空旧列均非纯")
    require(is_pure_history_append(["m3", "m2"], ["m3", "m2", "m1", "hm-history-bar"]), "bar 移动忽略")
    pass_check("isPureHistoryAppend display-order mirror")

    require_tokens(policy_src, [
        "static func anchorRestoredOffset(offsetBefore: CGFloat,", "let proposed = offsetBefore - (newScreenMinY - oldScreenMinY)",
        "static func jumpOffsetY(currentOffset: CGFloat,", "let proposed = currentOffset + (topContentInset + headroom - convertedMinY)",
    ], "锚与跳转纯函数源码")
    r1 = anchor_restored_offset(1000, 200, 320, C, B, IT, IB)
    require(r1 == 880 and 320 + (r1 - 1000) == 200, "锚 +120 → offset -120")
    r2 = anchor_restored_offset(1000, 200, 140, C, B, IT, IB)
    require(r2 == 1060 and 140 + (r2 - 1000) == 200, "锚 -60 → offset +60")
    require(anchor_restored_offset(-80, 200, 400, C, B, IT, IB) == -101
            and anchor_restored_offset(7000, 200, 50, C, B, IT, IB) == 7080, "锚恢复双向 clamp（下界 -101）")
    j1 = jump_offset_y(500, 300, 56, C, B, IT, IB)
    require(j1 == 266 and 300 + (j1 - 500) == 66, "jump 266 且屏幕落 66")
    require(jump_offset_y(200, 1200, 56, C, B, IT, IB) == -101 and jump_offset_y(6900, -200, 56, C, B, IT, IB) == 7080,
            "jump 下界夹到 -101 / 上界夹到 7080（与更新后 XCTest 一致）")
    require(jump_offset_y(6900, 900, 56, C, B, IT, IB) == 6066, "按源码公式 6900+(66-900)=6066（区间内不夹紧）")
    pass_check("anchorRestoredOffset & jumpOffsetY mirror (sign correctness, clamps, self-consistency)")

    require_tokens(policy_src, [
        "guard Self.distanceFromBottom(m) > Self.bottomThreshold else { return nil }",
        "guard Self.distanceFromTop(m) <= Self.prefetchLookaheadScreens * m.boundsHeight else { return nil }",
    ], "预取跑道源码")
    # C=8000、maxOffset=7080 时 10 屏（10000pt）跑道边界在 offset=-2920：-2921 距顶 10001 在外，-2920 含等号，-2919.9 距顶 9999.9 在内。
    require(10 * B == 10000.0 and distance_from_top(-2921, C, B, IT, IB) > 10000.0
            and distance_from_top(-2920, C, B, IT, IB) <= 10000.0
            and distance_from_top(-2919.9, C, B, IT, IB) <= 10000.0, "10 屏跑道边界")
    pass_check("prefetchLookaheadScreens=10 top runway boundary mirror (10000.1 outside / 10000 inclusive / 9999.9 inside)")

    # ================= E. apply 钟控与阅读锚恢复 =================

    flush_fn = slice_code(vc_src, "func flushPendingConfiguration(", "func deduplicatedItems(")
    require_tokens(flush_fn, [
        "if !force, isProgrammaticScrollAnimating { return }",
        "guard HMChatScrollPolicy.canApplySnapshot(",
        "isTracking: tableView.isTracking,", "isDragging: tableView.isDragging,",
        "isDecelerating: tableView.isDecelerating,", "isApplying: isApplyingSnapshot,",
        "isJumping: isJumpScrolling,", "force: force",
        "applyConfigurationNow(pending, isInitialForSession: false, allowImmediateLayout: true)",
    ], "flushPendingConfiguration")
    require(flush_fn.index("guard isViewLoaded else { return }") < flush_fn.index("if !force, isProgrammaticScrollAnimating { return }")
            < flush_fn.index("guard HMChatScrollPolicy.canApplySnapshot(") < flush_fn.index("applyConfigurationNow(pending"),
            "程序化动画中被动 flush(!force) 直接 return 且先于 canApplySnapshot")
    upd_fn = slice_code(vc_src, "func update(configuration: HMChatListConfiguration,",
                        "func schedulePendingConfigurationFlush(")
    forbid_tokens(upd_fn, ["applyConfigurationNow(", "resetForSessionChange(", "layoutIfNeeded"], "update 不同步 apply/reset")
    require("self.flushPendingConfiguration(force: false)" in vc_code, "被动 flush 用 force: false")
    pass_check("VC.update schedules async flush; flushPendingConfiguration gated by canApplySnapshot")

    settle_fn = slice_code(scroll_src, "func settleUserScroll() {", "func scrollViewShouldScrollToTop(")
    require_tokens(settle_fn, [
        "guard isViewLoaded, !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating else { return }",
        "flushPendingConfiguration(force: false)", "execute(policy.handleSettled(", "performPendingHeightRechecks()",
    ], "settleUserScroll")
    end_drag = slice_code(scroll_src, "func scrollViewDidEndDragging(", "func scrollViewDidEndDecelerating(")
    require("guard !decelerate else { return }" in end_drag and "scheduleSettle()" in end_drag, "EndDragging scheduleSettle")
    require("func scrollViewDidEndDecelerating(" in scroll_code and "func scheduleSettle()" in scroll_code, "停稳回调齐全")
    will_drag = slice_code(scroll_src, "func scrollViewWillBeginDragging(", "func scrollViewDidScroll(")
    forbid_tokens(will_drag, ["flushPendingConfiguration", "applyConfigurationNow"], "开始拖动不 flush")
    require("tableView.cancelAccessibilityScroll()" in will_drag and "policy.handleDragBegan(" in will_drag, "dragBegan 动作")
    pass_check("settleUserScroll flushes only when idle; drag start never flushes pending snapshots")

    apply_now = slice_code(anchoring_src, "func applyConfigurationNow(", "func applySnapshotWithPositionRestore(")
    require_tokens(apply_now, [
        "guard configuration.sessionKey == currentSessionKey else { return }",
        "let isTrueAppend = orderedItems.count > oldItems.count",
        "&& HMChatScrollPolicy.isPureHistoryAppend(",
        "let preserveAnchor = !isInitialForSession && policy.mode == .browsing && !isTrueAppend",
        "applySnapshotWithPositionRestore(", "preserveAnchor: preserveAnchor,",
        "isInitialOrPin: isInitialForSession || hasPendingInitialPin,", "allowImmediateLayout: allowImmediateLayout",
    ], "applyConfigurationNow isTrueAppend/preserveAnchor")

    def preserve_anchor_m(init: bool, mode: str, old_l: list[str], new_l: list[str]) -> bool:
        is_true_append = len(new_l) > len(old_l) and is_pure_history_append(old_l, new_l)
        return (not init and mode == "browsing") and not is_true_append

    po, pn = ["m3", "m2", "hm-history-bar"], ["m3", "m2", "m1", "hm-history-bar"]
    require(preserve_anchor_m(False, "browsing", po, pn) is False, "真正尾部追加历史不捕获锚")
    require(is_pure_history_append(po, po) and preserve_anchor_m(False, "browsing", po, po) is True,
            "同 ID 同数量 reconfigure 虽满足前缀公式但 count 未增 → isTrueAppend=False → 捕获并恢复锚")
    require(preserve_anchor_m(False, "browsing", po, ["m2", "m3", "hm-history-bar"]) is True, "重排非纯 append 恢复锚")
    require(preserve_anchor_m(False, "browsing", po, ["m4", "m3", "m2", "hm-history-bar"]) is True, "底部新消息恢复锚")
    require(preserve_anchor_m(False, "following", po, ["m4", "m3", "m2"]) is False
            and preserve_anchor_m(True, "browsing", po, ["m4"]) is False, "following/initial 不捕获锚")
    pass_check("preserveAnchor uses isTrueAppend (count increased + pure append); same-ID reconfigure still restores anchor")

    apply_snap = slice_code(anchoring_src, "func applySnapshotWithPositionRestore(", "// MARK: - 行高自报告")
    require_tokens(apply_snap, [
        "let anchor = (preserveAnchor && allowImmediateLayout) ? capturePositionAnchor() : nil",
        "isApplyingSnapshot = true", "CATransaction.begin()", "dataSource.apply(snapshot, animatingDifferences: false)",
        "pinBottomNow()", "} else if let anchor {",
        "restorePositionAnchor(anchor)\n                tableView.layoutIfNeeded()\n                restorePositionAnchor(anchor)",
        "CATransaction.commit()", "isApplyingSnapshot = false",
        "if !pendingHeightRecheckItems.isEmpty {", "scheduleHeightRecheck()",
    ], "applySnapshotWithPositionRestore")
    forbid_tokens(apply_snap, ["preShift", "estimatedPrepend", "defer { isApplyingSnapshot"], "无 preShift/defer 顺序干扰")
    require(apply_snap.index("isApplyingSnapshot = true") < apply_snap.index("CATransaction.commit()")
            < apply_snap.index("isApplyingSnapshot = false") < apply_snap.index("scheduleHeightRecheck()"),
            "commit 后先复位 isApplyingSnapshot 再 scheduleHeightRecheck（避免重试被自身标志拦截）")
    pass_check("applySnapshotWithPositionRestore commits -> resets isApplyingSnapshot -> schedules height recheck")

    cap_fn = slice_code(anchoring_src, "func capturePositionAnchor() -> HMChatPositionAnchor? {", "func restorePositionAnchor(")
    rest_fn = slice_code(anchoring_src, "func restorePositionAnchor(", "// MARK: - 配置应用")
    row_min_fn = slice_code(anchoring_src, "func rowScreenMinY(", "// MARK: - 阅读锚捕获与恢复")
    require("return tableView.convert(tableView.rectForRow(at: indexPath), to: view).minY" in row_min_fn, "rowScreenMinY convert")
    require_tokens(cap_fn, ["let frame = tableView.convert(tableView.rectForRow(at: indexPath), to: view)",
                            "HMChatPositionAnchor.Candidate(item: chosen.0, oldMinY: chosen.1.minY)"], "capturePositionAnchor")
    require_tokens(rest_fn, ["anchor.resolved(using: rowScreenMinY(forItem:))", "HMChatScrollPolicy.anchorRestoredOffset(",
                             "moveOffset(to: target)"], "restorePositionAnchor")
    pass_check("capture/restorePositionAnchor use convert(rectForRow, to: view) and anchorRestoredOffset")

    pin_now = slice_code(scroll_src, "func pinBottomNow() {", "/// 非布局回调入口")
    forbid_tokens(pin_now, ["layoutIfNeeded"], "pinBottomNow 无 layoutIfNeeded")
    require("moveOffset(to: bottomOffsetY())" in pin_now, "pinBottomNow 写到 bottomOffsetY")
    lp = slice_code(scroll_src, "func layoutAndPinBottom() {", "func handleAsyncLayoutFollowUp()")
    require(lp.index("tableView.layoutIfNeeded()") < lp.index("pinBottomNow()"), "layoutAndPinBottom 先 layout")
    rev = slice_code(scroll_src, "func startInitialBottomReveal() {", "// MARK: - 轮次跳转")
    require_tokens(rev, [
        "guard isViewLoaded, tableView.bounds.height > 0 else { return }",
        "initialPinTask = Task { @MainActor [weak self] in", "for pass in 0..<5",
        "try await Task.sleep(for: .milliseconds(40))", "self.sessionChangeGeneration == generation",
        "self.tableView.layoutIfNeeded()", "self.applyBottomObstructionImmediately()", "self.pinBottomNow()",
    ], "startInitialBottomReveal")
    require(rev.index("guard isViewLoaded, tableView.bounds.height > 0 else { return }") < rev.index("initialPinTask = Task"),
            "bounds 守卫在 Task 前")
    pass_check("pinBottomNow pure offset; startInitialBottomReveal bounds guard + async generation 40ms convergence")

    # ================= F. 崩溃修复 / 会话 / 命令 / VoiceOver / 状态栏 =================

    apply_bot = slice_code(vc_src, "func applyBottomObstructionImmediately() {", "// MARK: - 会话重置")
    require_tokens(apply_bot, [
        "let targetInsetTop = max(0, config.bottomObstruction)", "let targetInsetBottom = headerContentInset()",
        "bottomObstruction: targetInsetTop,", "headerInset: targetInsetBottom,",
        "let targetOffset: CGFloat? = {", "HMChatScrollPolicy.offsetAfterBottomInsetChange(",
        "oldInsetTop: inset.top,", "newInsetTop: targetInsetTop,", "insetBottom: targetInsetBottom,",
        "self.isUpdatingInsets = true", "self.tableView.verticalScrollIndicatorInsets = targetIndicator",
        "self.isUpdatingInsets = false", "if let targetOffset {", "self.moveOffset(to: targetOffset)",
        "self.tableView.setNeedsLayout()", "CATransaction.commit()",
        "if (topChanged || bottomChanged), lastAppliedItems.contains(.emptyState) {",
        "scheduleLayoutFollowUp()",
    ], "applyBottomObstructionImmediately")
    forbid_tokens(apply_bot, ["layoutIfNeeded"], "applyBottomObstructionImmediately 禁 layoutIfNeeded")
    require(apply_bot.index("CATransaction.commit()")
            < apply_bot.index("if (topChanged || bottomChanged), lastAppliedItems.contains(.emptyState)")
            < apply_bot.index("scheduleLayoutFollowUp()"),
            "inset 变化且含空态时在 commit 后异步 scheduleLayoutFollowUp 重算 minHeight（自身仍不 layoutIfNeeded）")
    require(apply_bot.index("let targetOffset: CGFloat? = {") < apply_bot.index("self.tableView.contentInset = UIEdgeInsets(")
            < apply_bot.index("self.tableView.verticalScrollIndicatorInsets = targetIndicator")
            < apply_bot.index("self.moveOffset(to: targetOffset)") < apply_bot.index("self.tableView.setNeedsLayout()"),
            "决策 → inset → indicator → offset → setNeedsLayout 顺序")
    require("max(0, config.topContentInset + config.topPaddingConstant)" in vc_code, "headerContentInset 公式")
    pass_check("applyBottomObstructionImmediately has 0 layoutIfNeeded, top=obstruction / bottom=header inset mapping")

    layout_sub = slice_code(vc_src, "override func viewDidLayoutSubviews() {", "func scheduleLayoutFollowUp()")
    require_tokens(layout_sub, ["tableView.bounds = CGRect(origin: tableView.bounds.origin, size: view.bounds.size)",
                                "tableView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)", "scheduleLayoutFollowUp()"],
                   "viewDidLayoutSubviews")
    forbid_tokens(layout_sub, ["layoutIfNeeded", "moveOffset", "pinBottom", "setContentOffset", "executeExternalCommand",
                               "applyConfigurationNow", "resetForSessionChange"], "布局回调禁止命令/强制布局")
    follow_up = slice_code(vc_src, "func scheduleLayoutFollowUp() {", "func configureDataSource()")
    require_tokens(follow_up, ["guard !layoutFollowUpScheduled else { return }", "DispatchQueue.main.async { [weak self] in",
                               "self.handleAsyncLayoutFollowUp()"], "scheduleLayoutFollowUp")
    forbid_tokens(follow_up, ["layoutIfNeeded", "moveOffset"], "调度函数不直接 layout/offset")
    async_follow = slice_code(scroll_src, "func handleAsyncLayoutFollowUp() {", "func makeScrollMetrics(")
    require_tokens(async_follow, [
        "lastAppliedItems.contains(.emptyState)",
        "if hasPendingInitialPin, tableView.bounds.height > 0 {", "startInitialBottomReveal()",
        "if policy.mode == .following, !isUserScrollingActive, !isJumpScrolling, !isProgrammaticScrollAnimating {",
        "} else if !isUserScrollingActive, !isJumpScrolling, !isProgrammaticScrollAnimating {",
        "layoutAndPinBottom()",
    ], "handleAsyncLayoutFollowUp 空态 recheck 与浏览排除 programmatic")
    require_tokens(async_follow, [
        "var snapshot = dataSource.snapshot()",
        "if snapshot.indexOfItem(.emptyState) != nil {",
        "snapshot.reconfigureItems([.emptyState])",
        "applySnapshotWithPositionRestore(",
        "preserveAnchor: false,",
        "allowImmediateLayout: true",
    ], "空态 minHeight diffable reconfigureItems + apply 路径")
    forbid_tokens(async_follow, ["tableView.reconfigureRows", "reloadRows("], "空态分支禁止直接行操作")
    pass_check("viewDidLayoutSubviews only bounds/center; emptyState follow-up uses diffable reconfigureItems + apply")

    upd_vc = slice_code(bridge_src, "func updateUIViewController(_ uiViewController: HMChatListViewController",
                        "private func resolvedCallbacks()")
    require_tokens(upd_vc, [
        "uiViewController.update(configuration: configuration,",
        "if let request = commandRequest, request.serial != uiViewController.lastHandledCommandSerial {",
        "uiViewController.lastHandledCommandSerial = request.serial",
        "let commandSessionKey = configuration.sessionKey",
        "let commandGeneration = uiViewController.sessionChangeGeneration",
        "DispatchQueue.main.async { [weak uiViewController] in",
        "uiViewController?.executeExternalCommand(",
        "expectedSessionKey: commandSessionKey,", "expectedGeneration: commandGeneration",
    ], "Bridge updateUIViewController")
    forbid_tokens(upd_vc, ["uiViewController.executeExternalCommand(", "resetForSessionChange(",
                           "applyConfigurationNow(", "layoutIfNeeded"], "Bridge 不得同步执行命令/apply/reset")
    require(upd_vc.index("uiViewController.lastHandledCommandSerial = request.serial") < upd_vc.index("DispatchQueue.main.async")
            < upd_vc.index("uiViewController?.executeExternalCommand("), "serial 先记再 async")
    pass_check("Bridge updateUIViewController serial-first async command carrying sessionKey + generation snapshots")

    exec_ext = slice_code(scroll_src, "func executeExternalCommand(", "func requestScrollToBottom(")
    require_tokens(exec_ext, [
        "expectedSessionKey: String? = nil,", "expectedGeneration: Int? = nil) {",
        "if let expectedGeneration, sessionChangeGeneration != expectedGeneration {", "return",
        "if let expectedSessionKey {", "let targetSession = requestedSessionKey ?? currentSessionKey",
        "guard targetSession == expectedSessionKey else { return }",
        "if requestedSessionKey != currentSessionKey {", "commitPendingSessionSwitchIfNeeded()",
        "flushPendingConfiguration(force: true)",
    ], "executeExternalCommand 守卫")
    require(exec_ext.index("sessionChangeGeneration != expectedGeneration")
            < exec_ext.index("guard targetSession == expectedSessionKey")
            < exec_ext.index("commitPendingSessionSwitchIfNeeded()") < exec_ext.index("flushPendingConfiguration(force: true)"),
            "先 generation/会话守卫，再提交切会话与 force flush")
    # 数值镜像：A→B→A generation 变了，即便 expectedSessionKey=A 也拒绝；同代切到 B 也拒绝；同代同会话放行
    require(not command_session_guard_ok("A", 1, 3, "A", "A"), "A->B->A generation 变化必须丢弃旧命令")
    require(not command_session_guard_ok("A", 2, 2, "B", "B"), "目标会话已变 B 丢弃 expected=A 命令")
    require(command_session_guard_ok("A", 2, 2, "A", "A") and command_session_guard_ok(None, 2, 2, "A", "A"), "匹配放行")
    jump_fn = slice_code(scroll_src, "func performJump(", "func interruptJumpForUser()")
    require(jump_fn.count("indexPath.section < self.tableView.numberOfSections") >= 2 and "for _ in 0..<3" in jump_fn,
            "jump 初定位与 3 拍稳定均校验 section 边界")
    pass_check("executeExternalCommand expectedGeneration/expectedSessionKey drop stale A->B->A commands; jump section guards")

    sched_sw = slice_code(vc_src, "func scheduleSessionSwitchCommit() {", "/// 在 main 异步拍（非 SwiftUI 更新栈）")
    commit_sw = slice_code(vc_src, "func commitPendingSessionSwitchIfNeeded() {", "func flushPendingConfiguration(")
    require_tokens(sched_sw, ["guard !sessionSwitchScheduled else { return }", "DispatchQueue.main.async { [weak self] in",
                              "self.commitPendingSessionSwitchIfNeeded()"], "scheduleSessionSwitchCommit")
    forbid_tokens(sched_sw, ["resetForSessionChange(to:", "applyConfigurationNow("], "调度本身不同步 reset")
    require_tokens(commit_sw, [
        "guard let pending = pendingConfiguration, pending.sessionKey == requestedSessionKey else { return }",
        "resetForSessionChange(to: pending.sessionKey)",
        "applyConfigurationNow(pending, isInitialForSession: true, allowImmediateLayout: true)",
    ], "commitPendingSessionSwitchIfNeeded")
    require(vc_code.count("func resetForSessionChange(to newSessionKey: String)") == 1
            and vc_code.count("resetForSessionChange(to:") == 1, "resetForSessionChange(to:) 全 VC 仅 commit 一处调用")
    reset_fn = slice_code(vc_src, "func resetForSessionChange(to newSessionKey: String) {", "func handleWillEnterForeground()")
    require("moveOffset(to: bottomOffsetY())" in reset_fn and "applyBottomObstructionImmediately()" in reset_fn,
            "reset 用 bottomOffsetY() 贴底（insetTop>0 时即 -insetTop-1）")
    require("tableView.cancelAccessibilityScroll()" in reset_fn
            and reset_fn.index("tableView.cancelAccessibilityScroll()") < reset_fn.index("dataSource.apply(emptySnapshot"),
            "resetForSessionChange 先取消无障碍滚动状态")
    forbid_tokens(reset_fn, ["moveOffset(to: -tableView.contentInset.top)", "layoutIfNeeded"], "reset 不用旧 -insetTop/不 layout")
    pass_check("session switch commits only in main.async commit; reset moves to bottomOffsetY() without layoutIfNeeded")

    flipped_cls = slice_between(vc_src, "final class HMChatFlippedTableView: UITableView", "@MainActor")
    fc_code = strip_line_comments(flipped_cls)
    require_tokens(fc_code, [
        "override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {",
        "guard pageHeight > 0 else { return false }", "case .up:", "delta = pageHeight", "case .down:", "delta = -pageHeight",
        "return super.accessibilityScroll(direction)",
        "let newestOffset = HMChatScrollPolicy.bottomOffsetY(insetTop: contentInset.top)",
        "let oldestOffset = max(newestOffset, contentSize.height + contentInset.bottom - bounds.height)",
        "let target = min(max(contentOffset.y + delta, newestOffset), oldestOffset)",
        "if abs(target - contentOffset.y) < 1 {",
        "UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatus)",
        "return true", "isAccessibilityScrolling = true", "onAccessibilityPageScrollStart?()",
        "setContentOffset(CGPoint(x: contentOffset.x, y: target), animated: true)",
        "deadline: .now() + 0.55", "self.isAccessibilityScrolling, self.accessibilityScrollToken == token",
        "func cancelAccessibilityScroll() {",
    ], "accessibilityScroll 冻结版")
    ep_block = slice_between(fc_code, "if abs(target - contentOffset.y) < 1 {", "isAccessibilityScrolling = true")
    require_tokens(ep_block, ["UIAccessibility.post(notification: .pageScrolled, argument: accessibilityPageStatus)", "return true"],
                   "端点仅播报并返回 true")
    forbid_tokens(ep_block, ["accessibilityScrollDidEnd()", "isAccessibilityScrolling = true", "onAccessibilityPageScrollStart"],
                  "VO 空页/端点无副作用（不触发 start/didEnd 回调、不动 initial pin/followBottom）")
    require(fc_code.index("if abs(target - contentOffset.y) < 1 {") < fc_code.index("isAccessibilityScrolling = true")
            < fc_code.index("onAccessibilityPageScrollStart?()"), "端点早退在设置 isAccessibilityScrolling/start 之前")
    pass_check("accessibilityScroll endpoint consumes with pageScrolled only (no initial-pin cancel / followBottom side effect)")

    def mirror_vo(offset_y, direction, bh, it, ib, ch):
        ph = bh - it - ib
        if ph <= 0:
            return ("none", offset_y, False, False)
        if direction == "up":
            delta = ph
        elif direction == "down":
            delta = -ph
        else:
            return ("super", offset_y, False, False)
        newest = bottom_offset_y(it)
        oldest = max(newest, ch + ib - bh)
        target = min(max(offset_y + delta, newest), oldest)
        if abs(target - offset_y) < 1:
            return ("endpoint-broadcast", offset_y, True, False)  # 不改 isAccessibilityScrolling / 不调 start
        return ("animate", target, True, True)

    def mirror_vo_page(offset_y, bh, it, ib):
        ph = bh - it - ib
        if ph <= 0:
            return 1
        return int(math.ceil(max(0.0, offset_y - bottom_offset_y(it)) / ph)) + 1

    BH, IT_A, IB_A, CH_A = 852.0, 98.0, 54.0, 3000.0
    r = mirror_vo(-99, "up", BH, IT_A, IB_A, CH_A)
    require(r == ("animate", 601.0, True, True), f"up +700: -99 -> 601 (bottomOffsetY=-insetTop-1): {r}")
    r = mirror_vo(601, "down", BH, IT_A, IB_A, CH_A)
    require(r == ("animate", -99.0, True, True), "down -700: 601 -> -99")
    r = mirror_vo(2202, "up", BH, IT_A, IB_A, CH_A)
    require(r == ("endpoint-broadcast", 2202.0, True, False), "顶/老端点无副作用消费返回 true")
    r = mirror_vo(-99, "down", BH, IT_A, IB_A, CH_A)
    require(r == ("endpoint-broadcast", -99.0, True, False), "底端点 -99 无副作用消费")
    require(mirror_vo_page(-99, BH, IT_A, IB_A) == 1 and mirror_vo_page(601, BH, IT_A, IB_A) == 2
            and mirror_vo_page(602, BH, IT_A, IB_A) == 3, "页码 ceil 公式（相对 -99 底点）")
    end_part = slice_code(vc_src, "func accessibilityScrollDidEnd() {", "func cancelAccessibilityScroll()")
    require("guard isAccessibilityScrolling else { return }" in end_part
            and ".pageScrolled" in end_part and "isAccessibilityScrolling = false" in end_part, "didEnd 清理并播报")
    pass_check("VoiceOver page math & endpoint no-side-effect mirror (up=+700, down=-700, clamp, ceil page label)")

    stt = slice_code(scroll_src, "func scrollViewShouldScrollToTop(", "func scrollViewDidChangeAdjustedContentInset(")
    require_tokens(stt, [
        "if isJumpScrolling {", "interruptJumpForUser()", "tableView.cancelAccessibilityScroll()",
        "let targetY = maxContentOffsetY()", "self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: targetY)",
        "self.scheduleSettle()", "return false",
    ], "scrollViewShouldScrollToTop")
    forbid_tokens(stt, ["-insetTop", "-tableView.contentInset.top"], "不得滚到 -insetTop")
    require(stt.index("interruptJumpForUser()") < stt.index("tableView.cancelAccessibilityScroll()")
            < stt.index("let targetY = maxContentOffsetY()") < stt.index("return false"), "先打断跳转/取消 VO 再滚到视觉顶")
    pass_check("scrollViewShouldScrollToTop interrupts jump, cancels VO scroll, animates to maxContentOffsetY(), returns false")

    # ================= G. 行高重核与闲置 reload =================

    rep_h = slice_code(anchoring_src, "func noteReportedRowHeight(", "func scheduleHeightRecheck()")
    require_tokens(rep_h, [
        "guard height > 0.5, let item = cell.representedItem, isViewLoaded else { return }",
        "dataSource.itemIdentifier(for: indexPath) == item else { return }",
        "cell.lastReportedHeight = height", "guard abs(tableRowHeight - height) > 0.5 else {",
        "cell.lastHeightRecheckValue = height", "guard abs(cell.lastHeightRecheckValue - height) > 0.5 else { return }",
        "pendingHeightRecheckItems.insert(item)", "if !isApplyingSnapshot, !isUpdatingRowHeights {", "scheduleHeightRecheck()",
    ], "noteReportedRowHeight")
    sched_hr = slice_code(anchoring_src, "func scheduleHeightRecheck() {", "func performPendingHeightRechecks()")
    require("DispatchQueue.main.async { [weak self] in" in sched_hr and "self.performPendingHeightRechecks()" in sched_hr,
            "scheduleHeightRecheck 异步执行")
    pass_check("noteReportedRowHeight identity + lastHeightRecheckValue loop guard + main.async scheduling")

    recheck = slice_code(anchoring_src, "func performPendingHeightRechecks() {", "func scheduleHeightRecheckRetry(")
    require_tokens(recheck, [
        "guard isViewLoaded, !pendingHeightRecheckItems.isEmpty else { return }",
        "if isApplyingSnapshot || isUpdatingRowHeights {", "scheduleHeightRecheckRetry(delayMs: 120)",
        "if isUserScrollingActive || tableView.isTracking || isJumpScrolling",
        "|| isProgrammaticScrollAnimating || pendingConfiguration != nil {",
        "scheduleHeightRecheckRetry(delayMs: 180)", "let minInterval: CFTimeInterval = 0.08",
        "var targetItems: [HMChatListItem] = []", "targetItems.append(item)",
        "cell?.lastHeightRecheckValue = reported", "pendingHeightRecheckItems.removeAll()",
        "guard !targetItems.isEmpty else { return }",
        "let existing = targetItems.filter { snapshot.indexOfItem($0) != nil }",
        "snapshot.reconfigureItems(existing)",
        "let preserve = policy.mode == .browsing", "isUpdatingRowHeights = true",
        "applySnapshotWithPositionRestore(", "preserveAnchor: preserve,", "allowImmediateLayout: true",
        "isUpdatingRowHeights = false",
        "hosted.lastHeightRecheckValue = max(height, hosted.lastReportedHeight)",
    ], "performPendingHeightRechecks diffable 重核")
    forbid_tokens(recheck, [
        "reloadData", "snapshot.reloadItems", "targetPaths", "reconfigureRows", "reloadRows",
        "self.pinBottomNow()", "restorePositionAnchor(",
    ], "重核必须走 snapshot.reconfigureItems + applySnapshotWithPositionRestore，不直接操作行/offset")
    forbid_tokens(vc_code + anchoring_code + scroll_code, ["performBatchUpdates"], "不得 performBatchUpdates")
    require(recheck.index("if isUserScrollingActive || tableView.isTracking")
            < recheck.index("snapshot.reconfigureItems(existing)")
            < recheck.index("isUpdatingRowHeights = true")
            < recheck.index("applySnapshotWithPositionRestore(")
            < recheck.index("isUpdatingRowHeights = false")
            < recheck.index("hosted.lastHeightRecheckValue = max(height, hosted.lastReportedHeight)"),
            "顺序：空闲守卫 → 组 snapshot reconfigureItems → 置 isUpdatingRowHeights → apply → 清标志 → 回填防重值")
    pass_check("performPendingHeightRechecks diffable snapshot.reconfigureItems(existing) + apply + lastHeightRecheckValue guard")

    # 全容器（VC 主文件 + ScrollEngine + Anchoring 两个扩展）反向 forbid 直接行操作（build 141 P0 防 NSAssertion）
    all_container_code = "\n".join([vc_code, scroll_code, anchoring_code])
    forbid_tokens(all_container_code, [
        "tableView.reconfigureRows(", "reconfigureRows(at:", "reloadRows(at:", ".reconfigureRows(",
    ], "UITableViewDiffableDataSource 禁止直接调 tableView.reconfigureRows / reloadRows(at:)（真机 NSAssertion 崩溃）")
    pass_check("diffable-only invariant: zero direct tableView.reconfigureRows / reloadRows(at:) across VC and extensions")

    require_tokens(policy_src, [
        "static func shouldRunIdleRepaint(isUserScrollingActive: Bool,", "hasDeferredApply: Bool = false",
        "!isUserScrollingActive", "&& !isProgrammaticScrollAnimating", "&& !isJumping", "&& !hasDeferredApply",
    ], "shouldRunIdleRepaint")
    n_c = 0
    for a in (False, True):
        for b in (False, True):
            for c in (False, True):
                for d in (False, True):
                    n_c += 1
                    require(should_run_idle_repaint(a, b, c, d) == (not (a or b or c or d)), "idle 16 组合")
    require(n_c == 16, "16 组合")
    pass_check("shouldRunIdleRepaint(...hasDeferredApply:) 16-combination mirror")

    idle_fn = slice_code(anchoring_src, "func performIdleRepaint() {", "func cellIsPresentingSheet(")
    require_tokens(idle_fn, [
        "guard isViewLoaded, !isApplyingSnapshot, !isUpdatingRowHeights else { return }",
        "guard HMChatScrollPolicy.shouldRunIdleRepaint(",
        "hasDeferredApply: pendingConfiguration != nil || tableView.isTracking",
        "recentlyReconfiguredAt = recentlyReconfiguredAt.mapValues { _ in now }", "scheduleIdleRepaint(delay: 0.45)",
        "recentlyReconfiguredAt = recentlyReconfiguredAt.filter { now - $0.value < 2.0 }",
        "applySnapshotWithPositionRestore(", "preserveAnchor: policy.mode == .browsing,",
    ], "performIdleRepaint")
    forbid_tokens(idle_fn, ["pendingPrepend", "rowHeightCache", "applyPreservingPosition"], "idle 旧残留")
    sched_idle = slice_between(anchoring_src, "func scheduleIdleRepaint(delay: TimeInterval = 0.6) {", "func performIdleRepaint()")
    require("Task.sleep(for: .milliseconds(Int(delay * 1000)))" in sched_idle, "scheduleIdleRepaint sleep")
    pass_check("performIdleRepaint guarded by shouldRunIdleRepaint(hasDeferredApply:) with 0.45s TTL-refresh retry")

    diff_eq = slice_code(bridge_src, "func isEqual(to other: HMChatRowDiffToken?) -> Bool {", "\n    }\n}")
    require_tokens(diff_eq, ["guard let other else { return false }", "if self === other { return true }",
                             "return compare(other.box)"], "diff token self")
    forbid_tokens(bridge_src, ["rowHeightCache", "layoutEpoch", "heightCacheInvalidationPublisher", "import Combine"],
                  "Bridge 无缓存/epoch")
    pass_check("HMChatRowDiffToken.isEqual self short-circuit and clean Bridge config")

    # 热修守卫补充 1：reportScrollingStateIfNeeded 含跳转态；requestScrollToBottom 先打断跳转
    rep_scroll = slice_code(scroll_src, "func reportScrollingStateIfNeeded() {", "// MARK: - 外部一次性命令")
    require("let active = isUserScrollingActive || isProgrammaticScrollAnimating || isJumpScrolling" in rep_scroll,
            "isJumpScrolling 期间也上报 isScrolling=true")
    req_bottom = slice_code(scroll_src, "func requestScrollToBottom(animated: Bool) {", "func animateToBottom()")
    require_tokens(req_bottom, [
        "if isJumpScrolling {", "interruptJumpForUser()", "policy.resumeFollowFromButton(", "layoutAndPinBottom()",
    ], "requestScrollToBottom 先打断跳转")
    require(req_bottom.index("interruptJumpForUser()") < req_bottom.index("policy.resumeFollowFromButton(")
            < req_bottom.index("layoutAndPinBottom()"), "先 interruptJump 再恢复跟随并贴底")
    pass_check("reportScrollingStateIfNeeded includes isJumpScrolling; requestScrollToBottom interrupts active jump first")

    # 热修守卫补充 2：handleUIKitJumpTask chosen != target 归一化 binding 后 return（新 task 重解析只发一次命令）
    jump_task = slice_code(uikit_view, "internal func handleUIKitJumpTask() async {",
                           "/// 与旧 resolvedTurnUserAnchor 同口径")
    require_tokens(jump_task, [
        "guard let target = jumpMessageID?.wrappedValue, !Task.isCancelled else { return }",
        "let sessionAtStart = sessionKey",
        "guard sessionKey == sessionAtStart, jumpMessageID?.wrappedValue == target else { return }",
        "if chosen != target {",
        "jumpMessageID?.wrappedValue = chosen",
        "followBottom = false",
        "sendUIKitCommand(.jumpToMessage(chosen))",
    ], "handleUIKitJumpTask 归一化 binding")
    require(jump_task.count("sendUIKitCommand(") == 1, "handleUIKitJumpTask 内发送跳转命令仅一处")
    i_chosen_if = jump_task.index("if chosen != target {")
    i_rebind = jump_task.index("jumpMessageID?.wrappedValue = chosen", i_chosen_if)
    i_ret_after_rebind = jump_task.index("return", i_rebind)
    i_send = jump_task.index("sendUIKitCommand(.jumpToMessage(chosen))")
    require(i_chosen_if < i_rebind < i_ret_after_rebind < i_send,
            "chosen != target 先改 binding=chosen 并 return，由新 .task(id:) 重解析后再发唯一一次 jump 命令")
    pass_check("handleUIKitJumpTask normalizes binding to chosen and returns (re-triggers task to send jump once)")

    # ================= H. 测试与文件行数约束 =================

    key_tests = (
        "testFlippedDistanceFromBottomAndTop", "testMaxOffsetShortContentEqualsBottomOffset",
        "testZeroInsetBottomOffsetKeepsStatusBarTapExit", "testOffsetAfterBottomInsetChangeFlippedSign",
        "testVerticalScrollIndicatorInsetsFlipped", "testCanApplySnapshotNeverDuringTrackingOrDragging",
        "testCanApplySnapshotConservativeDecelerationAndJumpGating", "testPureHistoryAppendClassifierDisplayOrder",
        "testAnchorRestoredOffsetSignAndClamping", "testJumpOffsetYFormulaAndConvertSign",
        "testBottomObstructionSameSpaceAndFallbacks", "testTopGapForItemChronologicalContractPreserved",
        "testShouldRunIdleRepaintExhaustiveCombinations",
    )
    for name in key_tests:
        require(f"func {name}()" in tests_src, f"缺测试 {name}")
    forbid_tokens(tests_src, ["func testCachedRowHeightReuseRules", "shouldReuseCachedRowHeight",
                              "func testShortContentBottomNeverCrossesBottomInsetBoundary"], "PolicyTests 旧测试残留")
    pass_check(f"HMChatTimelinePolicyTests contains {len(key_tests)} key build 140 flipped test methods")

    policy_test_count = len(re.findall(r"(?m)^\s*func test\w*\s*\(", tests_src))
    require(policy_test_count == 47, f"PolicyTests 应 47 例，实际 {policy_test_count}")
    test_files = sorted(f for f in os.listdir(TESTS) if f.endswith(".swift"))
    require(len(test_files) == 20, f"应 20 个测试文件，实际 {len(test_files)}")
    total_tests = sum(len(re.findall(r"(?m)^\s*func test\w*\s*\(", read_text(os.path.join(TESTS, f))))
                      for f in test_files)
    require(total_tests == 368, f"全库应 368 例，实际 {total_tests}")
    pass_check(f"Test counts verified: HMChatTimelinePolicyTests=47, HarnessMobileTests=368 ({len(test_files)} files)")

    related_names = [
        "ChatView.swift", "ChatView+UIKitTimeline.swift", "ChatTimelineRowView.swift", "HMChatHostingCell.swift",
        "HMChatListViewController.swift", "HMChatListViewController+ScrollEngine.swift",
        "HMChatListViewController+Anchoring.swift", "HMChatTimelineListBridge.swift", "HMChatTimelinePolicy.swift",
    ]
    line_report = []
    for name in related_names:
        n = len(read_text(os.path.join(HM, name)).splitlines())
        require(n < MAX_SWIFT_LINES, f"{name} {n} 行 >=1200")
        line_report.append(f"{name}={n}")
    t_lines = len(tests_src.splitlines())
    require(t_lines < MAX_SWIFT_LINES, "PolicyTests 行数超限")
    line_report.append(f"HMChatTimelinePolicyTests.swift={t_lines}")
    self_lines = len(read_text(os.path.abspath(__file__)).splitlines())
    require(self_lines < MAX_SWIFT_LINES, f"脚本自身 {self_lines} 行 >=1200")
    require(38 <= CHECK_COUNT + 1 <= 55, f"最终 checks 数应落在 [38, 55] 区间，实际 {CHECK_COUNT + 1}")
    pass_check(f"10 Swift files + replay itself ({self_lines} lines) all < 1200: " + ", ".join(line_report))

    print(f"Timeline stability replay summary: {CHECK_COUNT} checks passed (build 141 flipped UIKit fallback path retained in build 146), "
          f"HMChatTimelinePolicyTests={policy_test_count}, HarnessMobileTests={total_tests}, "
          f"all 10 Swift files and script < {MAX_SWIFT_LINES} lines")
    print("ALL TIMELINE STABILITY REPLAY CHECKS PASSED")


if __name__ == "__main__":
    main()
