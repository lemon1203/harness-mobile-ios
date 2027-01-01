# UI 统一审计 B：根页 / 抽屉 / 会话列表本机 vs 远程差异清单与布局建议

> 历史审计稿（build 107 基线）：行号/文件名可能已随后续拆分/删除漂移；当前事实以 `docs/ui-unification-audit.md` v1.14 与 `docs/source-map.md` 为准。


- 审计人：`frontend-ios-2`（只读代码审计，未改任何业务代码）
- 日期：2026-12-30
- 基线：build 107（`62c65bb`；`README.md:9,11,150`；含「根页运行中会话转圈从行尾移到标题前 14pt 槽」修复，见 `HMDrawerRowView.swift:23-49,93-99,117-132` 与 `README.md:11` ⑦）
- 范围：`HMRootContent/HMRootHeader/LocalSidebarPage/HMRootRemoteWorkspaceList/SidebarComponents/HMRootTypes/HMRootUtility/HMRootUtilitySheet/HMHalfDrawerContainer/RemoteConnectionsView/RemoteConnectionDetailView/RemoteSessionRowView/RemoteAddWorkspaceSheet/AddWorkspaceView/ConnectionRegistry/SessionDrawer(HMDrawerOverlay/HMDrawerRowView/HMDrawerModel/HMDrawerContextMenu)/SessionLocalMetadata/SessionSearchRules/ContentView`；参考 `_ref/opencode-mobile/ios/OpenCode/Drawer/HomeView+Drawer.swift`、`_ref/fish-pocket/app/DshIOS/Views/DrawerView.swift`（仅作布局思路，非像素硬约束）。
- 分类口径：**A** = 双方能力都有但 UI / 行为 / 文案 / 位置不一致；**B** = 本机或远程独有且合理保留；**C** = 远程能力缺失 → 隐藏 / 诚实占位 / 进功能 backlog；**D** = 已共享无差异。

## 1. 差异清单

