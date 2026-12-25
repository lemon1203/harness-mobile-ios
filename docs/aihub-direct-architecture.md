# AI Hub 直连与统一聊天架构（设计稿）

> 状态：设计稿 v1（2026-12-25）。只读自本机安装的开源 `dsh-mobile-plugin@0.5.222`（仓库 `WNLUO/dsh-mobile-plugin`，MIT）源码与 README；未修改 AI Hub 配置、未发起配对、未输出任何密钥。本文件不包含真实主机地址、端口、配对码、token。
>
> **参考来源边界**：AI Hub App 本身闭源，本项目没有读取、也不会声称参考其 App 源码。开源参考仅限电脑端 `dsh-mobile-plugin` 的协议/接口实现；文中提到的 AI Hub 界面行为（统计条样式、三级抽屉、子智能体列表、子会话页、「模型随父会话」、「＋」菜单内容等）均来自用户提供的真机截图与文字描述，属于外部可观察行为。
>
> 目的：在不经过第三方中转服务器的前提下，让 HarnessMobile 同时支持「手机本机 DSH」与「局域网/VPN 直连电脑上的 DSH（AI Hub 插件）」，并共用一套聊天 UI。

## 1. 产品边界

- 一个 App：轻量但功能完整的手机本地 Agent + 自建 AI Hub 直连远程电脑。
- 远程只连接用户配置的局域网/自建 VPN/手填直连地址，**默认不使用 relay/云中转**；AI Hub 插件本身支持局域网直连，也支持其他直连线路，我们只实现 direct 路径。
- 电脑端只运行官方 DeepSeek Harness 桌面客户端 + 移动插件（当前用开源 `dsh-mobile-plugin`，以后可写协议兼容的自有插件），不维护自己的桌面客户端。
- 一套聊天 UI：本机与远程共用同一套 SwiftUI 页面、时间线组件、审批/提问/模型选择交互；协议差异只在 backend 适配器内部。
- UI 以 `docs/ui-baseline.md`（UI Baseline v1）为准，不为远程另写聊天页，不做整体视觉重做。

## 2. 分层与统一边界

```text
SwiftUI Views（唯一一套，仅绑定统一模型/命令）
        │
ConversationStore / AgentBackend 适配层
  - 统一领域模型：会话、消息、时间线块、审批、提问、模型目录、统计、能力
  - 统一命令：发消息/停止/回答审批/回答提问/切换模型/新建会话/历史分页…
        │
   ┌────┴────────────────────────┐
   ▼                             ▼
LocalDSHBackend              AIHubDirectBackend
  现有 WebEngineClient         新：AI Hub 移动 API v2（E2EE）
  DSH /api/<method>            /api/mobile/v1/*
  /api/remote.mux              E2EE HTTP + SSE
  手机内嵌 NodeMobile           电脑上的官方 DSH + 插件
```

- **现在**：`ChatStore`（`HarnessMobile/ChatStore.swift`）混合了 UI 状态、DSH RPC 与多种派生逻辑，先保持可运行；重构时把 DSH 绑定部分收敛为 `LocalDSHBackend`，新写 `AIHubDirectBackend`。
- **目标**：`ChatView` / 消息气泡 / 工具卡 / 审批卡 / 模型选择等只依赖统一领域模型与 `ConversationStore`，绝不出现 `session/follow` 或 `/api/mobile/v1` 原始字段。
- **不硬塞 `ChatTransport`**：现有 `ChatTransport` 是 DSH 的 `call(method,args)+mux` 形状；AI Hub 是不同协议（HTTP 签名/加密信封 + SSE），应作为新的 `AgentBackend` 实现，`LocalDSHBackend` 内部才持有 `ChatTransport`。

### 2.1 最小领域模型（草案，实现时按需收敛）

