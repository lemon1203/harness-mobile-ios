#!/usr/bin/env python3
"""build 135 perf replay: root drawer interactive drag + root sheet swipe-down dismissal.

Pins the two build-135 performance fixes (user 2027-01-01 12:48 device feedback #3/#4):

#4 half-page drawer drag (HMHalfDrawerContainer.swift)
  - per-drag-frame progress only reaches two lightweight layers whose hosted subtree is wrapped in an
    Equatable reference box (`HMDrawerHosted`): layer body re-evaluation (progress/activeDrag) must NOT
    re-evaluate `HMDrawerHostingView`, so `updateUIViewController` -> `host.rootView = root` and
    `keyboardContainer.update` -> `syncDrawerState` -> `resetOverlap`/`layoutIfNeeded` never run per frame
    (previously: whole drawer list + chat tree re-diffed every frame, and with the keyboard up the chat
    hosting frame was reset + laid out every frame);
  - `@GestureState dragActive` + the drawer DragGesture live in the child `HMDrawerSurface`, not in the
    root `HMHalfDrawerContainer` body: drag start/end no longer rebuild both host boxes (no double
    `rootView` reset + `keyboardContainer.update` at the exact drag begin/end);
  - during a horizontal drag the two host controllers' UIScrollViews are temporarily scroll-disabled
    (`HMDrawerScrollGate`, registered on `HMDrawerMotionModel`): the underlying chat timeline / drawer
    list pan no longer recognizes alongside the drawer DragGesture (no double scroll, no spurious
    "drag dismisses keyboard" + keyboard-overlap reset mid-drag); restored on finish/cancel/reset;
  - keyboard container: `syncDrawerState` only relayouts when there is an overlap/tracking to reset,
    and while the drawer owns the keyboard a tracked chat keyboard hides with the normal animation
    instead of an immediate frame jump;
  - gesture semantics unchanged: minimumDistance 8, left-edge 28pt when closed, horizontal dominance
    guard in both onChanged/updating, release commit rule (predicted +/-0.8W else progress >= 0.5).

#3 root sheets swipe-down dismissal (HMRootSheetHost.swift + RemoteAddWorkspaceSheet.swift)
  - `reportedPresented` moved from `@State` into a non-observable `HMRootSheetRuntime` box held by
    `@State`: the dismissal-commit frame only writes the box -> zero host body re-evaluation, so the
    add-workspace sheet content is not rebuilt while the dismiss animation starts;
  - add-workspace dismissal gets a live `HMRootSheetDismissFlag` (new flag per presentation, set on the
    dismissal-commit frame): in-flight directory requests/creation stop writing @State once dismissal
    begins, so no mid-animation body re-layout;
  - lines sheet still gets `isDismissing: linesDismissing` + `presentedLinesProfileID` continuity, and
    presence/dismiss callbacks are unchanged.
"""
from __future__ import annotations

import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
HM = os.path.join(ROOT, "HarnessMobile")
DRAWER = os.path.join(HM, "Root", "HMHalfDrawerContainer.swift")
SHEET_HOST = os.path.join(HM, "Root", "HMRootSheetHost.swift")
ADD_SHEET = os.path.join(HM, "RemoteAddWorkspaceSheet.swift")
MAX_FILE_LINES = 1200

passed = 0


def check(cond: bool, label: str) -> None:
    global passed
    assert cond, label
    passed += 1


def read(path: str) -> str:
    with open(path, "r", encoding="utf-8") as fh:
        return fh.read()


def region(text: str, start: str, end: str) -> str:
    i = text.index(start)
    j = text.index(end, i + len(start))
    return text[i:j]


def strip_comments(src: str) -> str:
    """Drop `//` line comments so prose mentions of @GestureState/AnyView do not count as code."""
    return re.sub(r"(?m)//.*$", "", src)


def body_after(text: str, marker: str) -> str:
    """Return the brace-balanced block starting at the first '{' after marker."""
    i = text.index(marker)
    j = text.index("{", i)
    depth = 0
    for k in range(j, len(text)):
        ch = text[k]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[j:k + 1]
    raise AssertionError(f"unbalanced block after {marker!r}")


# ---------- mirror: HMDrawerMotionModel + HMDrawerScrollGate ----------

class Scroll:
    def __init__(self, enabled: bool = True) -> None:
        self.enabled = enabled