| 编号 | 区域 | 子项 | 本机实现（文件:行 + 现象） | 远程实现（文件:行 + 现象） | 分类 | 用户可感知差异 | 统一建议 | 优先级 |
|---|---|---|---|---|---|---|---|---|
| R01 | 顶部 header | 无模型配置引导卡显示范围 | `HMRootContent.swift:61-65,156-202`：`showsModelSetupCard` 基于 `chat.isReady` 且（`chat.models` 为空 或 `chat.selectedModel == nil`），卡片「还没有可用模型 / 去配置模型」 | 同卡片在 `.remote` 来源下仍显示，读的是**本机** `chat.models` | A | 查看远程电脑会话时看到与远程无关的本机模型配置提示 | 仅在 `source == .local` 显示；若远程模型配置需提示，另起明确标注「本机模型」的条目 | P1 |
| R02 | 数据源行 | 状态与重试入口 | `HMRootHeader.swift:273-330`：「本机」行尾「运行中 / 启动中 / 异常」+ `!chat.isReady` 时同行「重试」按钮（310-325） | `HMRootHeader.swift:333-391,394-429`：行尾「xx ms / 在线 / 连接中 / 离线 / 未连接 / 需重新配对」+ chevron 线路入口；**行内无重试按钮**，重试在离线空态 `HMRootRemoteWorkspaceList.swift:378-396` 或下拉刷新 `HMRootContent.swift:102-112` | A | 本机异常一键重试在数据源行；远程离线要点进列表空态或下拉 | 统一「数据源行状态 + 行内重试/修复」：离线/异常态在行尾显示重试胶囊，延迟 ms 保留为远程附加信息 | P1 |
| R03 | 搜索 | 提交搜索与命中范围 | `HMRootHeader.swift:240-258`：`submitSearch` 仅 `case .local` 调用 `chat.searchSessions(text)`；`LocalSidebarPage.swift:96-132` 本地标题/工作区/标签匹配 ∪ 服务端 `searchIDs` | `HMRootHeader.swift:242` 直接 `return`；`HMRootRemoteWorkspaceList.swift:124-135,148-178` 仅对已加载会话做 `SessionSearchQuery.matches(title:preview:workspaceTitle:tags)` | A | 回车提交在本机可搜服务端全文，远程只过滤已加载列表；远程可按 preview 命中，本机 SessionRow 无 preview 字段 | 搜索入口/交互统一，远程补齐服务端搜索（见 C01）；在补齐前于提交时给「仅筛选已加载会话」诚实提示 | P1 |
| R04 | 数据源行 | 选中态无障碍 trait | `HMRootHeader.swift:306-308`：`accessibilityLabel + accessibilityHint + accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)` | `HMRootHeader.swift:355` 仅 `accessibilityLabel("\(profile.name)，\(remoteStatusText(state))")`，无 `.isSelected` | A | VoiceOver 无法区分当前选中的远程电脑 | 给 `remoteSourceRow` 补同样的 `.isSelected` trait 与 status hint | P2 |
| R05 | 主体分组 | 置顶 / 工作区 / 未分组 / 空壳组 | `LocalSidebarPage.swift:215-225,273-348,350-377`：置顶 + 全部 `displayedWorkspaces`（空组显示「这个工作区还没有会话」）+ `orphanSection`（`chat.workspaces.isEmpty ? "默认工作区" : "其他会话"`） | `HMRootRemoteWorkspaceList.swift:148-178,236-269`：置顶 + `visibleGroups`；仅默认/无搜索/非 onlyArchived 且 `workspaceItems` 非空时显示 0 会话真实工作区；未分组组标题来自 `group.title`（`RemoteConnectionModels.swift:209+`） | A | 未分组标题「其他会话 / 默认工作区」vs 远程「未分组」；空工作区显示条件不同 | 统一分组标题与空壳规则：两组都显示真实 0 会话工作区（默认态），搜索/仅归档隐藏空壳；未分组统一命名「未分组」 | P1 |
| R06 | 工作区组 header | 组件复用 | `LocalSidebarPage.swift:278-286` 用共享 `HMSidebarWorkspaceHeader`（`SidebarComponents.swift:84-156`：14pt folder/folder.fill、14pt semibold 标题、12pt 计数、pin.fill、44pt、leading 12） | `HMRootRemoteWorkspaceList.swift:448-505` 自绘 `remoteGroupHeaderButton`（同样 14pt icon、14pt semibold 标题、12pt 计数、pin.fill、44pt、leading 12，标题额外 `.lineLimit(1)`） | A | 视觉基本一致，但两套实现，标题截断/无障碍/后续改动易分叉 | 远程改用 `HMSidebarWorkspaceHeader`，把 `lineLimit(1)` 与 `collapsedGroupIDs` 状态接入共享组件 | P2 |
| R07 | 工作区折叠 | 持久化粒度 | `LocalSidebarPage.swift:76-94`：全局 key `harness-mobile.sidebar.collapsed-workspaces.v1` | `HMRootRemoteWorkspaceList.swift:55-70,348-353`：每档案 key `harness-mobile.root.remote.collapsed.<uuid>.v1` | A | 切换电脑后折叠态不共享（远程合理按电脑隔离，但与本机口径不一） | 明确产品口径：折叠为「视图偏好」→ 统一本机 1 组 + 每远程档案 1 组，文案/存储命名对齐 | P2 |
| R08 | 会话行 | 当前会话高亮 | `LocalSidebarPage.swift:424-439`：`isCurrent: !archived && row.id == chat.currentSessionID` → `HMDrawerRowView.swift:65-77,133-135,143` 浅灰底 + semibold + `.isSelected` | `HMRootRemoteWorkspaceList.swift:599-617`：**`isCurrent: false` 硬编码**（旧死代码 `HMDrawerModel.swift:254` 有 `isCurrent: row.id == currentSessionID`，但当前根页没有把 active remote sessionID 传入） | A | 打开远程会话后回抽屉，列表不显示哪一条是当前会话 | 把 `ContentView.activeRemoteRow?.id`（当前仅在 `.remote` 匹配时高亮，`ContentView.swift:62-65`）作为 `activeRemoteSessionID` 传入 `HMRootRemoteWorkspaceList`，按 profile+session 比对设置 `isCurrent` | **P0** |
| R09 | 会话行 | 删除中 / 写 pending 进度 | `LocalSidebarPage.swift:440-463`：删除中在行尾叠加 18pt `ProgressView(.mini, warning)`，`padding(.trailing, 14)`；`deleteBlocked` 禁选（418-419） | `HMRootRemoteWorkspaceList.swift:597-617`：session 级 `isWritePending(sessionID:)` 只让 `remoteWritesDisabled=true` 禁用菜单写项，**行尾无进度指示**；工作区级 pending 在工作区头显示 `ProgressView`（561-567） | A | 远程会话重命名/归档/置顶在途时行内无反馈，易重复长按 | 在 `HMDrawerRowView` 增加统一的 `trailingAccessory`（`HMDrawerRowView.swift:33,131` 已预留 `trailingAccessoryWidth`），远程写 pending 与本机删除中共用行尾转圈 | P1 |
| R10 | 会话行 | 归档行点击提示 | `LocalSidebarPage.swift:445-448`：`showDeleteNotice("已归档，取消归档后可查看", isError: true)` → 红色警告卡 | `HMRootRemoteWorkspaceList.swift:621-624`：`showLocalNotice("已归档对话暂时无法查看，请取消归档后查看")` → `HMNotice(tone: .warning)`（233-235） | A | 文案与提示条样式不同 | 共用同一文案与 `HMNotice` 样式；归档行点击均用 warning 而非 error | P2 |
| R11 | 会话行 | attention 判定 | `LocalSidebarPage.swift:420-423`：`row.id == chat.currentSessionID && chat.pendingApproval != nil ? .attention : .none`（仅当前会话有审批才橙点） | `HMRootRemoteWorkspaceList.swift:593-596`：`row.pendingInteraction == nil ? .none : .attention`（任意会话有待处理即橙点，并触发 `notifyRemoteAttention` 949-961） | A | 远程能一眼看到其它会话待审批；本机只看当前会话 | 统一为「任意会话有真实待办即 .attention」，本机 `pendingApproval` 若仅当前会话可得则明确标注限制 | P1 |
| R12 | 会话菜单 | 「刷新」动作可见性 | `HMDrawerAction.refresh` 已定义并实现 `LocalSidebarPage.swift:717-718`（`chat.loadSessions()`），但 `HMDrawerContextMenu.swift:118-153` 本机分支**未渲染「刷新」按钮**，accessibility 也无（194-203） | `HMDrawerContextMenu.swift:105-106` 渲染「刷新远程会话」；`HMRootRemoteWorkspaceList.swift:664-666` 调 `onRefresh()`；`HMDrawerRowView.swift:170` 有 accessibility 动作 | A | 同一刷新能力仅远程长按可见 | 本机菜单补「刷新会话」（`perform(.refresh, row)`）并补 accessibility 动作，标题统一「刷新会话」/「刷新远程会话」按来源 | P1 |
| R13 | 会话菜单 | 写权限裁剪提示 | 本机无权限门控，所有会话写项直接可点（`LocalSidebarPage.swift:424-439`、`HMDrawerContextMenu.swift:118-153`） | `HMRootRemoteWorkspaceList.swift:207-221,607-617,634-637`：`files.write` / `input` / `dispatch` 分别控制 canPin/canRename/canFork/canArchive/canUnarchive；`remoteWritesDisabled` 时静默 `.disabled` 或隐藏（`HMDrawerContextMenu.swift:86-110`） | A | 远程无权限时菜单项静默消失/灰掉，无「为什么」说明 | 统一权限策略：能禁用则保留菜单项 + `.disabled` + 说明「缺少 files.write / input / dispatch 权限」，不要静默消失 | P1 |
| R14 | 会话菜单 | 归档行 accessibility 动作 | `HMDrawerRowView.swift:182-187`：任务提醒、取消归档、复制会话 ID（**缺「标签」**，尽管 context menu `HMDrawerContextMenu.swift:72-73` 有） | `HMDrawerRowView.swift:150-156`：标签、任务提醒、取消归档、复制会话 ID | A | 本机 VoiceOver 归档行无法加标签 | 本机归档行 accessibility 补「标签」动作，与远程/自身菜单对齐 | P2 |
| R15 | 工作区菜单 | 添加目录 | `LocalSidebarPage.swift:325-330` 统一显示「添加目录」，点击弹 `LocalWorkspacePrompt.addDirectoryUnsupported` → `LocalSidebarPage.swift:553,563`「当前本机引擎不支持多目录工作区 / 当前本机 DSH 0.3 引擎没有多目录工作区 API」 | `HMRootRemoteWorkspaceList.swift:536-545,810-818` 仅在 `filesWriteAllowed` 时显示，点击弹路径输入「例如：/Users/name/project 或 D:\project」，调用 `state.addWorkspaceDirectory`；离线/需修复时 `.disabled(blocked)`（510） | A | 两端菜单项同名，一端真实一端诚实占位；远程离线时仅灰掉不说明 | 保留本机诚实占位（B/C 属性），远程补禁用说明；入口文案可区分「添加目录（电脑端）」 | P1 |
| R16 | 工作区菜单 | 删除工作区去处文案 | `LocalSidebarPage.swift:564-565`：「目录和会话记录都会保留，相关会话会显示在「其他会话」中」 | `HMRootRemoteWorkspaceList.swift:784-785`：「目录和会话记录会保留，其会话将显示在「未分组」下」 | A | 同一删除动作描述的目标分组名不同 | 与 R05 统一分组命名后同步文案 | P2 |
| R17 | 新建会话 | 工作区 `+` 行为 / 进度 / 错误反馈 | `LocalSidebarPage.swift:287-302`：`Task { _ = await chat.startNewSession(in: workspace); if let id = chat.currentSessionID { onOpenChat(id) } }`；**忽略 `Bool` 返回值、无 in-flight 指示、失败无提示**，失败时仍可能用旧 `currentSessionID` 打开错误会话 | `HMRootRemoteWorkspaceList.swift:560-589`：`isWritePending(workspaceID:)` 显示 `ProgressView` 并防重复；`state.createSession`（`RemoteConnectionState+WriteActions.swift:549-586`）成功返回新行才 `onOpenRow(row)`，失败经 `archivedActionError` + `remoteArchivedNotices`（976-985）显示真实错误，不误打开 | A | 本机建会话失败静默/错开旧会话；远程有进度与真实错误 | 本机 `let ok = await chat.startNewSession(in: workspace)` 仅 `ok == true` 才 `onOpenChat`，并加 `+` 的 in-flight 转圈与 `deleteNoticeBanner` 错误提示 | **P0** |
| R18 | 新建会话 | 工作区 `+` 权限门控 | `LocalSidebarPage.swift:287-302`：所有工作区始终显示 `+`（无权限/忙碌判断） | `HMRootRemoteWorkspaceList.swift:568-588`：仅 `dispatchAllowed` 显示 `+`，`remoteConnectionWriteBlocked` 时 `.disabled(...).opacity(0.45)` 并把 hint 改为「远程电脑当前离线或正在读取，暂时无法新建」 | A | 远程离线/缺 dispatch 时 `+` 隐藏或变淡，本机无对应状态 | 本机按 `chat.isReady` / `isSending` 门控 `+` 并给明确 hint；远程无 dispatch 权限时保留 `+` 禁用态 + 说明而非隐藏 | P1 |
| R19 | 新建工作区 | Sheet 形态与流程 | `ContentView.swift:611-635` → `AddWorkspaceView.swift:1-113`：本机单名称输入（50pt 圆角 15 卡 + info 说明），`createWorkspace(title:)` 建沙盒目录 + workspace/create/rename，成功即 dismiss，失败 `HMNotice` | `ContentView.swift:611-635` → `RemoteAddWorkspaceSheet.swift:17-103,586-663`：profileCard + 连接/权限提示 + 目录根/逐层浏览/新建文件夹 + 底部 `createPanel`（路径 + 可选名称 + 主按钮「正在创建工作区…」）；`createWorkspace()`（860-882）成功后 dismiss，失败 `createError` | A | 两端入口位置一致，但远程流程显著更长且状态/权限反馈更完整 | 入口与取消 / 成功 / 失败反馈口径统一；保留远程目录浏览必要步骤，但把「当前目录 / 权限 / 离线」状态卡与本机 info 卡统一为 `HMNotice` 风格 | P1 |
| R20 | 空态 | 无会话 / 空工作区 / 无搜索结果 | `LocalSidebarPage.swift:227-229,342-343,368,410-412`：`HMSidebarEmptyHint`（13pt tertiary，左对齐，无按钮），文案「暂无会话 / 这个工作区还没有会话 / 没有匹配的已归档会话」 | `HMRootRemoteWorkspaceList.swift:250-256,356-421`：纯 `Text` 13pt tertiary + 状态按钮（离线「重试」/修复「重新配对」/连接中 `ProgressView`），文案「还没有可显示的会话 / 没有匹配的会话 / 暂无已归档会话」 | A | 空态文案与操作按钮不统一；本机默认态无「新建会话」引导 | 统一空态组件（图标+主文案+按需主按钮），本机空态补「新建会话」快捷入口，远程保留状态按钮 | P1 |
| R21 | 反馈条 | 提示条样式与自动消失 | `LocalSidebarPage.swift:781-832`：自定义 14pt 圆角卡，成功 6s 自动消失、错误常驻，带关闭圆钮 | `HMRootRemoteWorkspaceList.swift:233-235,335-346,963-971,976-986`：`HMNotice` + `localNotice` 3.5s / `archivedActionSuccess` 4s 自动清 / 错误常驻 | A | 成功提示停留时长 6s vs 4s / 3.5s，卡片样式不同 | 统一为 `HMNotice`（或统一卡片），成功 4s、错误常驻、统一关闭按钮与 VoiceOver | P2 |
| R22 | 反馈条 | 远程分组/动作横幅 | 本机无对应横幅（归档分组由本机 `session/list` 权威返回） | `HMRootRemoteWorkspaceList.swift:976-986`：`archivedGroupingNotice` / `archivedActionError` / `archivedActionSuccess` 三条 `HMNotice` 置顶 | A | 远程列表顶部可能同时出现多条状态横幅，本机无 | 合并为单一「远程状态横幅」槽位（按 warning > error > success 优先级）并从同一 `HMNotice` 组件渲染 | P2 |
| R23 | 画布之外 | 旧 `HMDrawerOverlay` 死代码分叉 | `HMDrawerOverlay.swift:5-770` **全仓 0 实例化**（`README.md:126-127` 记 build 69/70 起「保留但不挂载」）；其 header 用 `HMSidebarSearchField` + 本机/远程按钮切换器（551-657）、列表「已置顶/最近」+ `archiveEntry`（369-381,484-549）、footer「新建会话/电脑 + 扩展 + 设置」（664-741）、`HMDrawerModel`（`HMDrawerModel.swift:132-295`）、`HMDrawerLocalActionCoordinator`（`HMDrawerContextMenu.swift:169-319`）与当前根页完全不同 | 同左（旧壳同时含本机/远程两套旧 UI） | A | 维护者/后续席位容易误改旧文件；旧壳里远程行 `hasContextMenu:false`（`HMDrawerModel.swift:256`）、无工作区分组、无 48pt 玻璃底部栏 | 归档删除或显式标注 `@available(*, unavailable)` / 移入 `Legacy/` 并在 `docs/source-map.md` 标记死代码；禁止继续修改 | **P0** |
| R24 | 画布之外 | 旧 `RemoteConnectionsView` / `Detail` / `SessionRowView` 死代码分叉 | `RemoteConnectionsView.swift:4-127` **0 实例化**，且 `@StateObject private var registry = ConnectionRegistry()`（5）与 `ContentView.swift:8` 的 registry **不同实例**；`RemoteConnectionDetailView.swift:276-315` 用 `HMSidebarSearchField` + 「工作区 N / 已归档 M」筛选 chips；`RemoteSessionRowView.swift:23-43` 用 `HMSidebarSessionRowContent` + **行尾 7pt 绿色 running 圆点**（build 107 之前旧样式） | 同左，且 `RemoteConnectionDetailView.swift:415` 是 `RemoteSessionRowView` 唯一调用方 | A | 旧入口连配对写入独立 registry，与根页数据不同步；旧行视图与 build 107 行首 18pt 开口环分叉 | 删除或移入 `Legacy/`；若需保留电脑档案管理，改为复用 `ContentView.registry` 与 `HMDrawerRowView` | **P0** |
| R25 | 画布之外 | `SidebarComponents` 旧组件仅死代码使用 | `HMSidebarSearchField`（`SidebarComponents.swift:7-53`）、`HMSidebarFilterChip`（55-82）、`HMSidebarSessionRowContent`（158-186）仅被 R23/R24 死代码引用；当前根页用 `HMRootHeaderView` 玻璃搜索圆 + 底部筛选 dialog + `HMDrawerRowView` | 同左 | A | 组件目录同时存在「旧搜索框/旧行」与「新玻璃搜索/新行」，易误用 | 随 R23/R24 一并清理；`HMSidebarWorkspaceHeader`（84-156）与 `HMSidebarEmptyHint`（188-199）保留并推广给远程 | P2 |
| R26 | 置顶分组 | 置顶会话排序与构成 | `LocalSidebarPage.swift:196-204`：`chat.pinnedSessionIDs` 顺序，排除归档，按工作区组去重 | `HMRootRemoteWorkspaceList.swift:137-146`：`state.sessions` 返回顺序中 `row.pinned` 且未归档；`.onlyArchived` 时置顶组为空（138）；旧模型注释「服务端 /sessions 未给 pinned 排序字段」（`HMDrawerModel.swift:225`） | A | 本机置顶可按用户顺序排，远程置顶顺序由服务端返回顺序决定 | 后端补 pinned 排序字段后统一；当前在远程置顶组说明「按电脑端顺序」，避免误以为可拖动排序 | P2 |
| R27 | 底部入口 | 回收站与归档快捷入口位置 | 当前根页底部栏**无回收站入口**（`HMRootContent.swift:206-257` 仅 5 枚）；本机回收站/归档在设置二级页「存储与会话」（`SettingsView.swift:148`、`SettingsDetailPages.swift:660-669`）；旧 `SessionManagementView`（`SessionManagementView.swift:697-713`）与 `HMDrawerOverlay.archiveEntry`（`HMDrawerOverlay.swift:484-515`）均 0 实例化 | 远程无回收站；已归档通过底部「视图选项」→「仅显示已归档」查看（`HMRootContent.swift:80-91`、`HMRootTypes.swift:10-23`） | B | 本机回收站藏得较深；两端归档筛选入口一致 | 保留本机回收站于设置（合理），但可在底部筛选 dialog 增加「管理回收站与归档」跳转本机设置页的入口，不占根页底部常驻位 | P2 |
| R28 | 远程专属 | 网络线路 / 延迟 / 重连 / 诊断 | 无对应 | `HMRootHeader.swift:357-368` 每行尾 chevron → `RemoteNetworkLinesSheet`（`ContentView.swift:335-343`）；`HMRootHeader.swift:394-418` 延迟 ms + 绿/橙/红分档；`HMRootRemoteWorkspaceList.swift:378-396` 离线重试、357-375 修复配对 | B | 远程电脑有多线路/延迟/重连需求，本机无 | 合理保留；样式纳入统一数据源行规范（延迟 badge 视为远程专属 trailing） | P2 |
| R29 | 远程专属 | 配对 / 重新配对 / 删除电脑档案 | 无对应 | `HMRootHeader.swift:373-390` contextMenu「重命名电脑 / 重新配对 / 删除电脑」+ 底部「配对电脑」胶囊（`HMRootContent.swift:229-235`）；`HMRootRemoteWorkspaceList.swift:357-375` 修复按钮 | B | 电脑档案管理仅远程需要 | 合理保留；删除电脑的二次确认文案（`HMRootHeader.swift:93-104`）保持明确 | P2 |
| R30 | 能力缺口 | 远程服务端全文搜索 | `HMRootHeader.swift:253-257` 提交后 `chat.searchSessions(text)` (`SessionSearchQuery` 仅本机) | `HMRootHeader.swift:242` 直接返回；仅列表本地过滤（`HMRootRemoteWorkspaceList.swift:128-135`） | C | 远程长会话历史无法在手机端全文检索 | 后端补 `/sessions/search` 或复用 `search` 参数，接入 `HMRootSearchState.applySearchIDs`；未接入前在远程搜索结果顶部显示「仅筛选已加载会话」 | P1 |
| R31 | 能力缺口 | 远程回收站 / 彻底删除 / 导出日志 | `HMDrawerContextMenu.swift:137-151` 本机「复制会话 ID / 导出运行日志 / 归档会话 / 移入回收站 / 彻底删除」；`LocalSidebarPage.swift:719-779` 二次确认 + 删除中进度 | `HMRootRemoteWorkspaceList.swift:611-612` `canTrash:false, canPermanentDelete:false`；`HMDrawerContextMenu.swift:81-111` 远程分支只到「归档会话」，无回收站/导出日志；`HMDrawerRowView.swift:148-175` 同步隐藏 | C | 远程删除能力止于归档，无回收站/彻底删除/运行日志导出 | 隐藏而非假占位（当前做法正确）；若后端补远程回收站/日志下载再按同一 `HMDrawerAction` 打开 | P2 |
| R32 | 能力缺口 | 远程空白会话复用 | `ChatStore+Sessions.swift:251-263` `createOrReuseBlankSession(requestedWorkspace:)`，已有空白不另铸行 | `RemoteConnectionState+WriteActions.swift:549-580` 每次 `client.newSession(workspaceId:)` 新建；`RemoteConnectionModels.swift:163-165` 过滤 `blank == true` 的电脑端空会话 | C | 远程反复点 `+` 会铸多个空会话，但列表不展示它们 | 后端提供 blank 会话查询或 `newSession` 幂等复用；当前在 `+` 防重复转圈已缓解 | P2 |
| R33 | 容器 | 抽屉容器 / 手势 / 安全区 | `ContentView.swift:235-260`：两端共用 `HMHalfDrawerContainer(isPresented: $drawerPresented) { baseSessionPage } drawer: { HMRootHeaderView + Divider + HMRootContentView }`；`HMHalfDrawerContainer.swift:253-277` `drawerWidth = min(screen*0.75, 400)` | 同左 | D | 无 | 保持 | — |
| R34 | 顶部 header | 标题 + 玻璃搜索圆 / 展开胶囊 + 取消圆 | `HMRootHeader.swift:115-159,161-218`：`HMRootSearchState`（7-38）共享、44pt 玻璃圆、`.glassEffectUnion`/`.matchedGeometry`、`reduceMotion` 回退 | 同左 | D | 无 | 保持 | — |
| R35 | 数据源行 | 行结构 / 选中背景 / 44pt 热区 | `HMRootHeader.swift:273-330` 本机行：`surfaceMuted` 圆角 10、44pt、leading 12、semibold/regular + quietPrimaryOpacity | `HMRootHeader.swift:333-391` 远程行：同布局/背景/热区/字重/透明度 | D | 无（除 R02/R04 的状态与 trait 差异） | 抽取共享 `HMRootSourceRow` 进一步避免重复 | — |
| R36 | 归档筛选 | 三态筛选控件与持久化 | `HMRootContent.swift:80-91,96-98` + `HMRootTypes.swift:10-36`：「隐藏已归档 / 全部对话（显示已归档）/ 仅显示已归档」底部 confirmationDialog，UserDefaults 持久化 | 同左，两端 `visibleSessions` / `visibleGroups` 均按三态过滤 | D | 无 | 保持 | — |
| R37 | 会话行 | 共用行组件与 build 107 转圈位置 | `LocalSidebarPage.swift:415-464` 构造 `HMDrawerRow` 传 `HMDrawerRowView(titleLeadingInset: 34)`；`HMDrawerRowView.swift:23-49,93-99,117-145`：44pt、圆角 10、标题前 14pt 槽里 18pt 开口运行环、行尾 7pt attention/unread 圆点、归档灰显无指示 | `HMRootRemoteWorkspaceList.swift:592-632` 同样构造 `HMDrawerRow` 传 `HMDrawerRowView(titleLeadingInset: 34)`，build 107 转圈位置已同步 | D | 无（除 R08/R09/R10/R11 的传参差异） | 保持单一行组件，所有新状态通过 `HMDrawerRow` 参数扩展 | — |
| R38 | 本地元数据 | 标签 / 任务提醒与 scope 隔离 | `SessionLocalMetadata.swift:3-10,29-71` + `LocalSidebarPage.swift:256-267,678-683,481-488`：scope=`local`，`SessionTagEditorSheet` / `TaskNotificationSettingsSheet` | `HMRootContent.swift:133` scope=`remote(profileID:)`；`HMRootRemoteWorkspaceList.swift:850-864,884-902,641-644` 同两套 sheet | D | 无（元数据按 scope 隔离且不发远程写请求） | 保持 | — |
| R39 | 底部栏 | 两枚融合玻璃胶囊 | `HMRootContent.swift:30-31,47-49,74-78,204-275`：左 96pt（新建工作区 + 视图选项筛选），右 144pt（配对电脑 + 扩展 + 设置），48×48 图标 22pt，`bottomBarReservedHeight=64`，搜索聚焦淡出 | 同左，共享同一 `bottomBar` | D | 无 | 保持 | — |
| R40 | 空态 | 仅归档空态文案 | `LocalSidebarPage.swift:227-229`：「暂无已归档会话」/「没有匹配的已归档会话」 | `HMRootRemoteWorkspaceList.swift:408-413`：同文案 | D | 无 | 保持 | — |