```swift
enum BackendKind { case local, aiHubDirect }

struct AgentSessionSummary: Identifiable, Equatable {
    let id: String
    var title: String
    var workspaceId: String?
    var updatedAt: Date?
    var isRunning: Bool
    var isArchived: Bool
    var backend: BackendKind
}

struct AgentMessage: Identifiable, Equatable {
    let id: String                 // 本机用稳定 UUID；远程优先用远端 message id
    var role: AgentMessageRole
    var blocks: [AgentContentBlock] // 文本、思考、工具调用、文件改动、图片、产物
    var status: AgentMessageStatus
    var usage: AgentTurnUsage?
    var createdAt: Date?
}

struct AgentConversationSnapshot: Equatable {
    var session: AgentSessionSummary
    var messages: [AgentMessage]
    var todos: [AgentTodo]
    var goal: AgentGoal?
    var approval: AgentApproval?
    var question: AgentQuestion?
    var stats: AgentSessionStats
    var models: AgentModelCatalog
    var capabilities: AgentCapabilities
}

enum AgentEvent { /* 流式增量、工具状态、审批/提问、turn 起止、重连/需重新同步… */ }
enum AgentCommand { /* send、stop、respondApproval、respondQuestion、selectModel、rename、archive、loadOlder… */ }
```

`AgentBackend` 只暴露：连接/断开、能力声明、会话列表与快照、事件流、发送命令、历史分页、凭据/配对管理入口。具体字段与事件名在实现前按源码逐项确认。

## 3. AI Hub 移动 API v2 协议要点（已从本机插件源码核对）

本机安装的插件版本 `0.5.222`；本地配置显示已将 `lanEnabled` 打开，并使用自定义局域网端口；实际连接地址由用户在手机端填写/配对获得，不写死进代码或文档。插件 README 说明：默认局域网端口为 51887，但可被配置覆盖；另支持手填/自建直连、IPv6、TCP、P2P 等线路。**客户端 direct 模式只实现直连地址，不依赖 relay 服务器。**

### 3.1 配对（v2，一次性票据）

- 面板生成的配对二维码包含一次性 `ticket`（32 字节随机数，base64url 43 字符）、`instanceId` 等；票据不经过中转。
- 配对密钥：
  `pairKey = HKDF-SHA256(ikm=ticket, salt=UTF8(instanceId), info="dsh-pair-v2", len=32)`。
- 配对请求发往宿主 `POST /api/mobile/v1/pair`（或局域网口别名 `/__lan_pair`），JSON 字段含 `sealed`（base64(nonce(12)||ciphertext||tag(16))）、可选 `instanceId`、`ticketId`。
- 配对请求/回包使用 AES-256-GCM，AAD = `pair|v2|<instanceId>`；请求明文含 `deviceKey`（43 字符 base64url，解码 32 字节）、`keyId`（16 位小写 hex）、可选设备信息。
- 回包 `{ok:true, proto:2, sealed:"..."}`，用同一 `pairKey` 解封；之后设备凭据由宿主保存（每设备 token/credential）。手输六位码的旧明文配对已退役，不要实现。
- 客户端需在 Keychain 保存：设备主密钥 `deviceKey`、`keyId`、设备凭据/token、host 地址与 `instanceId`，绝不写日志/UserDefaults。

### 3.2 业务请求（E2EE 请求/响应信封）

插件 `lib/shared/e2ee.js` / `lib/shared/e2ee-request.js` 规则：