class Gate:
    """Mirror of HMDrawerScrollGate: lock disables only currently-enabled scrolls, unlock restores
    exactly those; lock/unlock are idempotent; attach(root) while locked immediately disables."""

    def __init__(self, root=None) -> None:
        self.root = root
        self.locked = False
        self.disabled = []

    def set_locked(self, locked: bool) -> None:
        if self.locked == locked:
            return
        self.locked = locked
        if locked:
            self._disable_all()
        else:
            self._restore_all()

    def attach(self, root) -> None:
        self.root = root
        if self.locked:
            self._disable_all()

    def _disable_all(self) -> None:
        if self.root is None:
            return
        self.disabled = [s for s in self.disabled if s is not None]
        for scroll in self.root:
            if scroll.enabled:
                self.disabled.append(scroll)
                scroll.enabled = False

    def _restore_all(self) -> None:
        for scroll in self.disabled:
            scroll.enabled = True
        self.disabled = []


class Motion:
    """Mirror of HMDrawerMotionModel drag/scroll-gate state (progress, commit rule, gates)."""

    def __init__(self) -> None:
        self.progress = 0.0
        self.active_drag = False
        self.drag_start = 0.0
        self.last_translation = 0.0
        self.last_predicted = 0.0
        self.gates = []
        self.scrolls_locked = False

    def register_gate(self, gate: Gate) -> None:
        self.gates = [g for g in self.gates if g is not None and g is not gate]
        self.gates.append(gate)
        if self.scrolls_locked:
            gate.set_locked(True)

    def unregister_gate(self, gate: Gate) -> None:
        self.gates = [g for g in self.gates if g is not None and g is not gate]

    def set_scrolls_locked(self, locked: bool) -> None:
        if self.scrolls_locked == locked:
            return
        self.scrolls_locked = locked
        self.gates = [g for g in self.gates if g is not None]
        for gate in self.gates:
            gate.set_locked(locked)

    def prepare_initial(self, presented: bool) -> None:
        self.set_scrolls_locked(False)
        self.active_drag = False
        self.progress = 1.0 if presented else 0.0

    def update_drag(self, translation: float, predicted: float, width: float) -> None:
        if not self.active_drag:
            self.active_drag = True
            self.drag_start = self.progress
            self.set_scrolls_locked(True)
        self.last_translation = translation
        self.last_predicted = predicted
        nxt = min(1.0, max(0.0, self.drag_start + translation / max(width, 1.0)))
        if nxt != self.progress:
            self.progress = nxt

    @staticmethod
    def commit_open(current: float, predicted: float, width: float) -> bool:
        if predicted >= width * 0.8:
            return True
        if predicted <= -width * 0.8:
            return False
        return current >= 0.5

    def finish_drag(self, width: float, presented: bool):
        if not self.active_drag:
            return None
        self.active_drag = False
        self.set_scrolls_locked(False)
        w = max(width, 1.0)
        current = min(1.0, max(0.0, self.drag_start + self.last_translation / w))
        opened = self.commit_open(current, self.last_predicted, w)
        self.progress = 1.0 if opened else 0.0
        return opened

    def cancel_drag(self, presented: bool) -> None:
        if not self.active_drag:
            return
        self.active_drag = False
        self.set_scrolls_locked(False)
        self.progress = 1.0 if presented else 0.0

    def reset(self) -> None:
        self.set_scrolls_locked(False)
        self.active_drag = False
        self.progress = 0.0


# ---------- mirror: HMRootSheetHost runtime box + dismiss flag ----------

class Flag:
    def __init__(self) -> None:
        self.is_dismissing = False


class SheetHostMirror:
    """Mirror of HMRootSheetHost's onReceive/reportPresence + runtime box (no @State writes)."""

    def __init__(self) -> None:
        self.reported = False
        self.add_ws_flag = Flag()
        self.lines = None
        self.presented_lines = None
        self.add_ws_presented = False
        self.events = []
        self.body_writes = 0  # @State writes on the dismissal/presence path

    def report(self, nxt: bool) -> None:
        if self.reported != nxt:
            self.reported = nxt
            self.events.append(nxt)

    def receive_lines(self, new_value) -> None:
        if new_value is not None and self.presented_lines != new_value:
            self.presented_lines = new_value
            self.body_writes += 1  # @State write (driver keeps content during dismiss animation)
        self.report(new_value is not None or self.add_ws_presented)

        # read-back sanity: `sheets` willSet still holds the old value when onReceive runs.

    def receive_add_ws(self, new_value) -> None:
        if new_value is not None:
            if not self.add_ws_presented:
                self.add_ws_flag = Flag()
                self.add_ws_presented = True
                self.body_writes += 1  # @State write (presentation only, not dismiss)
        elif self.add_ws_presented:
            self.add_ws_flag.is_dismissing = True  # reference flag only -> zero body writes
        self.report(new_value is not None or self.lines is not None)

    def lines_dismissing(self) -> bool:
        return self.presented_lines is not None and self.lines is None

    def finish_add_ws_dismiss(self) -> None:
        if self.add_ws_presented:
            self.add_ws_presented = False
            self.body_writes += 1  # onDismiss, after the animation

    def finish_lines_dismiss(self):
        pid = self.presented_lines
        self.presented_lines = None
        self.body_writes += 1  # onDismiss, after the animation
        return pid

    def preserve_content_profile(self, current):
        return self.presented_lines if self.presented_lines is not None else current