**统计：A 26 / B 3 / C 3 / D 8（共 40 条）**。
（A = R01–R26；B = R27–R29；C = R30–R32；D = R33–R40。）

### 按 `capabilities` / `isRemote` / `source` 分支导致的可见差异（全量索引）

| 分支位置 | 条件 | 可见差异 |
|---|---|---|
| `HMRootContent.swift:103-112` | `switch source` | 下拉刷新：本机 `chat.loadSessions()`；远程 `state.load` + `probeCurrentLine` |
| `HMRootContent.swift:119-151` | `switch source` | 主列表：`LocalSidebarPage` vs `HMRootRemoteWorkspaceList`；无 profile 时「尚未配对远程电脑」 |
| `HMRootContent.swift:156-158` | `chat.isReady && models.isEmpty` | 无模型引导卡不分 source（R01） |
| `HMRootContent.swift:210-250` | 不分 source | 底部「配对电脑」在两端都可见 |
| `HMRootHeader.swift:242` | `case .local` | 提交搜索仅本机发 RPC（R03/R30） |
| `HMRootHeader.swift:273-330` vs `333-391` | local / remoteSourceRow | 状态文案、重试按钮、chevron、contextMenu（R02/R04/R28/R29） |
| `HMRootHeader.swift:394-429` | `needsRepair / status` | 延迟着色、离线/需重新配对文本 |
| `LocalSidebarPage.swift:96-132,415-439` | `archivedFilter / isSearching / archived / running / isCurrent` | 分组、置顶、归档、状态、删除禁用（R08/R10/R11/R17） |
| `HMRootRemoteWorkspaceList.swift:137-221` | `pinned / workspaceItems / archivedFilter / permissions` | 置顶排序、空壳组、写权限门控（R05/R18/R26） |
| `HMRootRemoteWorkspaceList.swift:356-421` | `needsRepair / status / archivedFilter` | 离线/连接中/修复/空态分支（R20） |
| `HMRootRemoteWorkspaceList.swift:448-465,509-589` | `isUngrouped / filesWriteAllowed / dispatchAllowed / isWritePending` | 工作区菜单与右侧 `+`/转圈（R09/R13/R15/R18） |
| `HMRootRemoteWorkspaceList.swift:592-682` | `isRemote:true / filesWriteAllowed / inputAllowed / dispatchAllowed / remoteWritesDisabled` | 行菜单与动作（R12/R13/R31） |
| `HMDrawerRowView.swift:80-91,147-206` | `isRemote / isArchived / isCachedOnly / isRemoteReadOnly` | 无障碍 hint、菜单与 accessibility actions（R12/R14/R31） |
| `HMDrawerContextMenu.swift:60-153` | `isArchived / isRemote / isRemoteReadOnly / canX` | 菜单项集合（R12/R13/R15/R31） |
| `ContentView.swift:611-635` | `HMRootAddWorkspacePresentation` | 本机 `AddWorkspaceView` vs 远程 `RemoteAddWorkspaceSheet`（R19） |
| `HMRootUtility.swift:34-43` | `HMRootUtilitySheet` 不分 source | 配对/修复/扩展/设置/供应商全屏覆盖层两端一致 |