- 从 `deviceKey` 派生三把密钥：`up = HKDF(deviceKey, salt="", info="dsh-v2|up")`，`down = ...|down`，`sig = ...|sig`（HKDF-SHA256，32 字节）。上下行必须分开，签名不复用加密密钥。
- 请求带 `X-Dsh-Proto: 2`、`X-Dsh-Key-Id`、`X-Dsh-Ts`（毫秒）、`X-Dsh-Nonce`、`X-Dsh-Sig`，以及设备凭据头（`x-dsh-device-credential` 等，**具体头名与凭据格式实现前对照 `guarded.js`/配对源码确认**）。
- 签名覆盖密文请求体（先解密再验签会出问题，插件明确签的是密文）：规范串形如 `v2\nMETHOD\nPATH\nQUERY\nTS\nNONCE\nHEX(sha256(body))`，`sig = base64url(HMAC-SHA256(sigKey, canonical))`；PATH 从 `/api/mobile/v1/` 起算，QUERY 为原始线上串（不排序）。
- 时钟偏差窗口插件设为 5 分钟；非 GET 请求服务端按 `keyId+nonce` 做重放拒绝（GET 不记 nonce）。客户端需处理 `e2ee-clock-skew`（返回 serverTime 可校准）、`e2ee-replay`、`e2ee-bad-signature` 等明文错误码。
- 上行加密 AAD：`v2|up|<METHOD>|<PATH>`；下行响应 AAD：`v2|down|<METHOD>|<PATH>|<ts>|<nonce>`；查询参数可选加密（`X-Dsh-Params`，AAD `v2|params|<ts>|<nonce>`）。加密算法 AES-256-GCM，nonce 12 字节、tag 16 字节，密文布局 `nonce||ciphertext||tag`（标准 base64 或协议约定编码）。
- SSE 帧加密 AAD：`v2|down|sse|<path>|<ts>|<nonce>|<seq>`；文件流 AAD：`v2|down|file|<path>|<nonce>|<seq>`。错误响应（400/401/403/409/503 等）保持明文 code，便于客户端展示原因。
- 压缩协商头 `X-Dsh-Accept-Enc`（`g`）与响应 `z` 字段为后续优化，不是首个里程碑必需；首个版本先明文 JSON + 加密信封，按服务端兼容性核对。

> 上述规则来自本地插件源码注释与函数名；正式实现前必须先在上游仓库找到 `e2ee-vectors.json` 等测试向量逐字节验证，再联调。协议业务的完整字段契约在插件仓库 `docs/mobile-api-contract.md`（本机 npm 包仅带部分 docs，实现时从仓库读取完整版）。本文件不复制任何第三方实现代码。

### 3.3 事件流与恢复

- 会话实时流：`/api/mobile/v1/session/stream`（SSE），设备级事件流：`/api/mobile/v1/events/stream`（SSE）；响应头带 `X-Dsh-Proto: 2` 时帧为加密封包，按 `seq` 排序/重放。
- 插件源码中可见 `session/heartbeat`、`session/live-steps`、`session/turn-facts`、`session/workflow-runs`、`session/resync-required` 等事件类型，以及 `resumeSeq` 重放与 `oldestSeq` 触发重新同步；实现时必须按真实事件类型映射，不能凭名字猜完整结构。
- 服务端在 SSE 空闲时发心跳，客户端需检测断线并带已有 seq 重连；收到 `resync-required` 时重新拉快照/列表，不能只追加导致缺口或重复。
- 聊天必须按稳定 message/run id + 同步 token 去重合并，避免重连重放导致重复气泡/重复工具卡。

### 3.4 核心端点（用于映射，业务字段逐个核对）

| 领域 | 插件端点（前缀 `/api/mobile/v1/`） |
|---|---|
| 会话列表/详情/历史 | `sessions`、`session`、`session/messages`、`session/step`、`session/changes`、`session/turn-outline`、`session/run-timeline`、`session/head`、`session/read`、`session/search` |
| 发消息/排队/停止/新建 | `session/send`、`session/queue/update`、`session/stop`、`session/new`、`session/rename`、`session/fork`、`session/archive` |
| 实时流 | `session/stream`、`events/stream`（SSE） |
| 审批/提问 | `approval/respond`、`question/respond`、`action-card/act` |
| 模型/预设/团队 | `session/models`、`session/select-model`、`llm/models`、`llm/providers`、`agent-presets*`、`session/team-mode`、`host-settings`、`host-settings/mutate`、`credentials/set` |
| 统计 | `session/stats`、`stats/overview` |
| 工作区/文件/附件 | `workspaces`、`workspace/*`、`directory/*`、`file/read`、`file/stat`、`session/attachment`、`session/artifacts`、`session/file` |
| 其他（按需后续） | `git/*`、`session/goal`、`session/todo` 相关、`paired-devices*`、插件/扩展等 |