class AddSheetMirror:
    """Mirror of RemoteAddWorkspaceSheet async guards: in-flight completions check the live flag."""

    def __init__(self, flag: Flag) -> None:
        self.flag = flag
        self.roots = None
        self.listing = None
        self.roots_loading = False
        self.listing_loading = False
        self.creating_folder = False
        self.creating_workspace = False
        self.writes = []

    def load_roots_complete(self, result) -> None:
        if self.flag.is_dismissing:
            return
        self.roots = result
        self.roots_loading = False
        self.writes.append("roots")

    def listing_complete(self, result) -> None:
        if self.flag.is_dismissing:
            return
        self.listing = result
        self.listing_loading = False
        self.writes.append("listing")

    def create_workspace_complete(self) -> None:
        if self.flag.is_dismissing:
            return
        self.creating_workspace = False
        self.writes.append("workspace")


def main() -> None:
    drawer = read(DRAWER)
    host = read(SHEET_HOST)
    add_sheet = read(ADD_SHEET)
    drawer_lines = len(drawer.splitlines())
    host_lines = len(host.splitlines())
    add_lines = len(add_sheet.splitlines())

    # ================= A. drawer source invariants =================
    gate_src = region(drawer, "@MainActor\nfinal class HMDrawerScrollGate {", "/// 抽屉进度单源")
    motion_src = region(drawer, "final class HMDrawerMotionModel: ObservableObject {", "/// OpenCode 式抽屉")
    root_src = region(drawer, "struct HMHalfDrawerContainer<Content: View, Drawer: View>: View {", "/// 根壳交互层")
    surface_src = region(drawer, "private struct HMDrawerSurface: View {", "/// 内容卡片的键盘避让容器")
    keyboard_src = region(drawer, "private final class HMDrawerKeyboardContainer: UIView {", "/// 标准 containment 容器")
    controller_src = region(drawer, "private final class HMDrawerHostController<Root: View>: UIViewController {",
                            "/// 独立 UIHostingController 宿主")
    hosting_src = region(drawer, "private struct HMDrawerHostingView<Root: View>: UIViewControllerRepresentable {",
                         "/// 宿主子树的稳定包装")
    stable_src = region(drawer, "private struct HMDrawerHosted: View, Equatable {", "/// 固定全屏抽屉图层")
    layer_src = region(drawer, "private struct HMDrawerLayer: View {", "/// 聊天卡片图层")
    card_src = drawer[drawer.index("private struct HMDrawerCardLayer: View {"):]
    root_code = strip_comments(root_src)
    surface_code = strip_comments(surface_src)
    layer_code = strip_comments(layer_src)
    card_code = strip_comments(card_src)

    # A1 stable Equatable box: identity equality + body forwards the boxed AnyView
    check("private struct HMDrawerHosted: View, Equatable {" in stable_src, "stable host must be Equatable")
    check("lhs.box === rhs.box" in stable_src, "stable host equality must be box identity")
    check("var body: some View { box.view }" in stable_src, "stable host body forwards the boxed view")
    check("private final class HMDrawerHostedBox {" in stable_src, "hosted reference box exists")

    # A2 layers take the stable wrapper, never a raw AnyView created inside their body
    check("let hosted: HMDrawerHosted" in layer_src, "drawer layer hosted must be HMDrawerHosted")
    check("let hosted: HMDrawerHosted" in card_src, "card layer hosted must be HMDrawerHosted")
    check("AnyView(" not in layer_code, "drawer layer must not build AnyView per body evaluation")
    check("AnyView(" not in card_code, "card layer must not build AnyView per body evaluation")

    # A3 root body: no gesture state, no gesture, no drag callbacks; hosts built once into boxes
    check("@GestureState" not in root_code, "root body must not own @GestureState")
    check(".simultaneousGesture" not in root_code, "root body must not attach the drawer gesture")
    check(".onChange(of: dragActive)" not in root_code, "root body must not observe dragActive")
    check("motion.updateDrag" not in root_code and "motion.finishDrag" not in root_code
          and "motion.cancelDrag" not in root_code, "root body must not contain drag callbacks")
    check(root_code.count("HMDrawerHosted(box: HMDrawerHostedBox(AnyView(") == 2,
          "both hosts must be built once inside reference boxes")
    check(root_code.count("motion: motion") == 3,
          "both hosts + the surface must receive motion (hosts for the scroll gate)")
    check(root_code.count("motion.progress") == 1 and root_code.count("motion.activeDrag") == 1,
          "root body may read motion only inside the drawerOwnsKeyboard closure")
    check("drawerOwnsKeyboard: { isPresented || motion.activeDrag || motion.progress > 0.001 }" in root_code,
          "drawerOwnsKeyboard policy must be unchanged")
    check("onScrimTap: { closeFromScrim() }" in root_code and ".onChange(of: isPresented)" in root_code
          and "motion.prepareInitial(isPresented: isPresented)" in root_code
          and "motion.handlePresentationChange(open: open, animation: releaseAnimation)" in root_code
          and "motion.reset()" in root_code, "root lifecycle wiring must be preserved")

    # A4 gesture lives in the child surface with identical thresholds and callbacks
    check("@GestureState private var dragActive = false" in surface_code, "surface owns dragActive")
    check(".simultaneousGesture(rootDrag(width: width))" in surface_code, "surface attaches drawer gesture")
    check(".onChange(of: dragActive)" in surface_code and "motion.cancelDrag(" in surface_code,
          "surface cancels drag when gesture state resets")
    check("DragGesture(minimumDistance: 8, coordinateSpace: .local)" in surface_code, "8pt threshold kept")
    check(surface_code.count("isPresented || value.startLocation.x <= 28") == 2,
          "left-edge 28pt gate must stay in both onChanged and updating")
    check(surface_code.count("abs(value.translation.height) < abs(value.translation.width)") == 2,
          "horizontal dominance guard must stay in both onChanged and updating")
    check("motion.updateDrag(" in surface_code and "motion.finishDrag(" in surface_code
          and "binding.wrappedValue = open" in surface_code, "surface drives the motion model")

    # A5 drawer layer still passes the stable host through frame; card layer through hit-testing
    check("hosted.equatable()\n                .frame(width: width, height: safeArea.screenSize.height" in layer_code,
          "drawer layer frame wiring kept through an explicit EquatableView")
    check("hosted.equatable()\n                .allowsHitTesting(!isPresented && !motion.activeDrag)" in card_code,
          "card layer uses an explicit EquatableView for the hosted subtree")
    check(".allowsHitTesting(!isPresented && !motion.activeDrag)" in card_code,
          "card hit-testing toggle kept")

    # A6 scroll gate wiring in the motion model / controllers
    update_src = body_after(motion_src, "func updateDrag(")
    finish_src = body_after(motion_src, "func finishDrag(")
    cancel_src = body_after(motion_src, "func cancelDrag(")
    reset_src = body_after(motion_src, "func reset()")
    prepare_src = body_after(motion_src, "func prepareInitial(")
    check("if !activeDrag {" in update_src and "setScrollsLocked(true)" in update_src,
          "scroll gate locks on drag activation")
    check(update_src.index("setScrollsLocked(true)") < update_src.index("lastTranslation = translation"),
          "scroll gate must lock before publishing the first progress change")
    check("setScrollsLocked(false)" in finish_src and "setScrollsLocked(false)" in cancel_src,
          "scroll gate unlocks on finish and cancel")
    check(finish_src.index("setScrollsLocked(false)") < finish_src.index("applyPresentation("),
          "scroll gate must restore before the release animation starts")
    check("setScrollsLocked(false)" in reset_src and "setScrollsLocked(false)" in prepare_src,
          "scroll gate unlocks on reset/prepare")
    check("func registerScrollGate" in motion_src and "func unregisterScrollGate" in motion_src
          and "if scrollsLocked { gate.setLocked(true) }" in motion_src,
          "motion registry locks late-registered gates")
    check("scroll.isScrollEnabled = false" in gate_src and "item.scroll?.isScrollEnabled = true" in gate_src,
          "gate toggles isScrollEnabled and restores")
    check("private weak var root: UIView?" in gate_src, "gate holds the host root weakly")
    check("func attach(root: UIView)" in gate_src and "if locked { disableAll() }" in gate_src,
          "gate attach back-fills lock state")
    check("motion.registerScrollGate(gate)" in controller_src and "scrollGate?.attach(root: container)" in controller_src,
          "host controllers register and attach a scroll gate")
    check("coordinator.motion?.unregisterScrollGate(gate)" in hosting_src,
          "dismantle unregisters the scroll gate")
    check("motion: HMDrawerMotionModel? = nil" in hosting_src, "hosting view accepts motion")

    # A7 keyboard container guards (no per-update jump; no immediate jump while keyboard hides in drag)
    sync_src = body_after(keyboard_src, "func syncDrawerState()")
    check("guard drawerOwnsKeyboard(), isTracking || overlap > 0.5 else { return }" in sync_src,
          "syncDrawerState must no-op when nothing to reset")
    handle_src = body_after(keyboard_src, "private func handleKeyboardFrame(")
    owned_branch = handle_src[handle_src.index("if drawerOwnsKeyboard() {"):handle_src.index("if next <= 0.5 {")]
    check("if next <= 0.5 || isTracking {" in owned_branch and "handleKeyboardHide(note: note)" in owned_branch,
          "tracked chat keyboard hides with animation while the drawer owns the keyboard")
    check("else if overlap > 0.5 {" in owned_branch and "resetOverlap()" in owned_branch,
          "drawer-owned fallback reset kept for other overlap states")

    # A8 only the controller update resets host.rootView
    check("host.rootView = root" in controller_src and "rootView" not in hosting_src,
          "rootView must only be reset inside HMDrawerHostController.update")

    # ================= B. scroll gate mirror =================
    s1, s2, s3 = Scroll(True), Scroll(True), Scroll(False)
    root_view = [s1, s2, s3]
    gate = Gate(root_view)
    gate.set_locked(True)
    check([s1.enabled, s2.enabled, s3.enabled] == [False, False, False],
          "lock disables enabled scrolls only (already-disabled stays disabled)")
    check(len(gate.disabled) == 2, "gate records only the scrolls it disabled")
    gate.set_locked(True)
    check(len(gate.disabled) == 2, "double lock is idempotent")
    gate.set_locked(False)
    check([s1.enabled, s2.enabled, s3.enabled] == [True, True, False],
          "unlock restores only what the gate disabled")
    gate.set_locked(False)
    check([s1.enabled, s2.enabled, s3.enabled] == [True, True, False], "double unlock is idempotent")

    # attach while locked (controller created mid-drag) back-fills the lock
    late = [Scroll(True), Scroll(True)]
    gate2 = Gate(None)
    gate2.set_locked(True)
    check(gate2.disabled == [], "lock before attach finds nothing")
    gate2.attach(late)
    check([late[0].enabled, late[1].enabled] == [False, False], "attach while locked disables scrolls")
    gate2.set_locked(False)
    check([late[0].enabled, late[1].enabled] == [True, True], "unlock after attach restores")

    # motion lifecycle with two hosts (drawer + content)
    content_scrolls = [Scroll(True), Scroll(True)]
    drawer_scrolls = [Scroll(True)]
    m = Motion()
    content_gate, drawer_gate = Gate(content_scrolls), Gate(drawer_scrolls)
    m.register_gate(drawer_gate)
    m.register_gate(content_gate)
    m.prepare_initial(presented=False)
    check(not m.active_drag and m.progress == 0.0, "prepareInitial(closed) reset")
    m.update_drag(translation=12.0, predicted=40.0, width=300.0)
    check(m.active_drag and abs(m.progress - 0.04) < 1e-9, "first drag frame tracks 1:1")
    check([s.enabled for s in content_scrolls] == [False, False]
          and [s.enabled for s in drawer_scrolls] == [False],
          "both host scroll trees are disabled while dragging")
    m.update_drag(translation=150.0, predicted=420.0, width=300.0)
    check(abs(m.progress - 0.5) < 1e-9, "progress follows translation")
    m.cancel_drag(presented=False)
    check(not m.active_drag and m.progress == 0.0, "cancel returns to closed")
    check([s.enabled for s in content_scrolls] == [True, True]
          and [s.enabled for s in drawer_scrolls] == [True],
          "cancel restores both host scroll trees")
    # gesture-cancel path must not leave scrolls locked even when progress had started
    m.update_drag(translation=-40.0, predicted=-30.0, width=300.0) if False else None
    m.prepare_initial(presented=True)
    m.update_drag(translation=-30.0, predicted=-20.0, width=300.0)
    check(abs(m.progress - 0.9) < 1e-9, "closing drag from open starts at progress 1")
    m.reset()
    check(not m.active_drag and m.progress == 0.0 and not m.scrolls_locked,
          "reset clears drag + scroll lock")
    check([s.enabled for s in content_scrolls] == [True, True], "reset restores scrolls")
    # late gate registration during an active drag gets locked immediately
    late_scrolls = [Scroll(True)]
    late_gate = Gate(None)
    m.register_gate(late_gate)
    m.update_drag(translation=20.0, predicted=20.0, width=300.0)
    late_gate.attach(late_scrolls)
    check(late_scrolls[0].enabled is False, "gate registered before attach locks once attached")
    m.finish_drag(width=300.0, presented=False)
    check(late_scrolls[0].enabled is True, "finish restores late-attached gate")
    # unregister removes the gate (dismantle)
    m.register_gate(Gate(None))
    m.unregister_gate(late_gate)
    before = len(m.gates)
    m.unregister_gate(late_gate)
    check(len(m.gates) == before, "unregister is idempotent")

    # ================= C. drag kinematics mirror =================
    W = 300.0
    # a) predicted flick forward commits open even below half
    mm = Motion()
    mm.prepare_initial(presented=False)
    mm.update_drag(translation=40.0, predicted=250.0, width=W)  # 250 >= 240 -> open
    check(mm.finish_drag(width=W, presented=False) is True, "forward flick >= 0.8W commits open")
    # b) predicted flick backward does not commit even above half
    mm = Motion()
    mm.prepare_initial(presented=True)
    mm.update_drag(translation=-40.0, predicted=-260.0, width=W)
    check(mm.finish_drag(width=W, presented=True) is False, "backward flick <= -0.8W commits closed")
    # c) no flick: half decides
    mm = Motion()
    mm.prepare_initial(presented=False)
    mm.update_drag(translation=150.0, predicted=150.0, width=W)
    check(mm.finish_drag(width=W, presented=False) is True, "progress >= 0.5 commits open")
    mm = Motion()
    mm.prepare_initial(presented=False)
    mm.update_drag(translation=149.0, predicted=149.0, width=W)
    check(mm.finish_drag(width=W, presented=False) is False, "progress < 0.5 returns closed")
    # d) clamping [0,1] and width guard
    mm = Motion()
    mm.prepare_initial(presented=False)
    mm.update_drag(translation=900.0, predicted=900.0, width=W)
    check(mm.progress == 1.0, "progress clamps at 1")
    mm.update_drag(translation=-900.0, predicted=-900.0, width=W)
    check(mm.progress == 0.0, "progress clamps at 0")
    mm.finish_drag(width=0.0, presented=False)
    check(True, "zero width does not divide by zero")
    # e) finish without active drag is ignored; cancel without active drag is ignored
    mm = Motion()
    check(mm.finish_drag(width=W, presented=False) is None and not mm.active_drag,
          "finishDrag without activeDrag is a no-op")
    mm.cancel_drag(presented=True)
    check(mm.progress == 0.0, "cancelDrag without activeDrag is a no-op")
    print(f"PASS drawer: stable hosted box + surface gesture isolation + scroll gate + keyboard guards "
          f"({drawer_lines} lines)")

    # ================= D. sheet host runtime mirror =================
    mhost = SheetHostMirror()
    # initial @Published replay (both nil) must not report
    mhost.receive_lines(None)
    mhost.receive_add_ws(None)
    check(mhost.events == [], "initial nil replay reports nothing")
    # present lines sheet
    mhost.lines = "p1"
    mhost.receive_lines("p1")
    check(mhost.events == [True], "opening the lines sheet reports presented=true once")
    check(mhost.presented_lines == "p1" and not mhost.lines_dismissing(), "lines content id kept while shown")
    # interactive dismiss commit: linesProfileID -> nil (read-back still old during willSet)
    old_value = mhost.lines
    mhost.lines = None
    check(mhost.preserve_content_profile(old_value) == "p1", "dismissal keeps rendering the same profile")
    mhost.receive_lines(None)
    check(mhost.lines_dismissing() is True, "linesDismissing true during the dismiss animation")
    check(mhost.events == [True, False], "dismissal commit reports presented=false once")
    check(mhost.presented_lines == "p1", "content profile only cleared in onDismiss (after animation)")
    calls_before = len(mhost.events)
    mhost.body_writes = 0
    mhost.receive_lines(None)  # duplicate replay
    check(len(mhost.events) == calls_before, "duplicate nil report is filtered")
    check(mhost.body_writes == 0, "duplicate replay performs zero @State writes")
    # onDismiss
    pid = mhost.finish_lines_dismiss()
    check(pid == "p1" and mhost.presented_lines is None and not mhost.lines_dismissing(),
          "onDismiss clears the kept content and returns the profile id")
    check(mhost.preserve_content_profile("p2") == "p2", "after onDismiss content falls back to live id")

    # add-workspace: live flag, one new flag per presentation, no body write at dismissal commit
    mhost.receive_lines(None)
    mhost.body_writes = 0
    flag_first = mhost.add_ws_flag
    mhost.receive_add_ws("remote:p1")
    check(mhost.events[-1] is True and mhost.add_ws_flag is not flag_first,
          "opening the add-workspace sheet creates a fresh dismiss flag")
    flag_presented = mhost.add_ws_flag
    check(mhost.add_ws_flag.is_dismissing is False, "fresh flag starts un-dismissed")
    writes_on_present = mhost.body_writes
    check(writes_on_present >= 1, "presentation still drives the @State required to build the sheet")
    in_flight_old = AddSheetMirror(mhost.add_ws_flag)
    mhost.body_writes = 0
    # interactive dismiss commit: addWorkspacePresentation -> nil
    mhost.receive_add_ws(None)
    check(mhost.add_ws_flag.is_dismissing is True, "dismissal commit sets the live dismiss flag")
    check(mhost.body_writes == 0,
          "add-workspace dismissal commit performs ZERO @State writes (host body not re-evaluated)")
    check(mhost.events[-1] is False, "dismissal commit still reports presented=false")
    check(mhost.add_ws_presented is True, "content presentation flag stays true until onDismiss")
    # in-flight directory completion after dismissal must not write state
    in_flight_old.load_roots_complete(["home"])
    in_flight_old.listing_complete("listing")
    in_flight_old.create_workspace_complete()
    check(in_flight_old.writes == [] and in_flight_old.roots is None and in_flight_old.listing is None,
          "in-flight add-workspace completions are frozen once dismissal begins")
    # completions before dismissal still write
    live_before = AddSheetMirror(Flag())
    live_before.load_roots_complete(["home"])
    check(live_before.writes == ["roots"], "normal in-flight completion still writes before dismissal")
    mhost.finish_add_ws_dismiss()
    check(mhost.add_ws_presented is False, "onDismiss clears the content presentation flag")
    # next presentation gets a new flag; old flag stays dismissing for old closures
    mhost.receive_add_ws("remote:p1")
    check(mhost.add_ws_flag is not flag_presented and mhost.add_ws_flag.is_dismissing is False,
          "re-presentation gets a fresh un-dismissed flag")
    check(flag_presented.is_dismissing is True,
          "old flag stays dismissing so stale closures of the previous presentation skip writes")
    check(mhost.events[-1] is True, "re-presentation reports presented=true")
    # add-workspace open while the lines sheet is still up does not duplicate presence
    mhost.finish_add_ws_dismiss()
    mhost.lines = "p1"
    mhost.receive_lines("p1")
    events_before = list(mhost.events)
    mhost.receive_add_ws("remote:p1")
    check(mhost.events == events_before, "opening a second sheet while one is up does not re-report")
    mhost.receive_add_ws(None)
    mhost.finish_add_ws_dismiss()
    mhost.lines = None
    mhost.receive_lines(None)
    check(mhost.events[-1] is False, "closing the last sheet reports presented=false once")
    print("PASS sheet host runtime mirror: reported box zero body writes at dismissal; live dismiss flag "
          "freezes in-flight add-workspace writes; per-presentation flags")

    # ================= E. sheet source invariants =================
    host_runtime = region(host, "final class HMRootSheetDismissFlag {", "/// 轻量 Sheet 宿主")
    check("final class HMRootSheetDismissFlag {" in host_runtime and "ObservableObject" not in host_runtime
          and "@Published" not in host_runtime and "@MainActor" not in host_runtime,
          "dismiss flag must be a plain reference type (no observation, no actor hop)")
    check("final class HMRootSheetRuntime {" in host_runtime and "var reportedPresented = false" in host_runtime
          and "var addWorkspaceDismiss = HMRootSheetDismissFlag()" in host_runtime,
          "runtime box holds reported flag + dismiss flag")
    check("@State private var runtime = HMRootSheetRuntime()" in host,
          "runtime box must be persisted by @State (class fields do not invalidate)")
    check("@State private var reportedPresented" not in host,
          "reportedPresented must no longer be @State (dismissal commit must not re-eval host body)")
    report_src = body_after(host, "private func reportPresence(")
    check("runtime.reportedPresented" in report_src and "onPresenceChanged(next)" in report_src,
          "reportPresence uses the box and still calls onPresenceChanged")
    receive_ws = body_after(host, ".onReceive(sheets.$addWorkspacePresentation)")
    check("runtime.addWorkspaceDismiss = HMRootSheetDismissFlag()" in receive_ws
          and "runtime.addWorkspaceDismiss.isDismissing = true" in receive_ws,
          "add-workspace onReceive: new flag on present, set flag on dismissal commit")
    check(receive_ws.index("runtime.addWorkspaceDismiss.isDismissing = true")
          < receive_ws.index("reportPresence(newValue != nil || sheets.linesProfileID != nil)"),
          "dismiss flag set before presence report")
    check("dismissal: runtime.addWorkspaceDismiss" in host, "dismiss flag passed into the sheet content")
    check("@State private var presentedLinesProfileID: UUID?" in host
          and "presentedLinesProfileID != nil && sheets.linesProfileID == nil" in host
          and "isDismissing: linesDismissing" in host,
          "lines sheet continuity + isDismissing kept")
    check(".sheet(item: $sheets.addWorkspacePresentation, onDismiss:" in host
          and ".sheet(isPresented: linesPresented, onDismiss:" in host,
          "both native sheets kept on the lightweight host")
    check("onDismissed(nil)" in host and "onDismissed(id)" in host,
          "onDismissed callbacks kept for both sheets")
    check("guard addWorkspacePresented else { return }" in host, "add-workspace onDismiss guard kept")
    check("private var linesPresented: Binding<Bool>" in host
          and "guard !next, sheets.linesProfileID != nil else { return }" in host
          and "sheets.linesProfileID = nil" in host,
          "lines binding only writes nil once")

    check("var dismissal: HMRootSheetDismissFlag? = nil" in add_sheet,
          "add-workspace sheet accepts the dismiss flag with a nil default")
    check("private var isDismissingNow: Bool {" in add_sheet and "dismissal?.isDismissing == true" in add_sheet,
          "sheet reads the live flag")
    load_src = body_after(add_sheet, "private func loadInitial() async")
    open_src = body_after(add_sheet, "private func openListing(")
    folder_src = body_after(add_sheet, "private func createFolder(named")
    create_src = body_after(add_sheet, "private func createWorkspace()")
    check("guard !isDismissingNow else { return }" in load_src and "!isDismissingNow else { return }" in load_src,
          "loadInitial guards entry and completion on dismissal")
    check(load_src.count("!isDismissingNow") >= 3, "loadInitial: entry + success + catch guards")
    check(open_src.count("!isDismissingNow") >= 3, "openListing: entry + success + catch guards")
    check("guard !isDismissingNow else { return }" in folder_src and "!isDismissingNow" in folder_src,
          "createFolder guards completion")
    check("defer { if !isDismissingNow { creatingFolder = false } }" in folder_src,
          "createFolder defer does not write state during dismissal")
    check("guard !isDismissingNow else { return }" in create_src
          and create_src.index("guard !isDismissingNow else { return }") < create_src.index("creatingWorkspace = false"),
          "createWorkspace completion freezes before writing state")
    check(".task(id: profile.id)" in add_sheet and "await loadInitial()" in add_sheet,
          "sheet initial load wiring kept")
    check("dismiss()" in create_src and "createWorkspace()" in add_sheet
          and "await state.createWorkspace(path: path, title: title, profile: profile)" in create_src,
          "sheet success dismiss path kept")
    check("HMSheetCloseButton(accessibilityLabel: \"取消新建远程工作区\")" in add_sheet,
          "close button kept")
    check(add_sheet.count("HMHaptics.success()") == 2 and add_sheet.count("HMHaptics.error()") == 2,
          "haptic call sites unchanged")

    # ================= F. file size / hygiene =================
    for path, count in ((DRAWER, drawer_lines), (SHEET_HOST, host_lines), (ADD_SHEET, add_lines)):
        check(count <= MAX_FILE_LINES, f"{os.path.basename(path)} must stay <= {MAX_FILE_LINES} lines ({count})")
    check("<<<<<<<" not in drawer and ">>>>>>>" not in drawer, "no conflict markers in drawer")
    check("<<<<<<<" not in host and ">>>>>>>" not in host, "no conflict markers in sheet host")
    check("<<<<<<<" not in add_sheet and ">>>>>>>" not in add_sheet, "no conflict markers in add sheet")
    check(len(re.findall(r"@Published", motion_src)) == 2,
          "motion model publishes only progress/activeDrag (no new per-frame publisher)")

    print(f"PASS sheet source invariants: runtime box + add-workspace dismiss flag + lines sheet contract "
          f"(host {host_lines} lines, RemoteAddWorkspaceSheet {add_lines} lines)")
    print(f"ALL PERF DRAWER/SHEET REPLAY CHECKS PASSED ({passed} assertions)")


if __name__ == "__main__":
    main()