## 2. 统一布局建议（冻结稿候选）

目标：保持 `HMHalfDrawerContainer` 抽屉壳与 `HMRootHeaderView` 顶部统一，**只按数据源替换状态与能力**，不再维护第二套列表/行/搜索/底部栏。

```
┌─ 抽屉宽度 min(screen*0.75, 400)，独立 UIHostingController，安全区由 HMDrawerSafeAreaProvider 单点施加 ─┐
│ ① 顶部标题行（固定，不随列表滚）                                                                 │
│    "Harness Mobile" title2 + 44pt 玻璃搜索圆 → 展开玻璃胶囊 + 取消圆（共用 HMRootHeaderView）       │
│ ② 数据源行区（固定，不随列表滚）                                                                 │
│    · 本机：名称 + 状态（运行中/启动中/异常）+ [重试]（仅异常/未就绪）                              │
│    · 每个已配对电脑：名称 + 状态（在线 xx ms / 连接中 / 离线 / 需重新配对）+ [重试/修复] + [线路 ›]   │
│    · 统一 44pt、圆角 10、选中 surfaceMuted + .isSelected trait；分隔线                            │
│ ③ 工作区标题行（固定）：“工作区” headline/textSecondary                                         │
│ ④ [仅本机引擎就绪且无可用模型] 无模型引导卡（仅 source == .local）                               │
│ ⑤ 滚动列表（LazyVStack spacing 12，pagePadding 16，maxWidth 720）                                │
│    · 顶部反馈槽（单一 HMNotice：warning > error > success，成功 4s 自动清）                        │
│    · 已置顶（pin.fill 14pt + 标题 + 计数；无折叠箭头；按统一顺序）                                │
│    · 工作区组：统一 HMSidebarWorkspaceHeader（folder/folder.fill、计数、pin.fill、44pt 折叠、右侧 +）│
│        - 右侧 +：有创建能力时显示（in-flight 转圈 / 缺权限时禁用 + hint，不静默隐藏）              │
│        - 空组：默认态显示「这个工作区还没有会话」，搜索/仅归档隐藏空壳                            │
│    · 未分组：统一标题「未分组」（tray/tray.fill，无 +，无工作区菜单）                             │
│    · 会话行：统一 HMDrawerRowView，44pt、圆角 10、titleLeadingInset 34                           │
│        - 行首 14pt 槽：18pt 开口运行环（build 107 口径，Reduce Motion 停转）                     │
│        - 标题：当前会话 semibold 且 surfaceMuted 高亮；空闲 86% primary；归档 tertiary            │
│        - 行尾 18pt 槽：attention/unread 7pt 圆点；删除/写 pending ProgressView（同一 accessory）  │
│        - 长按 / VoiceOver：两侧动作集合按能力门控，禁用项保留并给原因                             │
│    · 空态：统一图标 + 主文案 + 按状态主按钮（重试/重新配对/新建会话）                              │
│ ⑥ 底部固定两枚玻璃胶囊（48pt，bottomBarReservedHeight 64，搜索聚焦淡出不顶动列表）                 │
│    左：新建工作区（按 source 分流 Sheet）、视图选项（三态归档筛选，可附「管理本机回收站」）         │
│    右：配对电脑、扩展、设置                                                                     │
└──────────────────────────────────────────────────────────────────────────────────────────────┘
```