注意：AI Hub 的移动 API 有意只开放手机所需能力（不暴露任意 shell/任意文件写）；客户端对远程会话必须用 `capabilities` 表达可用功能，不假设与手机本机 DSH 完全一致。端点名/可用性随插件版本可能变化，首个版本以已安装 `0.5.222` 源码与 `/capabilities` 为准，并在 UI 中显示连接/版本不兼容错误。

## 4. 统一数据流（本机 / 远程同一套 UI）

```text
用户操作（发送/停止/批准/切模型/上翻历史）
  → ConversationStore 产生 AgentCommand
  → 当前会话 backend（LocalDSHBackend 或 AIHubDirectBackend）
     本机：DSH HTTP/WebSocket RPC
     远程：AI Hub E2EE HTTP + SSE
  → 两个 backend 分别把原始事件折叠为统一 AgentEvent
  → ConversationStore reducer 更新统一快照/时间线/状态
  → 唯一一套 SwiftUI 渲染
```

必须保持的行为语义：

- 乐观消息：发送先本地展示，收到远端确认/事件后按稳定 id 合并，不重复。
- 流式更新：按 message/run id 增量合并；切换会话/断线重连时旧会话事件不串入当前会话。
- 审批/提问：收到请求即显示统一卡片；回应需带请求 id/run id；断线/重连后未决审批不能丢。
- 历史分页：本机用 `session/page`，远程用插件 `session/messages`/分页参数（需核对字段），统一由 `loadOlderHistory()` 暴露给 UI。
- 统计：后端提供原始统计（轮次、步数、tok/s、总 token、缓存命中、上下文占用、每轮用量）；**显示详细/简洁由手机 `AppSettings.usageDetail` 决定**，两种 backend 共用同一个 `SessionStatsBar`。

## 5. 设置归属规则（解决本机/远程共用 UI 的同步问题）

### 5.1 手机本地显示偏好（永不同步、只影响本机渲染）

`AppSettings`（UserDefaults）：`appearance`、`chatTextSize`、`activityVisibility`、`activityExpansion`、`usageDetail`、`imageSendQuality`。

- 适用于手机上显示的所有会话（本机与远程）；
- 例如手机「详细」、电脑网页「简洁」→ 手机查看远程会话仍按手机的「详细」渲染；手机切「简洁」不改电脑任何设置。
- 远程电脑的 Web UI 显示偏好（桌面端主题/详细度）不属于执行设置，不要求镜像到手机；手机展示风格保持手机自己的连续性。

### 5.2 执行/会话设置（归实际运行 Agent 的 backend）

模型与推理档位、当前权限、默认权限、会话 preset、团队协作、发送/繁忙行为（busyEnter）等：

- 本机会话：读/写手机本机 DSH；
- 远程会话：读/写电脑上的 DSH（经 AI Hub API，如 `session/models`、`session/select-model`、`agent-presets*`、`llm/models`、`host-settings` 等；具体可用/可写项以插件能力为准）；
- 统一 UI 必须显示**当前连接端**的值；用户修改远程设置就是明确发命令到电脑执行，手机只做展示与指令转发；
- backend 返回不支持/只读时禁用或隐藏对应入口（`capabilities`），不能用手机本地值冒充远程。

### 5.3 明确不做

- 不做「手机切换主题→同步改电脑主题」；
- 不做「手机把本机模型设置写成远程电脑设置」；
- 不在远程路径偷偷走 relay/第三方中转。

## 6. 远程电脑 UI 增补清单（在 UI Baseline v1 上增补，不重写聊天页）

1. **Remote Tab（非聊天界面）**
   - 连接配置列表：名称、地址（局域网 IP:端口 / VPN 域名 / 手填直连 URL）、最近连接时间、在线状态；
   - 添加/编辑连接：表单与原生校验；凭据只进 Keychain；
   - 配对流程：显示扫码/粘贴一次性配对票据（或由用户手输从面板获得的配对信息）→ 调用 `/pair` 完成 v2 握手 → 保存设备凭据；支持重新配对/吊销；
   - 连接诊断：当前线路为直连（LAN/VPN/manual）、握手阶段、延迟、版本/能力、最后错误；不显示 token/pairing code。
