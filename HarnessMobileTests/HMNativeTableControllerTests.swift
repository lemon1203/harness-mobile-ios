import Foundation
import UIKit
// 与现有测试一致：check.py 的 import 白名单不含 XCTest，用 SE-0337 属性写法。
@preconcurrency import XCTest

/// HMNativeTableControllerTests — 原生固定高度时间线在 iOS 模拟器上的真实 UIKit 行为测试：
/// 真实 UIWindow(390×844) + flipped UITableView + HMNativeRowCell + HMNativeTimelineTableController。
///
/// 依赖闭包（unhosted，不链接 app target、不启动 Node/app、不读 store/AppSettings）：
/// HMNativeRowModel.swift + HMNativeMarkdownLayout.swift + HMMarkdownParser.swift
/// + HMNativeTimelineGeometry.swift + HMChatTimelinePolicy.swift
/// + HMNativeRowCell.swift + HMNativeTimelineTableController.swift
/// + HMNativeTimelineTableController+Scrolling.swift + HMNativeTimelineTableController+DataSource.swift
///
/// 覆盖的验收风险：
/// 1) 固定高度账本：rectForRow / contentSize / heightForRowAt / estimatedHeightForRowAt 全部等于 geometry，
///    翻转表本地坐标 row i 起点 = prefixHeights[i]；precomputedLayouts 账本原样采用（height 回调不重新测量）；
/// 2) cell 复用：同 rowID 内容/高度更新走 sectionViewUpdater 原地更新（cell/section 视图实例不变、factory 不重调）；
///    换 rowID 或删 section 时旧 section 从 contentContainer 移除并重新走 factory；prepareForReuse 清空挂载；
/// 3) 仅高度变化默认 .inPlace：beginUpdates/endUpdates 后 rectForRow 高度更新、heightsOnlyFallbackCount==0、
///    browsing 下阅读锚行视觉位置漂移 ≤1pt；.reloadRows/.reloadData 回退不触发；
/// 4) 历史尾部 append 走 insertRows：行数/新行 rect/contentSize 有效，已有行本地 y 不变、贴底 offset 不跳；
/// 5) 不自动测量：rowHeight != automaticDimension、estimatedRowHeight == 0、翻转 transform；
/// 6) 空态行高跟随可用视口（实测算术：bounds − insetTop − insetBottom + topGap）。
///
/// 所有时序只经主 RunLoop 转拍 + layoutIfNeeded 驱动，无动画、无真实 store；每个测试 defer 清理窗口并取消 Task。
/// 注意：Windows 无 Xcode/swiftc，本文件需 CI 的 HarnessMobileTests simulator job 编译并运行。
@MainActor
final class HMNativeTableControllerTests: XCTestCase {
    private let viewportSize = CGSize(width: 390, height: 844)
    private let pumpInterval: TimeInterval = 0.01

    // MARK: - 驱动与清理（确定性：UIWindow + 主 RunLoop + layoutIfNeeded）