### 本地独有 / 远程做不到如何呈现

- **本机回收站与彻底删除**：只在本机行菜单与设置→「存储与会话」呈现，不占远程菜单、不做灰色假按钮；在统一底部「视图选项」dialog 底部提供本机专属「管理回收站与归档」入口以缓解藏得深（R27/R31）。
- **本机多目录工作区不支持**：保留「添加目录」诚实占位 alert，文案明确「本机 DSH 0.3 引擎无多目录工作区 API」；远程保留真实路径输入（R15）。
- **远程线路 / 延迟 / 重新配对 / `files.write|input|dispatch` 权限**：作为远程数据源行的专属 trailing 与菜单禁用原因呈现，不向本机泄露；权限不足时**保留禁用项 + 说明原因**而非静默隐藏（R02/R13/R18/R28/R29）。
- **远程无服务端全文搜索 / 回收站 / 空白会话复用**：在能力补齐前诚实说明「仅筛选已加载会话」，删除动作止于归档，不做假入口（R30/R31/R32）。

### 开放问题（带推荐选项）

1. **当前远程会话高亮传参路径**（R08）：推荐 A — `ContentView` 把 `activeRemoteRow?.id` 传给 `HMRootRemoteWorkspaceList`（只在 `activeChat == .remote(profile.id, ...)` 时生效），零后端改动；备选 B — 在 `RemoteConnectionState` 记录 `activeSessionID`，影响面更大。
2. **「未分组」与「其他会话 / 默认工作区」统一命名**（R05/R16）：推荐统一为「未分组」（远程 `RemoteWorkspaceGroup.isUngrouped` 既有语义，本机 `orphanSection` 只需改 title），避免双名。
3. **空壳工作区是否本机也常显**（R05）：推荐两端一致「默认态显示 0 计数工作区，搜索/仅归档隐藏」，以远程现有 `includeEmptyWorkspaceGroups` 口径为准；本机 `workspaceSection` 已支持空组提示，改动很小。
4. **本机 `+` 失败反馈载体**（R17）：推荐复用 `LocalSidebarPage.deleteNoticeBanner`（成功 6s / 错误常驻），但为统一 R21 建议把两端提示条统一迁到 `HMNotice`（成功 4s）。
5. **搜索服务端能力补齐优先级**（R30）：推荐先给远程提交搜索加「仅筛选已加载会话」提示（纯前端），后端 `/sessions/search` 列入下一迭代；不建议在客户端假造全文搜索。
6. **旧抽屉/旧远程连接页处置**（R23/R24/R25）：推荐直接删除或移入 `Legacy/` 并加编译期不可用标注；若同批并行席位仍在引用，先由 lead 确认 0 引用后删除，避免编译中断。