2. **会话列表与来源**
   - 本机/远程会话可统一列表或按电脑分组（沿用侧栏分组/折叠风格）；每行/分组标明来源（本机/电脑名）与在线/离线状态；
   - 远程离线/重连中在聊天页标题下显示状态条（复用 UI Baseline 的状态组件风格），输入区按能力禁用并给原因。
3. **远程聊天（复用现有 ChatView 组件）**
   - 模型选择器：列表来自电脑 `llm/models`/`session/models`，当前选中来自远程会话；切换发远程命令；
   - 审批卡/提问卡/工具轨迹/文件改动/每轮用量/统计条：统一模型映射后沿用现有卡片；审批回应必须针对当前请求；
   - 附件上传（远程 input-assets/附件协议需核对）、文件/产物预览下载（先只读文件浏览，写操作后续）；
   - 停止/队列插话/新建会话/重命名/归档等按远程能力提供；
   - 历史分页与重连状态沿用同一 loading/retry 模式。
4. **远程模型/供应商与队友设置**
   - 查看电脑可用模型/供应商目录；切换当前会话模型（限流时用）；
   - 后续接入队友/子代理模型选择与设置；明确哪些写入会改电脑默认值、哪些只影响当前会话（按插件接口语义）；
   - 凭据/敏感配置不显示明文。
5. **能力差异**
   - 远程不提供的本机独有能力（本机工作台/本机 bash 设置/本机权限默认值等）不显示或禁用；远程独有的文件/Git/插件入口按 `capabilities` 增补，不把本机页面硬套过去。

### 6.1 侧边栏归属与子智能体（用户确认的参考行为）

- **侧边栏**：底部 Tab 仍分「本机 / 远程 / 设置」。本机 Tab 使用现有本机侧边栏；远程 Tab 先进入电脑/连接列表，选择某台电脑后进入**该电脑自己的侧边栏**（与本机共用同一套侧边栏组件：关注会话、工作区/已归档、搜索、工作区树）。不在第一版把本机与多台电脑的会话混进同一个大列表；远程内部的电脑切换参考 AI Hub 的设备分组。
- **子智能体与辅助面板（三级展开，用户确认 AI Hub 行为）**：聊天页右侧的小悬浮按钮是三段式抽屉开关，手机本地显示状态，不写远程电脑设置：
  1. **第 1 级 · 完全收起**：只保留右侧悬浮小按钮，聊天区不显示目标/计划/子智能体条。
  2. **第 2 级 · 摘要卡片**：点小按钮展开，显示各自独立的摘要卡片，例如「目标」「计划（任务/待办）」「子智能体 · N 位成员」（带展开 chevron）；各卡片分别承载自己的摘要/入口，不是把所有内容摊成一张大表。
  3. **第 3 级 · 子智能体完整列表**：点第 2 级的「子智能体」标题/卡片后，才在下方出现完整成员列表（每行：状态图标、成员标题、状态 + 耗时，如 `已完成 · 16小时`；可收起回第 2 级）；点列表任意一行进入该子智能体的独立会话页。