    /// 主 RunLoop 转拍若干次，排空 DispatchQueue.main.async（flushPending / initial pin 验证都在 main.async）。
    private func pumpRunLoop(turns: Int) {
        for _ in 0..<turns {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: pumpInterval))
        }
    }

    /// 创建 390×844 的测试窗口并把控制器挂为 rootViewController；等首轮布局落定（table bounds = 390×844）。
    private func makeAttachedController(
        tableView: HMNativeFlippedTableView? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) -> (window: UIWindow, controller: HMNativeTimelineTableController) {
        let window = UIWindow(frame: CGRect(origin: .zero, size: viewportSize))
        let controller = HMNativeTimelineTableController(tableView: tableView)
        window.rootViewController = controller
        window.isHidden = false
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: viewportSize)
        window.layoutIfNeeded()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
        pumpRunLoop(turns: 2)
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
        XCTAssertTrue(controller.view.window === window, "root view 必须挂在测试窗口上", file: file, line: line)
        XCTAssertEqual(controller.tableView.bounds.width, viewportSize.width, accuracy: 0.5,
                       "table 宽度必须等于 390pt 夹具视口", file: file, line: line)
        XCTAssertEqual(controller.tableView.bounds.height, viewportSize.height, accuracy: 0.5,
                       "table 高度必须等于 844pt 夹具视口", file: file, line: line)
        return (window, controller)
    }

    /// 排空主队列（applyRows/updateRows 的 flush 与 initial pin 验证）并让 UIKit 完成 table 布局。
    private func settle(_ controller: HMNativeTimelineTableController) {
        pumpRunLoop(turns: 6)
        controller.view.layoutIfNeeded()
        controller.tableView.layoutIfNeeded()
        pumpRunLoop(turns: 3)
        controller.tableView.layoutIfNeeded()
    }

    /// 释放窗口/rootViewController、取消跳转 Task 与排队命令；再转两拍让 weak self 异步回调自然结束。
    private func cleanup(window: UIWindow, controller: HMNativeTimelineTableController) {
        controller.cancel()
        controller.jumpTimeoutTask?.cancel()
        controller.jumpTimeoutTask = nil
        window.isHidden = true
        window.rootViewController = nil
        pumpRunLoop(turns: 2)
    }

    // MARK: - 夹具（只使用高度可控/可重复的简单 payload）

    private func metadataSection(_ text: String, id: String = "meta") -> HMNativeRowSection {
        HMNativeRowSection(id: id, payload: .metadata(HMNativeMetadataModel(lineText: text)))
    }

    private func metadataRow(_ id: String, text: String, topGap: CGFloat = 12) -> HMNativeRowModel {
        HMNativeRowModel(id: HMNativeRowID(rawValue: id), role: .assistant, topGap: topGap,
                         sections: [metadataSection(text)])
    }

    private func turnHeaderRow(_ id: String, turn: Int = 1, topGap: CGFloat = 16) -> HMNativeRowModel {
        HMNativeRowModel(
            id: HMNativeRowID(rawValue: id), role: .chrome, topGap: topGap,
            sections: [HMNativeRowSection(id: "header", payload: .turnHeader(
                HMNativeTurnHeaderModel(turn: turn, title: "第 \(turn) 轮", canCollapse: true, expanded: true,
                                        isFailed: false, isStopped: false)))]
        )
    }

    private func systemRow(_ id: String, detail: String, topGap: CGFloat = 12) -> HMNativeRowModel {
        HMNativeRowModel(
            id: HMNativeRowID(rawValue: id), role: .chrome, topGap: topGap,
            sections: [HMNativeRowSection(id: "system", payload: .system(HMNativeSystemModel(
                rowID: id, iconName: "info.circle", title: "系统提示", summaryLine: nil, previewText: nil,
                detail: detail, errorText: nil, badgeText: nil, badgeStatusText: nil,
                tintKind: 0, isCompaction: false, isRunning: false, isError: false)))]
        )
    }

    private func footerSection(id: String) -> HMNativeRowSection {
        HMNativeRowSection(id: id, payload: .footer(HMNativeFooterModel(
            totalTokens: 0, time: Date(timeIntervalSince1970: 0), detailedUsage: false,
            showsCopy: true, copied: false, clockText: "00:00", usageShortText: "", revealed: true)))
    }

    private func metadataText(in model: HMNativeRowModel, sectionID: String = "meta") -> String? {
        guard let section = model.sections.first(where: { $0.id == sectionID }) else { return nil }
        if case .metadata(let meta) = section.payload { return meta.lineText }
        return nil
    }

    private func layout(_ model: HMNativeRowModel, width: CGFloat) -> HMNativeRowLayout {
        HMNativeRowHeightCalculator.layout(model: model, viewportWidth: width, fontScale: 1)
    }

    private func assertRect(_ actual: CGRect, equals expected: CGRect, accuracy: CGFloat = 0.5,
                            _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.origin.x, expected.origin.x, accuracy: accuracy, "minX \(message)", file: file, line: line)
        XCTAssertEqual(actual.origin.y, expected.origin.y, accuracy: accuracy, "minY \(message)", file: file, line: line)
        XCTAssertEqual(actual.size.width, expected.size.width, accuracy: accuracy, "width \(message)", file: file, line: line)
        XCTAssertEqual(actual.size.height, expected.size.height, accuracy: accuracy, "height \(message)", file: file, line: line)
    }

    // MARK: - 1) 固定高度账本

    /// 验收风险：控制器是否把「唯一行高账本」原样映射到 UITableView（rectForRow/contentSize/heights 回调）。
    /// 翻转表（scaleY:-1）下 rectForRow 仍使用表本地内容坐标：row 0 在本地 y=0（视觉最底），row i 起点=prefix[i]；
    /// 因此高度相等之外也断言 minY，防止行序/坐标被翻转或估算值破坏。
    func testInitialApplyPublishesFixedHeightLedgerToUIKit() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView
        let width = table.bounds.width

        let longDetail = String(repeating: "系统详情用于撑高行高验证固定高度账本。", count: 10)
        let rows: [HMNativeRowModel] = [
            turnHeaderRow("row-0", turn: 1),
            systemRow("row-1", detail: longDetail),
            systemRow("row-2", detail: longDetail),
            metadataRow("row-3", text: "元数据摘要"),
            turnHeaderRow("row-4", turn: 2),
            systemRow("row-5", detail: longDetail),
            systemRow("row-6", detail: longDetail),
            systemRow("row-7", detail: longDetail),
        ]
        let expectedLayouts = rows.map { layout($0, width: width) }
        let expectedTotal = expectedLayouts.reduce(0) { $0 + $1.rowHeight }
        XCTAssertGreaterThan(expectedTotal, viewportSize.height + 40,
                             "夹具总高必须超过 844pt+inset，避免短内容对 contentSize 断言产生歧义")
        let precomputed = Dictionary(uniqueKeysWithValues: zip(rows.map(\.id), expectedLayouts))

        controller.applyRows(rows, reason: .initial, following: true, precomputedLayouts: precomputed)
        settle(controller)

        XCTAssertEqual(table.numberOfRows(inSection: 0), rows.count)
        XCTAssertEqual(controller.rows.map(\.id), rows.map(\.id))
        XCTAssertEqual(controller.geometry.items, rows.map(\.id))
        XCTAssertEqual(controller.layouts.count, rows.count)
        XCTAssertTrue(controller.following, "initial + following=true 后策略必须处于 following")
        XCTAssertEqual(table.contentSize.height, controller.geometry.totalHeight, accuracy: 0.5,
                       "contentSize 必须等于几何前缀和")

        let geo = controller.geometry
        for i in 0..<rows.count {
            let indexPath = IndexPath(row: i, section: 0)
            XCTAssertEqual(controller.layouts[i].rowHeight, expectedLayouts[i].rowHeight, accuracy: 0.5,
                           "precomputed layout 应被原样采用 row \(i)")
            XCTAssertEqual(geo.height(at: i), expectedLayouts[i].rowHeight, accuracy: 0.5,
                           "geometry 高度应等于布局行高 row \(i)")
            let rect = table.rectForRow(at: indexPath)
            XCTAssertGreaterThan(rect.height, 0, "row \(i) 高度必须 > 0")
            XCTAssertEqual(rect.height, geo.height(at: i), accuracy: 0.5,
                           "rectForRow 高度必须等于 geometry row \(i)")
            XCTAssertEqual(rect.minY, geo.prefixHeights[i], accuracy: 0.5,
                           "翻转表 rectForRow 使用表本地内容坐标：row \(i) 起点=prefix[i]")
            XCTAssertEqual(controller.tableView(table, heightForRowAt: indexPath), geo.height(at: i),
                           accuracy: 0.001, "heightForRowAt 只读账本 row \(i)")
            XCTAssertEqual(controller.tableView(table, estimatedHeightForRowAt: indexPath), geo.height(at: i),
                           accuracy: 0.001, "estimatedHeightForRowAt 返回精确账本高度而非估算 row \(i)")
        }
    }

    /// 验收风险：heightForRowAt/estimatedHeightForRowAt 是否只读账本、不按模型重新测量。
    /// 注入一个与真实测量高度显著不同的 precomputed layout：若控制器测量模型或 UIKit 使用估算，会得到 ~26pt 而非 77pt。
    func testHeightCallbacksReturnInjectedLedgerHeightWithoutRemeasuring() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView
        let width = table.bounds.width
        let column = HMNativeRowHeightCalculator.contentColumn(viewportWidth: width)

        let row = metadataRow("ledger-row", text: "自然高度远小于注入布局", topGap: 12)
        let naturalHeight = layout(row, width: width).rowHeight
        let syntheticHeight: CGFloat = 77
        XCTAssertGreaterThan(abs(syntheticHeight - naturalHeight), 1,
                             "合成账本高度必须与真实测量显著不同，才能证明后续查询没有重新测量")

        let sectionFrame = HMNativeSectionFrame(
            sectionID: row.sections[0].id, payload: row.sections[0].payload,
            frame: CGRect(x: 0, y: 0, width: column.width, height: 65)
        )
        let syntheticLayout = HMNativeRowLayout(
            model: row, contentWidth: column.width, sectionFrames: [sectionFrame],
            contentHeight: 65, rowHeight: syntheticHeight,
            viewportWidth: width, contentLeadingX: column.leading, fontScale: 1
        )
        controller.applyRows([row], reason: .initial, following: true,
                             precomputedLayouts: [row.id: syntheticLayout])
        settle(controller)

        XCTAssertTrue(controller.layouts.first === syntheticLayout,
                      "viewportWidth/fontScale 匹配的 precomputed layout 应被原样采用（同一实例）")
        XCTAssertEqual(controller.geometry.height(at: 0), syntheticHeight, accuracy: 0.001,
                       "geometry 必须采用注入账本高度")
        let indexPath = IndexPath(row: 0, section: 0)
        for _ in 0..<3 {
            XCTAssertEqual(controller.tableView(table, heightForRowAt: indexPath), syntheticHeight,
                           accuracy: 0.001, "heightForRowAt 只返回账本高度，不按模型重新测量")
            XCTAssertEqual(controller.tableView(table, estimatedHeightForRowAt: indexPath), syntheticHeight,
                           accuracy: 0.001, "estimatedHeightForRowAt 亦返回账本高度")
        }
        XCTAssertEqual(table.rectForRow(at: indexPath).height, syntheticHeight, accuracy: 0.5,
                       "rectForRow 必须反映注入账本高度")
        XCTAssertEqual(table.rectForRow(at: indexPath).minY, 0, accuracy: 0.5)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 0)
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        XCTAssertTrue(controller.layouts.first === syntheticLayout, "重复高度查询不得替换/重算布局")
    }

    // MARK: - 2) Cell 复用 / 原地更新

    /// 验收风险：流式/展开等「同 rowID 等高内容更新」是否原地 reconfigure（保留 cell 与 section view 实例），
    /// 而不是重建视图（重建会丢失 TextKit 栈/触发闪烁与额外测量）。
    func testSameRowContentUpdateReusesCellAndSectionViewViaController() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView

        var factoryCalls = 0
        var updaterCalls = 0
        controller.sectionViewFactory = { _, _, _ in
            factoryCalls += 1
            let view = UIView()
            view.tag = factoryCalls
            return view
        }
        controller.sectionViewUpdater = { _, _, _, _, _ in
            updaterCalls += 1
            return true
        }

        let rows = [
            metadataRow("row-0", text: "alpha"),
            metadataRow("row-1", text: "bravo"),
            metadataRow("row-2", text: "charlie"),
            metadataRow("row-3", text: "delta"),
        ]
        controller.applyRows(rows, reason: .initial, following: true)
        settle(controller)

        XCTAssertEqual(factoryCalls, rows.count, "短内容下 4 行全部可见，初始各建 1 个 section 视图")
        XCTAssertEqual(updaterCalls, 0, "初始配置不应走原地更新")
        let indexPath = IndexPath(row: 0, section: 0)
        guard let cellBefore = table.cellForRow(at: indexPath) as? HMNativeRowCell else {
            XCTFail("row 0 应可见并已创建 HMNativeRowCell")
            return
        }
        guard let viewBefore = cellBefore.mountedSections["meta"]?.view else {
            XCTFail("row 0 应已挂载 meta section 视图")
            return
        }
        XCTAssertEqual(metadataText(in: controller.rows[0]), "alpha")
        let heightBefore = controller.geometry.height(at: 0)
        let ledgerBefore = controller.geometry

        let updated = metadataRow("row-0", text: "omega")
        controller.updateRows([updated], changedRowIDs: Set([updated.id]))
        settle(controller)

        XCTAssertEqual(controller.rows[0].id, updated.id)
        XCTAssertEqual(metadataText(in: controller.rows[0]), "omega", "同 ID 更新后 rows 必须替换成新模型")
        XCTAssertEqual(controller.geometry.height(at: 0), heightBefore, accuracy: 0.5,
                       "同宽单行文案变更不应改变行高（A 类：仅内容变化）")
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 0, "等高内容更新不应进入高度事务")
        XCTAssertEqual(controller.geometry, ledgerBefore)
        XCTAssertTrue(controller.layoutsByID[updated.id] === controller.layouts[0])
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        XCTAssertEqual(table.rectForRow(at: indexPath).height, heightBefore, accuracy: 0.5)

        guard let cellAfter = table.cellForRow(at: indexPath) as? HMNativeRowCell else {
            XCTFail("更新后 row 0 cell 必须仍在")
            return
        }
        XCTAssertTrue(cellAfter === cellBefore, "仅内容更新不得重建/替换 cell 实例")
        XCTAssertEqual(factoryCalls, rows.count, "同 ID 原地更新不得再次调用 sectionViewFactory")
        XCTAssertEqual(updaterCalls, 1, "同 sectionID + 同类型应经 sectionViewUpdater 原地更新一次")
        XCTAssertEqual(cellAfter.mountedSections.count, 1)
        XCTAssertEqual(cellAfter.mountedSectionOrder, ["meta"])
        XCTAssertEqual(cellAfter.contentContainer.subviews.count, 1)
        guard let viewAfter = cellAfter.mountedSections["meta"]?.view else {
            XCTFail("更新后 meta section 视图必须存在")
            return
        }
        XCTAssertTrue(viewAfter === viewBefore, "原地更新必须复用同一 section view 实例")
        XCTAssertTrue(viewAfter.superview === cellAfter.contentContainer)
        assertRect(viewAfter.frame, equals: controller.layouts[0].sectionFrames[0].frame, accuracy: 0.5,
                   "section frame 应同步到新布局")
        if let payload = cellAfter.mountedSections["meta"]?.payload,
           case .metadata(let meta) = payload {
            XCTAssertEqual(meta.lineText, "omega", "mounted payload 应更新为新模型")
        } else {
            XCTFail("mounted payload 应保持 .metadata 类型")
        }
    }

    /// 验收风险：换 rowID / 删除 section / prepareForReuse 时旧视图是否被移除，factory 是否重新调用，
    /// 且旧行视图绝不被传给 updater（避免串状态/错配 payload）。直接驱动 HMNativeRowCell，复用语义可确定控制。
    func testRowCellReusesMatchingSectionRemovesStaleSectionsAndClearsOnRowChange() {
        var factoryCalls = 0
        var updaterCalls = 0
        let cell = HMNativeRowCell(style: .default, reuseIdentifier: HMNativeRowCell.reuseIdentifier)
        cell.sectionViewFactory = { _, _, _ in
            factoryCalls += 1
            let view = UIView()
            view.tag = factoryCalls
            return view
        }
        cell.sectionViewUpdater = { _, _, _, _, _ in
            updaterCalls += 1
            return true
        }

        let rowA = HMNativeRowModel(
            id: HMNativeRowID(rawValue: "row-a"), role: .assistant, topGap: 12,
            sections: [metadataSection("alpha"), footerSection(id: "footer")]
        )
        let layoutA = layout(rowA, width: viewportSize.width)
        XCTAssertEqual(layoutA.sectionFrames.count, 2)
        cell.configure(layout: layoutA, rowMessageID: nil, viewportWidth: viewportSize.width)
        XCTAssertEqual(factoryCalls, 2)
        XCTAssertEqual(cell.mountedRowID, rowA.id)
        XCTAssertEqual(cell.representedRowID, rowA.id)
        XCTAssertEqual(cell.mountedSectionOrder, ["meta", "footer"])
        XCTAssertEqual(cell.contentContainer.subviews.count, 2)
        assertRect(cell.contentContainer.frame, equals: layoutA.contentFrameInCell, accuracy: 0.5,
                   "contentContainer 必须按 contentFrameInCell 摆放")
        guard let metaView = cell.mountedSections["meta"]?.view,
              let footerView = cell.mountedSections["footer"]?.view else {
            XCTFail("首次配置应挂载 meta 与 footer 两个 section 视图")
            return
        }
        XCTAssertTrue(metaView.superview === cell.contentContainer)
        XCTAssertTrue(footerView.superview === cell.contentContainer)
        assertRect(metaView.frame, equals: layoutA.sectionFrames[0].frame, accuracy: 0.5, "meta frame")
        assertRect(footerView.frame, equals: layoutA.sectionFrames[1].frame, accuracy: 0.5, "footer frame")

        // 同 ID、同 sectionID + 同类型：updater 成功 → 复用视图，只更新 frame/payload。
        let rowA2 = HMNativeRowModel(
            id: rowA.id, role: .assistant, topGap: 12,
            sections: [metadataSection("omega"), footerSection(id: "footer")]
        )
        let layoutA2 = layout(rowA2, width: viewportSize.width)
        cell.configure(layout: layoutA2, rowMessageID: nil, viewportWidth: viewportSize.width)
        XCTAssertEqual(factoryCalls, 2, "同 ID 同类型更新不得重建 section 视图")
        XCTAssertEqual(updaterCalls, 2, "meta/footer 各原地更新一次")
        XCTAssertTrue(cell.mountedSections["meta"]?.view === metaView)
        XCTAssertTrue(cell.mountedSections["footer"]?.view === footerView)
        assertRect(metaView.frame, equals: layoutA2.sectionFrames[0].frame, accuracy: 0.5, "更新后的 meta frame")
        if let payload = cell.mountedSections["meta"]?.payload,
           case .metadata(let meta) = payload {
            XCTAssertEqual(meta.lineText, "omega")
        } else {
            XCTFail("原地更新后 mounted payload 应为新 .metadata")
        }

        // 同 ID 但删除 meta section：footer 复用，meta 从父视图移除。
        let rowA3 = HMNativeRowModel(
            id: rowA.id, role: .assistant, topGap: 12,
            sections: [footerSection(id: "footer")]
        )
        let layoutA3 = layout(rowA3, width: viewportSize.width)
        cell.configure(layout: layoutA3, rowMessageID: nil, viewportWidth: viewportSize.width)
        XCTAssertEqual(factoryCalls, 2)
        XCTAssertEqual(updaterCalls, 3, "仅 footer 仍在，updater 只应再被调用一次")
        XCTAssertNil(metaView.superview, "被删除的 section 必须从 contentContainer 移除")
        XCTAssertNil(cell.mountedSections["meta"])
        XCTAssertEqual(cell.mountedSectionOrder, ["footer"])
        XCTAssertEqual(cell.contentContainer.subviews.count, 1)
        XCTAssertTrue(cell.mountedSections["footer"]?.view === footerView)
        assertRect(footerView.frame, equals: layoutA3.sectionFrames[0].frame, accuracy: 0.5, "footer 上移后的 frame")

        // 不同 rowID：清空旧视图，factory 重新调用，updater 不参与。
        let rowB = HMNativeRowModel(
            id: HMNativeRowID(rawValue: "row-b"), role: .assistant, topGap: 12,
            sections: [metadataSection("fresh")]
        )
        let layoutB = layout(rowB, width: viewportSize.width)
        cell.configure(layout: layoutB, rowMessageID: nil, viewportWidth: viewportSize.width)
        XCTAssertEqual(factoryCalls, 3, "换行必须重新调用 factory")
        XCTAssertEqual(updaterCalls, 3, "换行不得把旧视图交给 updater")
        XCTAssertNil(footerView.superview, "换行必须移除旧 row 的全部 section 视图")
        XCTAssertNil(metaView.superview)
        XCTAssertEqual(cell.mountedRowID, rowB.id)
        XCTAssertEqual(cell.representedRowID, rowB.id)
        XCTAssertEqual(cell.mountedSectionOrder, ["meta"])
        XCTAssertEqual(cell.mountedSections.count, 1)
        XCTAssertEqual(cell.contentContainer.subviews.count, 1)
        guard let freshView = cell.mountedSections["meta"]?.view else {
            XCTFail("换行后应挂载新的 meta 视图")
            return
        }
        XCTAssertTrue(freshView !== metaView, "换行必须创建新 section 视图而不是复用旧行视图")
        XCTAssertTrue(freshView.superview === cell.contentContainer)
        assertRect(freshView.frame, equals: layoutB.sectionFrames[0].frame, accuracy: 0.5, "新行 meta frame")

        // prepareForReuse：清空挂载视图；再次配置同 ID 也必须重新走 factory。
        cell.prepareForReuse()
        XCTAssertNil(cell.mountedRowID)
        XCTAssertNil(cell.representedRowID)
        XCTAssertTrue(cell.mountedSections.isEmpty)
        XCTAssertTrue(cell.contentContainer.subviews.isEmpty)
        XCTAssertNil(freshView.superview)
        cell.configure(layout: layoutB, rowMessageID: nil, viewportWidth: viewportSize.width)
        XCTAssertEqual(factoryCalls, 4, "prepareForReuse 后重新配置必须重新创建视图")
    }

    /// 验收风险：控制器经 reloadData 换整组 rowID 时，可见 cell 必须重新调用 sectionViewFactory 并显示新行内容；
    /// 全新 rowID 不应误走同 ID 的 sectionViewUpdater 原地复用路径。
    func testReplaceWithNewRowIDsRebuildsVisibleSectionsWithoutUpdater() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView

        var factoryCalls = 0
        var updaterCalls = 0
        controller.sectionViewFactory = { _, _, _ in
            factoryCalls += 1
            return UIView()
        }
        controller.sectionViewUpdater = { _, _, _, _, _ in
            updaterCalls += 1
            return true
        }

        let oldRows = [metadataRow("old-0", text: "one"), metadataRow("old-1", text: "two")]
        controller.applyRows(oldRows, reason: .initial, following: true)
        settle(controller)
        XCTAssertEqual(factoryCalls, 2)
        let indexPath = IndexPath(row: 0, section: 0)
        guard let oldCell = table.cellForRow(at: indexPath) as? HMNativeRowCell,
              let oldView = oldCell.mountedSections["meta"]?.view else {
            XCTFail("old row 0 应可见并挂载 section 视图")
            return
        }

        let newRows = [metadataRow("new-0", text: "three"), metadataRow("new-1", text: "four")]
        controller.applyRows(newRows, reason: .replace, following: true)
        settle(controller)

        XCTAssertEqual(controller.rows.map(\.id), newRows.map(\.id))
        XCTAssertEqual(controller.geometry.items, newRows.map(\.id))
        XCTAssertEqual(factoryCalls, 4, "2 个新 rowID 各触发一次 factory（旧行视图不复用）")
        XCTAssertEqual(updaterCalls, 0, "全新 rowID 不得走同 ID updater 复用路径")
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 0)
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        guard let newCell = table.cellForRow(at: indexPath) as? HMNativeRowCell,
              let newView = newCell.mountedSections["meta"]?.view else {
            XCTFail("replace 后 new row 0 应可见并挂载新的 section 视图")
            return
        }
        XCTAssertEqual(newCell.representedRowID, newRows[0].id)
        XCTAssertEqual(newCell.mountedRowID, newRows[0].id)
        XCTAssertTrue(newView !== oldView, "可见 cell 上必须是新行 ID 的 section 视图")
        XCTAssertEqual(metadataText(in: controller.rows[0]), "three")
        if let payload = newCell.mountedSections["meta"]?.payload,
           case .metadata(let meta) = payload {
            XCTAssertEqual(meta.lineText, "three")
        } else {
            XCTFail("new row 0 payload 应为 .metadata")
        }
        if newCell === oldCell {
            // UIKit 通常复用唯一可见 cell；仅当确实复用同一实例时才要求旧视图已被移除（不强制复用）。
            XCTAssertNil(oldView.superview, "若 cell 实例被 reloadData 复用，旧 section 视图必须已被移除")
        }
        XCTAssertEqual(table.rectForRow(at: indexPath).height, controller.geometry.height(at: 0), accuracy: 0.5)
        verifyFirstRevealAndJumpDelivery(controller)
    }

    @MainActor
    private final class JumpProbe: HMNativeTimelineTableControllerDelegate {
        var drags = 0
        var completed: [UUID] = []
        var aborted: [UUID] = []
        func didBeginUserDrag() { drags += 1 }
        func didCompleteJump(id: UUID, atBottom: Bool) { completed.append(id) }
        func didAbortJump(id: UUID) { aborted.append(id) }
    }

    private func verifyFirstRevealAndJumpDelivery(_ controller: HMNativeTimelineTableController) {
        let message = UUID()
        let oldMessage = UUID()
        let doc = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph("abcdefg")], width: 358, scale: 1)
        let row = HMNativeRowModel(id: .message(message), role: .assistant, topGap: 0,
                                   sections: [.init(id: "markdown", payload: .markdown(doc, isStreaming: true))])
        var received: [Int] = []
        controller.revealApplier = { _, _, state in received.append(state?["prose-0"] ?? -1) }
        controller.updateStreamingReveal(messageID: oldMessage, reveal: ["prose-0": 5])
        controller.applyRows([row], reason: .sessionSwitch, following: true, initialReveals: [message: ["prose-0": 2]])
        XCTAssertNil(controller.desiredRevealByMessage[oldMessage])
        XCTAssertNil(controller.revealByMessage[message])
        XCTAssertEqual(controller.desiredRevealByMessage[message]?["prose-0"], 2)
        controller.updateStreamingReveal(messageID: message, reveal: ["prose-0": 3]) // 排队期间又进了一帧
        settle(controller)
        XCTAssertEqual(received.first, 3, "首个 dequeue 不得显示全文或回放入队时的旧游标")
        XCTAssertEqual(controller.revealByMessage[message]?["prose-0"], 3)
        let probe = JumpProbe()
        controller.delegate = probe
        controller.dismissKeyboardOnDrag = false
        controller.notifyJumpCompleted(id: message, atBottom: true)
        controller.invalidateHostJump()
        controller.notifyJumpCompleted(id: message, atBottom: false)
        pumpRunLoop(turns: 2)
        XCTAssertEqual(probe.completed, [message], "新旧请求映射到同一锚点也不能收到旧的异步完成事件")
        controller.executeExternalCommand(.jumpToMessage(oldMessage))
        controller.scrollViewWillBeginDragging(controller.tableView)
        pumpRunLoop(turns: 2)
        XCTAssertEqual(probe.drags, 1)
        XCTAssertEqual(probe.aborted, [oldMessage])
        XCTAssertEqual(probe.completed, [message])
        XCTAssertNil(controller.jumpSession)
        controller.delegate = nil
        installProjectionProbes(controller)
        verifyStreamingProjection(controller)
    }

    /// unhosted target 不含顶层视图工厂。使用生产的前缀裁剪和 TextKit manager，记录每次真实 cell 回放。
    private final class ProjectedBody: UIView, HMNativeProjectedMarkdownView {
        var committedReveal: (() -> [String: Int]?)?
        var document: HMNativeMarkdownDocumentLayout?
        var applied: [String: Int]?
        let manager = HMNativeRevealLayoutManager()
        var changes = 0

        func applyReveal(_ reveal: [String: Int]?) {
            guard let document, let first = document.items.first else { return XCTFail("缺正文") }
            XCTAssertLessThanOrEqual(ceil(document.revealedPrefixHeight(for: reveal)), bounds.height,
                                     "显形时容器必须已能容纳整个前缀")
            if applied != reveal { changes += 1 }
            applied = reveal
            var prefix = HMNativeMarkdownRevealPrefix(reveal)
            manager.revealedUTF16Length = prefix.glyphClip(for: first) ?? 0
        }
    }

    private func installProjectionProbes(_ controller: HMNativeTimelineTableController) {
        controller.sectionViewFactory = { payload, _, _ in
            guard case .markdown(let doc, _) = payload else { return UIView() }
            let view = ProjectedBody(frame: CGRect(origin: .zero, size: doc.size))
            view.clipsToBounds = true
            view.document = doc
            return view
        }
        controller.sectionViewUpdater = { view, payload, _, _, _ in
            if case .markdown(let doc, _) = payload { (view as? ProjectedBody)?.document = doc }
            return true
        }
        controller.revealApplier = { view, _, state in (view as? ProjectedBody)?.applyReveal(state) }
    }

    /// 实际 flipped 表：首帧只有少量旧内容，收到超过一屏的正文。旧的 offset 方案会把旧行直接推到顶部。
    private func verifyStreamingProjection(_ controller: HMNativeTimelineTableController) {
        let table = controller.tableView
        let width = table.bounds.width
        let id = UUID()
        let status = HMNativeRowModel(id: .runningStatus, role: .chrome, topGap: 8, sections: [
            .init(id: "running", payload: .runningStatus(.init(startedAt: nil, active: true, showsDivider: true, scale: 1)))
        ])
        let old = turnHeaderRow("previous")
        let body = String(repeating: "中", count: 1000)
        let docWidth = HMNativeRowHeightCalculator.contentColumn(viewportWidth: width).width
        let doc = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(body)], width: docWidth, scale: 1)
        let row = HMNativeRowModel(id: .message(id), role: .assistant, topGap: 12, sections: [
            .init(id: "markdown", payload: .markdown(doc, isStreaming: true)), footerSection(id: "footer")
        ])
        let natural = layout(row, width: width)
        guard let item = doc.items.first, item.lineFragments.count > 3, let unit = doc.revealUnits.first else {
            return XCTFail("缺少多行正文夹具")
        }
        // 夹具是 BMP 汉字，UTF-16 行首 == 零基字符下标。
        let second = item.lineFragments[1].characterRange.location + 1
        let third = item.lineFragments[2].characterRange.location + 1
        XCTAssertGreaterThan(second, 2)
        XCTAssertGreaterThan(doc.size.height, table.bounds.height)
        let chromeHeight = natural.rowHeight - doc.size.height
        let bodyPath = IndexPath(row: 1, section: 0)
        let oldPath = IndexPath(row: 2, section: 0)
        controller.updateInsets(bottomObstruction: 100, topContentInset: 48)
        controller.applyRows([status, row, old], reason: .sessionSwitch, following: true,
                             precomputedLayouts: [row.id: natural], initialReveals: [id: [unit.id: 0]])
        settle(controller)
        let beforeY = table.contentOffset.y + table.bounds.height - table.rectForRow(at: oldPath).maxY
        XCTAssertEqual(table.rectForRow(at: bodyPath).height, chromeHeight, accuracy: 0.5)
        XCTAssertEqual(controller.layouts[1].sectionFrames[0].frame.height, 0)
        XCTAssertLessThan(table.contentSize.height, table.bounds.height)
        XCTAssertEqual(controller.currentBottomOffsetY(), -101)
        let transactions = controller.heightsOnlyInPlaceUpdateCount
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: 1])
        XCTAssertEqual(controller.pendingRevealRows, Set([row.id]))
        settle(controller)
        let firstHeight = ceil(item.lineFragments[0].bottom)
        let afterY = table.contentOffset.y + table.bounds.height - table.rectForRow(at: oldPath).maxY
        XCTAssertEqual(beforeY - afterY, firstHeight, accuracy: 1)
        XCTAssertEqual(table.rectForRow(at: bodyPath).height, chromeHeight + firstHeight, accuracy: 0.5)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, transactions + 1)
        let firstLayout = controller.layouts[1]
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: 2])
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        XCTAssertTrue(controller.pendingRowUpdates.isEmpty)
        XCTAssertTrue(controller.layouts[1] === firstLayout)
        guard let cell = table.cellForRow(at: bodyPath) as? HMNativeRowCell,
              let md = cell.mountedSections["markdown"]?.view as? ProjectedBody,
              let footer = cell.mountedSections["footer"]?.view else { return XCTFail("首行应可见") }
        XCTAssertEqual(md.frame.height, firstHeight)
        XCTAssertEqual(md.manager.revealedUTF16Length, 2)
        XCTAssertEqual(footer.frame.minY, firstHeight + HMNativeRowHeightCalculator.sectionSpacing)

        // 旧布局的换行与新 chunk、历史插入同拍到达：只使用新文档和最后游标，不能把旧布局补写回去。
        let longer = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(body + body)], width: docWidth, scale: 1)
        let updated = HMNativeRowModel(id: row.id, role: .assistant, topGap: 12, sections: [
            .init(id: "markdown", payload: .markdown(longer, isStreaming: false)), footerSection(id: "footer")
        ])
        let full = layout(updated, width: width)
        let older = (0..<30).map { turnHeaderRow("history-\($0)") }
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: second])
        controller.applyRows([status, updated, old] + older, reason: .historyAppend, precomputedLayouts: [row.id: full])
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: second + 1])
        settle(controller)
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        XCTAssertEqual(controller.layouts[1].rowHeight, chromeHeight + ceil(item.lineFragments[1].bottom))
        XCTAssertEqual(table.contentSize.height, controller.geometry.totalHeight, accuracy: 0.5)
        XCTAssertEqual(table.contentOffset.y, -101, accuracy: 1)
        guard case .markdown(let committed, _) = controller.layouts[1].sectionFrames[0].payload else {
            return XCTFail("正文不应被旧补丁移除")
        }
        XCTAssertTrue(committed === longer)

        // 浏览锚在旧消息上；尾行在排水中换行，补偿前缀和而不是拉回底部。
        controller.applyFollowingHint(false)
        controller.setOffsetRaw(160)
        let oldGeo = controller.geometry
        let offset = table.contentOffset.y
        guard let anchor = controller.readingAnchorRowIndex(in: oldGeo, offsetY: offset, boundsHeight: table.bounds.height,
                                                           insetBottom: controller.appliedInsetBottom), anchor > 1 else {
            return XCTFail("阅读锚夹具不足")
        }
        let anchorY = offset + table.bounds.height - oldGeo.prefixHeights[anchor + 1]
        controller.updateRows([updated], precomputedLayouts: [row.id: full], changedRowIDs: [row.id])
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: third])
        settle(controller)
        XCTAssertFalse(controller.following)
        XCTAssertEqual(controller.geometry.height(at: 1), chromeHeight + ceil(item.lineFragments[2].bottom))
        XCTAssertEqual(table.contentOffset.y + table.bounds.height - controller.geometry.prefixHeights[anchor + 1],
                       anchorY, accuracy: 1)
        controller.executeExternalCommand(.scrollToBottom(animated: false))
        settle(controller)
        XCTAssertTrue(controller.following)
        XCTAssertEqual(table.contentOffset.y, -101, accuracy: 1)
        // 追平、落定不二次跳高；换会话不能沿用排队中的旧进度，即使复用 UUID。
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: 2000])
        settle(controller)
        XCTAssertTrue(controller.layouts[1] === full)
        XCTAssertEqual(table.rectForRow(at: bodyPath).height, full.rowHeight, accuracy: 0.5)
        let finalCount = controller.heightsOnlyInPlaceUpdateCount
        controller.updateStreamingReveal(messageID: id, reveal: nil)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        XCTAssertNil(controller.revealByMessage[id])
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, finalCount)
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: third])
        controller.applyRows([row], reason: .sessionSwitch, initialReveals: [id: [:]])
        XCTAssertNil(controller.revealByMessage[id], "新会话游标不能提前污染同 UUID 的旧 cell")
        XCTAssertEqual(controller.desiredRevealByMessage[id], [:])
        settle(controller)
        XCTAssertEqual(controller.geometry.totalHeight, chromeHeight)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)

        // 同一 main 拍切会话后新到的 chunk 不能被异步 reset 丢掉，也不应先提交旧正文再做高度事务。
        let resetsBefore = controller.heightsOnlyInPlaceUpdateCount
        controller.applyRows([row], reason: .sessionSwitch, precomputedLayouts: [row.id: natural],
                             initialReveals: [id: [unit.id: 0]])
        controller.updateRow(updated, precomputedLayout: full)
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: second])
        settle(controller)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, resetsBefore)
        XCTAssertTrue(controller.layouts[0].projectingReveal(nil) === full)
        XCTAssertEqual(controller.geometry.totalHeight, chromeHeight + ceil(item.lineFragments[1].bottom))
        // 显式 refresh 但没传新布局：不能使用更早一份结构快照里的预计算结果。
        controller.applyRows([row], reason: .replace, precomputedLayouts: [row.id: natural])
        controller.applyRows([updated], reason: .replace, refreshRowIDs: [row.id])
        settle(controller)
        guard case .markdown(let latest, _) = controller.layouts[0].sectionFrames[0].payload else {
            return XCTFail("合并后的结构缺正文")
        }
        XCTAssertTrue(latest === longer)
        XCTAssertTrue(controller.layoutsByID[row.id] === controller.layouts[0])

        // 单一正文且无 topGap/页脚时，整行可以从零高开始，回滚到原行的排队进度无需刷新高度。
        let bare = HMNativeRowModel(id: row.id, role: .assistant, topGap: 0, sections: [row.sections[0]])
        let path = IndexPath(row: 0, section: 0)
        controller.applyRows([bare], reason: .sessionSwitch, initialReveals: [id: [unit.id: 0]])
        settle(controller)
        XCTAssertEqual(controller.geometry.totalHeight, 0)
        XCTAssertEqual(table.rectForRow(at: path).height, 0, accuracy: 0.5)
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: 1])
        settle(controller)
        XCTAssertEqual(table.rectForRow(at: path).height, firstHeight, accuracy: 0.5)
        let first = controller.layouts[0]
        let firstCount = controller.heightsOnlyInPlaceUpdateCount
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: second])
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: 1])
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        settle(controller)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        XCTAssertTrue(controller.layouts[0] === first)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, firstCount)

        // 跳转等待期间不动表；解除后按最后进度一次性补齐，不重放中间帧。
        let missing = UUID()
        controller.jumpSession = .init(targetID: missing, rowID: .message(missing),
                                       deadline: Date(timeIntervalSinceNow: 10), token: controller.jumpToken)
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: second])
        controller.updateStreamingReveal(messageID: id, reveal: [unit.id: third])
        pumpRunLoop(turns: 2)
        XCTAssertEqual(controller.pendingRevealRows, [row.id])
        XCTAssertTrue(controller.layouts[0] === first)
        XCTAssertEqual(controller.revealByMessage[id], [unit.id: 1])
        XCTAssertEqual(controller.desiredRevealByMessage[id], [unit.id: third])
        controller.cancelPendingJumpSession(notify: false)
        controller.scheduleFlush()
        settle(controller)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, firstCount + 1)
        XCTAssertEqual(table.rectForRow(at: path).height, ceil(item.lineFragments[2].bottom), accuracy: 0.5)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
    }

    private final class GestureTable: HMNativeFlippedTableView {
        var simulateDrag = false
        var simulateCoast = false
        override var isDragging: Bool { simulateDrag }
        override var isDecelerating: Bool { simulateCoast }
    }

    func testStreamingRevealFreezesAtCommittedProjectionUntilIdle() {
        let table = GestureTable(frame: .zero, style: .plain)
        let (window, controller) = makeAttachedController(tableView: table)
        defer { cleanup(window: window, controller: controller) }
        installProjectionProbes(controller)
        let id = UUID(), path = IndexPath(row: 0, section: 0)
        let text = String(repeating: "中", count: 90)
        let width = HMNativeRowHeightCalculator.contentColumn(viewportWidth: table.bounds.width).width
        let doc = HMNativeMarkdownDocumentLayout.make(blocks: [.paragraph(text)], width: width, scale: 1)
        let row = HMNativeRowModel(id: .message(id), role: .assistant, topGap: 12, sections: [
            .init(id: "md", payload: .markdown(doc, isStreaming: true))
        ])
        guard let first = doc.items.first, first.lineFragments.count > 2 else { return XCTFail("多行夹具") }
        controller.applyRows([row], reason: .initial, initialReveals: [id: [first.id: 1]])
        settle(controller)
        guard let cell = table.cellForRow(at: path) as? HMNativeRowCell,
              let body = cell.mountedSections["md"]?.view as? ProjectedBody else { return XCTFail("首帧应可见") }
        controller.setOffsetRaw(controller.currentBottomOffsetY())
        let oldHeight = controller.geometry.height(at: 0), oldOffset = table.contentOffset.y
        let before = controller.heightsOnlyInPlaceUpdateCount
        XCTAssertEqual(body.manager.revealedUTF16Length, 1)
        table.simulateDrag = true
        XCTAssertFalse(controller.canApplyRowUpdates())
        controller.updateStreamingReveal(messageID: id, reveal: [first.id: 2])
        XCTAssertEqual(body.manager.revealedUTF16Length, 2, "拖动不冻结同一行的逐字推进")
        let second = first.lineFragments[1].characterRange.location + 1
        controller.updateStreamingReveal(messageID: id, reveal: [first.id: second])
        controller.flushPending()
        XCTAssertEqual(body.manager.revealedUTF16Length, 2)
        XCTAssertEqual(table.contentOffset.y, oldOffset, "following 拖动中不抢 offset")
        XCTAssertEqual(controller.revealByMessage[id], [first.id: 2])
        let offline = HMNativeRowCell(style: .default, reuseIdentifier: HMNativeRowCell.reuseIdentifier)
        controller.configureCell(offline, at: 0) // 同 cellForRowAt 的配置入口，模拟预取后暂未显示。
        guard let preview = offline.mountedSections["md"]?.view as? ProjectedBody else { return XCTFail("离屏正文") }
        XCTAssertEqual(preview.applied, [first.id: 2])

        controller.applyFollowingHint(false)
        let older = HMNativeRowModel(id: .message(UUID()), role: .assistant, topGap: 8, sections: [metadataSection("old")])
        controller.applyRows([row, older], reason: .historyAppend)
        controller.flushPending()
        XCTAssertEqual(controller.rows.count, 2, "安全历史纯插入不被揭示挡住")
        let expanded = HMNativeMarkdownDocumentLayout.make(blocks: [
            .paragraph(text), .quote("引用"), .bullet(level: 0, text: "列表"), .rule,
            .code(language: "swift", content: "let x = 1"), .table(header: ["列"], rows: [["值"]]), .paragraph(text)
        ], width: width, scale: 1)
        let next = HMNativeRowModel(id: row.id, role: .assistant, topGap: 20, sections: [
            .init(id: "md", payload: .markdown(expanded, isStreaming: true))
        ])
        let full = layout(next, width: table.bounds.width)
        let oldest = HMNativeRowModel(id: .message(UUID()), role: .assistant, topGap: 8, sections: [metadataSection("oldest")])
        let latest = Dictionary(uniqueKeysWithValues: expanded.revealUnits.dropLast().map { ($0.id, $0.charCount) })
        controller.applyRows([next, older, oldest], reason: .historyAppend, precomputedLayouts: [row.id: full])
        controller.updateStreamingReveal(messageID: id, reveal: latest)
        table.simulateDrag = false
        table.simulateCoast = true
        controller.flushPending()
        XCTAssertEqual(controller.rows.count, 3, "混合更新先 isolatedHistoryInsert")
        XCTAssertEqual(controller.pendingStructural?.waitsForIdle, true)
        XCTAssertEqual(controller.geometry.height(at: 0), oldHeight)
        XCTAssertEqual(controller.desiredRevealByMessage[id], latest)
        XCTAssertEqual(controller.revealByMessage[id], [first.id: 2])
        controller.tableView(table, willDisplay: offline, forRowAt: path)
        XCTAssertEqual(preview.manager.revealedUTF16Length, 2)
        XCTAssertEqual(body.manager.revealedUTF16Length, 2)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, before)

        table.simulateCoast = false
        controller.settleUserScroll()
        settle(controller)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, before + 1)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        XCTAssertEqual(controller.revealByMessage[id], latest)
        XCTAssertTrue(body.document === expanded)
        XCTAssertEqual(body.applied, latest)
        XCTAssertEqual(body.bounds.height, ceil(expanded.revealedPrefixHeight(for: latest)))
        XCTAssertEqual(table.rectForRow(at: path).height, full.projectingReveal(latest).rowHeight, accuracy: 0.5)
        controller.tableView(table, willDisplay: offline, forRowAt: path)
        XCTAssertEqual(preview.applied, latest)
        XCTAssertTrue(preview.document === expanded)
        XCTAssertEqual(preview.bounds.height, body.bounds.height)

        controller.activeAnimator = UIViewPropertyAnimator(duration: 1, curve: .linear, animations: nil)
        let changes = body.changes
        controller.clearCachedReveal(messageID: id)
        controller.flushPending()
        XCTAssertNil(controller.desiredRevealByMessage[id])
        XCTAssertEqual(controller.revealByMessage[id], latest)
        XCTAssertEqual(body.applied, latest, "跨行 nil 也必须等待恢复全高")
        controller.activeAnimator = nil
        controller.settleUserScroll()
        settle(controller)
        XCTAssertNil(controller.revealByMessage[id])
        XCTAssertTrue(controller.layouts[0] === full)
        XCTAssertEqual(body.bounds.height, expanded.size.height)
        XCTAssertNil(body.applied)
        XCTAssertEqual(body.changes, changes + 1)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, before + 2)
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        controller.tableView(table, willDisplay: offline, forRowAt: path)
        XCTAssertNil(preview.applied)
        XCTAssertEqual(preview.bounds.height, expanded.size.height)

        // 跳转可放行纯插入，但随页到达的同 ID 旧行替换仍要和缩短投影一起等待。
        let missing = UUID()
        controller.jumpSession = .init(targetID: missing, rowID: .message(missing),
                                       deadline: Date(timeIntervalSinceNow: 10), token: controller.jumpToken)
        let extra = HMNativeRowModel(id: .message(UUID()), role: .assistant, topGap: 8, sections: [metadataSection("extra")])
        controller.updateStreamingReveal(messageID: id, reveal: [first.id: 1])
        controller.applyRows([row, older, oldest, extra], reason: .historyAppend, refreshRowIDs: [row.id])
        controller.flushPending()
        XCTAssertEqual(controller.rows.count, 4)
        XCTAssertTrue(controller.layouts[0] === full)
        XCTAssertNotNil(controller.pendingRowUpdates[row.id])
        XCTAssertNil(body.applied)
        controller.cancelPendingJumpSession(notify: false)
        controller.flushPending()
        settle(controller)
        XCTAssertTrue(body.document === doc)
        XCTAssertEqual(body.manager.revealedUTF16Length, 1)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, before + 3)
        controller.updateStreamingReveal(messageID: id, reveal: [first.id: second])
        controller.cancel()
        XCTAssertTrue(controller.pendingRevealRows.isEmpty)
        XCTAssertTrue(controller.desiredRevealByMessage.isEmpty)
        XCTAssertTrue(controller.revealByMessage.isEmpty)
        controller.tableView(table, willDisplay: offline, forRowAt: path)
        XCTAssertEqual(preview.manager.revealedUTF16Length, 0, "离场后迟到的离屏回放不得向旧短容器传全显")
    }

    // MARK: - 3) 高度变化 .inPlace（浏览态阅读锚）

    /// 验收风险：.inPlace 高度事务依赖翻转表上 beginUpdates/endUpdates 会重读 heightForRowAt；
    /// 同时验证 session 计数（inPlace+1、fallback==0）、cell/section 复用、锚行视觉位置漂移 ≤1pt。
    /// 夹具 18 行总高 ≤ ~843pt（全部可见），仅 row 0 增高；browsing 锚行（row ~16）的 Δprefix 补偿应精确等于行高增量。
    func testHeightIncreaseUsesInPlaceTransactionAndPreservesReadingAnchor() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView
        let width = table.bounds.width

        var factoryCalls = 0
        var updaterCalls = 0
        var lastUpdaterSize: CGSize = .zero
        controller.sectionViewFactory = { _, _, _ in
            factoryCalls += 1
            return UIView()
        }
        controller.sectionViewUpdater = { _, _, _, size, _ in
            updaterCalls += 1
            lastUpdaterSize = size
            return true
        }

        let rows: [HMNativeRowModel] = [metadataRow("row-0", text: "alpha")]
            + (1...17).map { turnHeaderRow("row-\($0)", turn: $0) }
        XCTAssertEqual(rows.count, 18)
        controller.applyRows(rows, reason: .initial, following: false)
        settle(controller)

        XCTAssertEqual(controller.rows.count, rows.count)
        XCTAssertFalse(controller.following, "following=false 的 initial 应进入 browsing，锚点补偿路径才会生效")
        let oldGeo = controller.geometry
        let oldOffset = table.contentOffset.y
        let oldBoundsHeight = table.bounds.height
        let insetBottom = controller.appliedInsetBottom
        let oldHeight = oldGeo.height(at: 0)
        guard let anchor = controller.readingAnchorRowIndex(in: oldGeo, offsetY: oldOffset,
                                                             boundsHeight: oldBoundsHeight,
                                                             insetBottom: insetBottom),
              oldGeo.items.indices.contains(anchor), anchor > 0 else {
            XCTFail("夹具应产生 row 0 之外的阅读锚行")
            return
        }
        let anchorID = oldGeo.items[anchor]
        let anchorScreenBefore = oldOffset + oldBoundsHeight - oldGeo.prefixHeights[anchor + 1]
        let factoryBefore = factoryCalls
        let updaterBefore = updaterCalls
        let indexPath = IndexPath(row: 0, section: 0)
        guard let cellBefore = table.cellForRow(at: indexPath) as? HMNativeRowCell,
              let viewBefore = cellBefore.mountedSections["meta"]?.view else {
            XCTFail("row 0 在浏览态初始应可见")
            return
        }

        let updatedRow = metadataRow("row-0", text: String(repeating: "高", count: 120))
        controller.updateRows([updatedRow], changedRowIDs: Set([updatedRow.id]))
        settle(controller)

        let newGeo = controller.geometry
        let expectedNewHeight = layout(updatedRow, width: width).rowHeight
        XCTAssertGreaterThan(expectedNewHeight, oldHeight + 5, "更新后的长文本必须显著增高")
        XCTAssertEqual(newGeo.height(at: 0), expectedNewHeight, accuracy: 0.5)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 1,
                       "高度变化默认走 .inPlace：只 beginUpdates/endUpdates 一次")
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0, ".inPlace 不得增加 fallback 计数")
        XCTAssertEqual(table.rectForRow(at: indexPath).height, newGeo.height(at: 0), accuracy: 0.5,
                       "翻转表 beginUpdates/endUpdates 后 rectForRow 高度必须重读为新账本高度")
        XCTAssertEqual(table.contentSize.height, newGeo.totalHeight, accuracy: 0.5,
                       "高度事务后 contentSize 必须等于新几何前缀和")
        for i in 1..<rows.count {
            XCTAssertEqual(newGeo.height(at: i), oldGeo.height(at: i), accuracy: 0.5,
                           "未更新行 row \(i) 高度应保持不变")
        }

        XCTAssertEqual(factoryCalls, factoryBefore, "高度事务不得重建 cell/section 视图（同 ID 同类型走 updater）")
        XCTAssertEqual(updaterCalls, updaterBefore + 1, "高度变化后可见 row 0 原地 configure 一次")
        guard let cellAfter = table.cellForRow(at: indexPath) as? HMNativeRowCell,
              let viewAfter = cellAfter.mountedSections["meta"]?.view else {
            XCTFail("高度更新后 row 0 仍应可见（锚点补偿后保留旧高度可见量）")
            return
        }
        XCTAssertTrue(cellAfter === cellBefore, "inPlace 高度事务必须保留 cell 实例")
        XCTAssertTrue(viewAfter === viewBefore, "同类型 section 应经 updater 复用视图")
        XCTAssertEqual(lastUpdaterSize.width, controller.layouts[0].sectionFrames[0].frame.width, accuracy: 0.5)
        XCTAssertEqual(lastUpdaterSize.height, controller.layouts[0].sectionFrames[0].frame.height, accuracy: 0.5,
                       "updater 收到的 section size 应是新布局高度")

        guard let newAnchor = newGeo.index(of: anchorID) else {
            XCTFail("锚行 ID 必须在新账本中存活")
            return
        }
        let newOffset = table.contentOffset.y
        let anchorScreenAfter = newOffset + table.bounds.height - newGeo.prefixHeights[newAnchor + 1]
        XCTAssertLessThanOrEqual(abs(anchorScreenAfter - anchorScreenBefore), 1.0,
                                 "browsing 模式仅高度变化：锚行视觉位置漂移必须 ≤1pt")
        XCTAssertEqual(newOffset - oldOffset,
                       newGeo.prefixHeights[newAnchor + 1] - oldGeo.prefixHeights[anchor + 1],
                       accuracy: 1.0, "targetOffset 补偿应等于锚行 Δprefix")
    }

    // MARK: - 4) 历史尾部 append（insertRows）

    /// 验收风险：更早历史追加到 rows 尾部（视觉顶）是否走 insertRows（不 reloadData/不重算已有行），
    /// 新行 rectForRow/contentSize 有效，已有行本地 y 与贴底 offset 不变（视觉不跳）。
    func testHistoryAppendInsertsRowWithoutReloadAndKeepsLedgerConsistent() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView
        let width = table.bounds.width
        let rows = (0..<20).map { turnHeaderRow("row-\($0)", turn: $0 + 1) }
        controller.applyRows(rows, reason: .initial, following: true)
        settle(controller)

        let oldGeo = controller.geometry
        XCTAssertEqual(controller.rows.count, 20)
        let oldRects = (0..<20).map { table.rectForRow(at: IndexPath(row: $0, section: 0)) }
        let oldContentHeight = table.contentSize.height
        let oldOffset = table.contentOffset.y
        XCTAssertEqual(oldContentHeight, oldGeo.totalHeight, accuracy: 0.5)

        let appended = turnHeaderRow("row-20", turn: 21)
        let newRows = rows + [appended]
        XCTAssertTrue(controller.canRepresentAsPureInsert(newRows: newRows))
        XCTAssertTrue(controller.decelerationInsertIsLayoutNeutral(newRows: newRows))
        XCTAssertFalse(controller.decelerationInsertIsLayoutNeutral(newRows: [appended] + rows))
        let older = HMNativeTimelineTableController.PendingStructuralUpdate(
            rows: newRows, reason: .historyAppend, following: nil, precomputed: [:], refresh: [appended.id])
        XCTAssertTrue(controller.scrollInsertKeepsSurvivorHeights(older))
        var mixedRows = newRows
        mixedRows[0] = turnHeaderRow("row-0", topGap: 50)
        let mixed = HMNativeTimelineTableController.PendingStructuralUpdate(
            rows: mixedRows, reason: .historyAppend, following: nil, precomputed: [:], refresh: [rows[0].id])
        XCTAssertFalse(controller.scrollInsertKeepsSurvivorHeights(mixed))
        controller.applyRows(newRows, reason: .replace, following: true)
        settle(controller)

        XCTAssertEqual(controller.rows.map(\.id), newRows.map(\.id))
        XCTAssertEqual(controller.geometry.items, newRows.map(\.id))
        XCTAssertEqual(table.numberOfRows(inSection: 0), 21)
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 0, "纯追加走 insertRows，不是高度事务")
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)
        let newGeo = controller.geometry
        let appendedIndexPath = IndexPath(row: 20, section: 0)
        let appendedHeight = layout(appended, width: width).rowHeight
        XCTAssertEqual(newGeo.height(at: 20), appendedHeight, accuracy: 0.5)
        let appendedRect = table.rectForRow(at: appendedIndexPath)
        XCTAssertEqual(appendedRect.height, newGeo.height(at: 20), accuracy: 0.5,
                       "追加行 rectForRow 必须有效且等于账本高度")
        XCTAssertEqual(appendedRect.minY, newGeo.prefixHeights[20], accuracy: 0.5,
                       "追加行位于 rows 尾部（翻转表视觉顶侧）")
        XCTAssertGreaterThan(appendedRect.height, 0)
        for i in 0..<20 {
            let rect = table.rectForRow(at: IndexPath(row: i, section: 0))
            XCTAssertEqual(rect.height, oldRects[i].height, accuracy: 0.5, "已有行 row \(i) 高度不应变化")
            XCTAssertEqual(rect.minY, oldRects[i].minY, accuracy: 0.5,
                           "尾部追加不应改变已有行本地 y（翻转表视觉不动）")
        }
        XCTAssertEqual(table.contentSize.height, newGeo.totalHeight, accuracy: 0.5,
                       "追加后 contentSize 应等于新几何前缀和")
        XCTAssertEqual(table.contentSize.height - oldContentHeight, appendedHeight, accuracy: 0.5,
                       "contentSize 增量应恰为新行高度")
        XCTAssertLessThanOrEqual(abs(table.contentOffset.y - oldOffset), 1.0,
                                 "following 下尾部追加不应移动贴底 offset（视觉不跳）")
    }

    // MARK: - 5) 不自动测量约束

    /// 验收风险：误开 automaticDimension / >0 估算行高会让离屏行用估算值撑大 contentSize 并触发自撑高测量。
    /// 只读控制器/view 配置，不创建窗口。
    func testFixedHeightTableAndCellConfigurationAvoidsAutomaticMeasurement() {
        let controller = HMNativeTimelineTableController()
        defer {
            controller.cancel()
            controller.jumpTimeoutTask?.cancel()
            controller.jumpTimeoutTask = nil
        }
        controller.loadViewIfNeeded()
        let table = controller.tableView

        XCTAssertTrue(table is HMNativeFlippedTableView, "控制器必须使用翻转 UITableView 子类")
        XCTAssertNotEqual(table.rowHeight, UITableView.automaticDimension, "固定高度模式不得使用 automaticDimension")
        XCTAssertEqual(table.rowHeight, 44, accuracy: 0.001,
                       "rowHeight 仅为占位默认值，实际高度由 delegate 账本返回")
        XCTAssertEqual(table.estimatedRowHeight, 0, accuracy: 0.001,
                       "estimatedRowHeight=0 强制精确行高，避免离屏行估算撑大 contentSize")
        XCTAssertFalse(table.estimatedRowHeight > 0, "控制器不得设置 >0 的估算行高")
        XCTAssertTrue(table.dataSource === controller)
        XCTAssertTrue(table.delegate === controller)
        XCTAssertTrue(table.separatorStyle == .none)
        XCTAssertFalse(table.allowsSelection)
        XCTAssertFalse(table.insetsContentViewsToSafeArea)
        XCTAssertTrue(table.contentInsetAdjustmentBehavior == .never)
        XCTAssertEqual(table.accessibilityIdentifier, "hm-native-timeline-table")
        XCTAssertEqual(controller.numberOfSections(in: table), 1)

        let t = table.transform
        XCTAssertEqual(t.a, 1, accuracy: 0.0001, "翻转表不翻转 x")
        XCTAssertEqual(t.b, 0, accuracy: 0.0001)
        XCTAssertEqual(t.c, 0, accuracy: 0.0001)
        XCTAssertEqual(t.d, -1, accuracy: 0.0001, "翻转表必须 scaleY=-1")
        XCTAssertEqual(t.tx, 0, accuracy: 0.0001)
        XCTAssertEqual(t.ty, 0, accuracy: 0.0001)

        let emptyPath = IndexPath(row: 0, section: 0)
        XCTAssertEqual(controller.tableView(table, heightForRowAt: emptyPath), 0, accuracy: 0.001,
                       "空账本越界行返回 0，不估算")
        XCTAssertEqual(controller.tableView(table, estimatedHeightForRowAt: emptyPath), 0, accuracy: 0.001)

        let cell = HMNativeRowCell(style: .default, reuseIdentifier: HMNativeRowCell.reuseIdentifier)
        let ct = cell.contentView.transform
        XCTAssertEqual(ct.a, 1, accuracy: 0.0001)
        XCTAssertEqual(ct.b, 0, accuracy: 0.0001)
        XCTAssertEqual(ct.c, 0, accuracy: 0.0001)
        XCTAssertEqual(ct.d, -1, accuracy: 0.0001, "cell.contentView 必须反翻转回正向")
        XCTAssertTrue(cell.selectionStyle == .none)
        XCTAssertFalse(cell.clipsToBounds)
        XCTAssertFalse(cell.contentView.clipsToBounds)
        XCTAssertTrue(cell.contentContainer.superview === cell.contentView, "contentView 内只放 contentContainer")
        XCTAssertTrue(cell.contentContainer.translatesAutoresizingMaskIntoConstraints, "纯 frame 布局，禁用 AutoLayout 约束")
        XCTAssertTrue(cell.contentContainer.autoresizingMask.isEmpty)
        XCTAssertEqual(cell.contentView.subviews.count, 1, "contentView 仅包含 contentContainer")
    }

    // MARK: - 6) 空态行（可用视口高）

    /// 验收风险：空态行高必须等于 bounds − insetTop − insetBottom + topGap（而非行模型里传入的静态高度），
    /// 且空态宿主由 emptyStateViewFactory 提供、frame 铺满 contentContainer。
    func testEmptyStateRowFillsAvailableViewportAndHostsFactoryView() {
        let (window, controller) = makeAttachedController()
        defer { cleanup(window: window, controller: controller) }
        let table = controller.tableView

        var factoryCalls = 0
        var hostView: UIView?
        controller.emptyStateViewFactory = { _, _ in
            factoryCalls += 1
            let view = UIView()
            hostView = view
            return view
        }

        // 故意传 100（非 available）：控制器 makeEmptyStateLayout 应改用当前可用视口高。
        let row = HMNativeRowModel(id: .emptyState, role: .chrome, topGap: 0, sections: [],
                                   emptyStateViewportHeight: 100)
        controller.applyRows([row], reason: .initial, following: true)
        settle(controller)

        XCTAssertEqual(controller.rows.count, 1)
        XCTAssertEqual(factoryCalls, 1, "空态宿主工厂应被调用一次")
        let available = table.bounds.height - controller.appliedInsetTop - controller.appliedInsetBottom
        XCTAssertGreaterThan(available, 0.5)
        let expectedHeight = available + row.topGap
        XCTAssertEqual(controller.geometry.height(at: 0), expectedHeight, accuracy: 0.5,
                       "空态行高必须铺满可用视口（bounds − insetTop − insetBottom + topGap）")
        XCTAssertEqual(table.rectForRow(at: IndexPath(row: 0, section: 0)).height, expectedHeight, accuracy: 0.5)
        XCTAssertFalse(controller.emptyStateHeightNeedsSync(), "空态高度已与 available 同步时不应反复触发高度事务")
        XCTAssertEqual(controller.heightsOnlyInPlaceUpdateCount, 0)
        XCTAssertEqual(controller.heightsOnlyFallbackCount, 0)

        guard let cell = table.cellForRow(at: IndexPath(row: 0, section: 0)) as? HMNativeRowCell else {
            XCTFail("空态行应创建可见 cell")
            return
        }
        XCTAssertTrue(cell.mountedSections.isEmpty)
        XCTAssertTrue(cell.mountedSectionOrder.isEmpty)
        XCTAssertFalse(cell.emptyStateIsPlaceholder)
        XCTAssertTrue(cell.emptyStateView === hostView, "空态宿主必须是 factory 返回的视图")
        XCTAssertTrue(hostView?.superview === cell.contentContainer)
        assertRect(cell.contentContainer.frame, equals: controller.layouts[0].contentFrameInCell, accuracy: 0.5,
                   "空态 contentContainer 应按 contentFrameInCell 摆放")
        if let hostView {
            assertRect(hostView.frame, equals: cell.contentContainer.bounds, accuracy: 0.5,
                       "空态宿主 frame 必须铺满 contentContainer")
        } else {
            XCTFail("hostView 必须由 emptyStateViewFactory 创建")
        }
    }
}