## 3. 不能统一 / 需后端补齐项（C / B backlog）

| 项 | 类型 | 当前诚实处理 | 后端 / 平台补齐需求 |
|---|---|---|---|
| 远程服务端全文搜索 | C（R30） | 仅本地过滤已加载会话（含 preview），提交无 RPC | AI Hub 提供按关键词检索远程会话历史并返回 `sessionIds`，接入 `HMRootSearchState.applySearchIDs` |
| 远程回收站 / 彻底删除 | C（R31） | 菜单隐藏 `trash/permanentDelete`，删除止于归档 | 远程 `session-trash` / purge 插件能力与权限模型 |
| 远程导出运行日志 | C（R31） | 菜单隐藏「导出运行日志」 | 远程日志下载接口或跨设备诊断包 |
| 远程空白会话复用 | C（R32） | `newSession` 每次创建，列表过滤 blank 行 | 服务端 blank 会话查询或幂等创建语义 |
| 远程置顶排序字段 | A→C（R26） | 按服务端 `/sessions` 返回顺序展示，不猜序 | `pinnedOrder` / `pinnedAt` 字段下发 |
| 本机多目录工作区 API | B（R15） | 「添加目录」诚实占位 alert（DSH 0.3 无 API） | 本机引擎多目录工作区 API |
| 本机会话运行审批跨会话可见字段 | A→C（R11） | 仅当前会话 `pendingApproval` 决定 `.attention` | 本机 `session/list` 下发每会话待审批/待办摘要 |
| 旧死代码清理 | A（R23-R25） | 保留但不挂载，0 实例化 | 无后端依赖；纯前端删除/隔离 |