- 现有本机 `GoalBarView` / `TodoPanelView` 应在统一聊天 UI 中迁入这套三级抽屉的「目标」「计划」卡片（不再在输入栏上方常驻重复两条），本机与远程共用；目标卡片沿用点开目标详情的现有能力，计划卡片展开任务清单；数据由当前 backend 提供。子智能体完整列表中的名称、状态、耗时来自统一 `AgentSubagent` 数据。
- 数据模型在统一 `ConversationStore` 中加入 `AgentSubagent` 列表（成员标题、角色、状态、耗时、子会话 id、可选模型）；本机从 DSH team/subagent 事件折叠，远程从 AI Hub `session/children`、`session/team-mode` 及流事件折叠；不把每个子智能体平铺到侧边栏顶层，父会话可显示运行中数量/状态。等接口确认后，手机可在能力允许时查看成员轨迹、停止或调整其模型。
- **点子智能体成员行进入独立子会话页**（用户确认 AI Hub 行为）：点击成员列表任意一项，push 进入该子智能体的独立会话页面，**整体布局与主聊天页相同**（顶部返回按钮 + 子智能体标题 + 右侧省略号菜单、同一时间线/工具块、底部输入栏、同一统计条与右侧辅助面板开关）；不是只弹一个轨迹 sheet。返回后回到父会话并保持子智能体面板展开/滚动位置。
- 子会话与父会话共用同一个聊天页组件和统一消息模型；`AgentSessionSummary` 增加 `kind`（主会话 / 子智能体会话(parentSessionId, childSessionId, mode)）与 `modelPolicy`（`inheritsParent` / `explicit(modelId)`）。子会话地址映射：本机 DSH `session/follow` 的 subagent address（parentSessionId/childSessionId/mode）；远程 AI Hub 子会话接口（`session/children` 及针对 child 的消息/发送/流端点，实现前核对字段）。
- **模型显示**：子智能体若跟随父会话模型，输入栏右侧不显示模型选择/当前模型，而显示「模型随父会话」（纯展示，不可误以为可改父模型）；若接口允许为子智能体单独指定模型，再由入口显式切换为指定模型（是否允许以本机/远程能力为准）。子会话统计条沿用同一组件展示该子会话自己的轮次/步数/速度/token/缓存/上下文。

## 7. 实施顺序与里程碑

1. **M0 协议底座（纯本地验证）**
   - 新建独立协议模块（Swift，纯 Foundation/CryptoKit）：HKDF-SHA256、AES-256-GCM、HMAC-SHA256、规范串签名、nonce 管理；
   - 用开源仓库测试向量（`e2ee` 相关测试）验证加解密/签名/请求信封逐字节一致；不连接真实 AI Hub、不需要真实凭据。
2. **M1 直连配对 + 只读会话**
   - Remote Tab 添加直连 host/port、一次性配对（扫码/粘贴 ticket）；Keychain 保存；
   - 列表会话、读取历史/消息、显示在统一聊天 UI；不发送任何写命令。
3. **M2 实时会话 + 发送/停止**
   - `session/stream` SSE 订阅、心跳/seq/重连/`resync-required`；发消息、停止、排队；
   - 乐观消息合并、断线重连、切换会话不串流。
4. **M3 审批/提问/模型/权限**
   - 统一审批卡与提问卡回应；远程模型目录读取与会话模型切换；权限/预设按可用接口接入；验证「限流时手机切换远程模型」。
5. **M4 历史分页/附件/文件/其他能力**
   - 远程历史分页、图片/文件附件、产物预览下载、工作区/文件/Git 按需；
   - 依据真实使用补，不一次全做。
6. **M5 手机原生场景**
   - 语音入口、高德导航、本地记数字等 Phone Capability Bridge，在统一架构稳定后推进。

## 8. 风险与待核对

- `docs/mobile-api-contract.md` 自述部分业务端点字段、SSE 帧 AAD、压缩协商细节待补；**以实现前从上游源码/tests 逐项确认为准**，本文仅记录已从本机源码确认的加密/签名/路由骨架。
- 插件版本升级可能改端点/事件字段；客户端需按能力/版本检测并给出可读错误，不静默降级。
- 直连依赖手机能访问电脑的 LAN IP/VPN 地址；校园/公共 Wi-Fi 可能隔离客户端，需在 Remote Tab 显示直连失败原因，不自动切到 relay。
- 本机 `ChatStore` 重构到 `ConversationStore + AgentBackend` 属于基础工程，需在保持本机 build37 行为前提下分批迁移，并用真实 DSH 事件与模拟 AI Hub 事件做回归。
- 协议/加密测试优先使用上游测试向量；密钥只存 Keychain 内存中使用，不写日志/测试夹具/仓库。
