# 远程 AI Hub 后端契约审计（M1c / M2）

> 审计对象：本机安装的 `dsh-mobile-plugin@0.5.222`（MIT），根目录 `C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-mobile-plugin`。本文件只做**只读源码审计**，未联网访问真实 AI Hub，未运行真实请求，未打印任何真实票据/令牌/网络地址；下文 `HOST_PLUGIN` 即该插件根目录，所有相对路径均相对于它。
>
> 本文是给 Swift 前端的契约资料：后端能力已由上游插件提供，本机 `nodejs-project` 无需转发；如标出「缺口」，指需要上游插件补，不是修改本机运行时。

## 0. 传输与鉴权总览

- 所有业务口都在 `/api/mobile/v1/*`；路由表见 `HOST_PLUGIN/lib/routes/mobile-api.js:1030-1535`，权限映射见 `HOST_PLUGIN/lib/mobile/permissions.js:149-386`。
- 协议 v2（E2EE）由 `HOST_PLUGIN/lib/mobile/guarded.js:24-168` 统一守卫：鉴权 → 权限校验 → `isProto2(req)` → 验签 → 时钟/重放 → 解封 → handler → 封响应；`401/403/503` 与协议握手错误**永远明文**（`HOST_PLUGIN/lib/mobile/guarded.js:41-90`、`HOST_PLUGIN/lib/shared/e2ee-request.js:275-299`）。`X-Dsh-Proto: 2` 为协议 v2 标记（`HOST_PLUGIN/lib/shared/e2ee-request.js:82`）。
- 请求信封头：`X-Dsh-Key-Id`、`X-Dsh-TS`、`X-Dsh-Nonce`、`X-Dsh-Sig`、`X-Dsh-Accept-Enc`（含 `g` 才允许明文 gzip）、可选 `X-Dsh-Params`（私密查询参数 `path/query/refs`，`HOST_PLUGIN/lib/shared/e2ee-request.js:79,124-263`、`HOST_PLUGIN/lib/shared/e2ee-plain.js:22`）。`X-Dsh-Sig` 用密钥 `sig` 签**线上密文字节**的规范串 `v2\nMETHOD\nPATH\nQUERY\nTS\nNONCE\nHEX(sha256(body))`，`PATH` 从 `/api/mobile/v1/` 起算，`QUERY` 含 `?` 不排序（`HOST_PLUGIN/lib/shared/e2ee.js:117-142`、`HOST_PLUGIN/lib/shared/e2ee-request.js:85-110,140-155`）；时钟容忍 5 分钟，写方法按 `keyId+nonce` 防重放（`HOST_PLUGIN/lib/shared/e2ee-request.js:24-52,158-175`）。
- 响应信封 `sealResponse`：除 `401/403/503` 外整包加密，JSON 形状 `{v:2, n:<12 字节 base64url>, c:<base64 密文+16 字节 tag>, z?:'g'}`；解密时把 `n+c` 拼成 `nonce||ciphertext||tag` 再 `open(keys.down, ..., downAad)`，AAD 用**请求**的 `ts/nonce`；列表类响应明文保留 `{ok:true, revision, generatedAt}` 加 `env`（`HOST_PLUGIN/lib/shared/e2ee-request.js:265-346`、`HOST_PLUGIN/lib/shared/e2ee.js:111`）。
- 密钥派生：`derivePairKey` 用 `hkdf32(ticket, instanceId, 'dsh-pair-v2')`；`deriveSessionKeys(deviceKey)` 产出 `up/down/sig` 三把 32 字节密钥，信息串分别 `dsh-v2|up`、`dsh-v2|down`、`dsh-v2|sig`；AEAD 固定 `aes-256-gcm`，`nonce=12B`、`tag=16B`（`HOST_PLUGIN/lib/shared/e2ee.js:19-32,53-105`）。**不要在客户端重新实现或记录凭据；沿用既有配对/信封层。**
- `GET /api/mobile/v1/status` 心跳返回 `apiVersion: "1"`、`instanceId`、`name`、`platform/osVersion/arch/appVersion`、`relayUrl/relayUrls`、`addressConfig`、`capabilities`、`teamAvailable`、`subagentCapabilities`、`forgeCapabilities`、`credential`、`tunnelGuard`、`p2p`、`cloudflare`、`customRoutes`（`HOST_PLUGIN/lib/routes/mobile-api.js:527-604`、`HOST_PLUGIN/lib/relay/status.js:72-82`）。**没有独立 `/version` 路由**；`capabilities` 是 `{runtimeVersion, missing:[{id,name,reason}]}|null`，`null` 表示这次启动未跑对齐检查，不等于「无缺失」（`HOST_PLUGIN/lib/host-capabilities.cjs:16-51`）。`/api/mobile/v1/health` 是匿名体检口（`HOST_PLUGIN/lib/routes/mobile-api.js:892`）。
- 能力门控建议：以 `/status` 的 `apiVersion`、`capabilities`、`teamAvailable`、`subagentCapabilities`、`forgeCapabilities` 决定是否显示团队/子代理图片/steer/Forge；以具体接口的 `error.code`（如 `host-unsupported`、`model-unavailable`、`not-pending`、`e2ee-required`）做降级，不靠猜测版本号。

## 1. M1c 只读历史与时间线

### 1.1 `GET /session/messages`

定义 `HOST_PLUGIN/lib/mobile/session-snapshot.js:84-209`。查询参数：

| 参数 | 规则 |
|---|---|
| `sessionId` | 必填；缺失 400 `{ok:false,error:{code:'bad-request'}}` |
| `parentSessionId` + `mode` | 子代理历史专用；两格任一出现即要求 `parentSessionId` 非空且 `mode` 为 `one-shot` 或 `continuable`，否则 400（`HOST_PLUGIN/lib/mobile/session-snapshot.js:89-97`） |
| `limit` | 安全正整数，上限 200，默认 50（`HOST_PLUGIN/lib/mobile/session-snapshot.js:26,101-103`） |
| `beforeSeq` | 安全非负整数字符串；向前翻页游标（开区间，插件给上游 `maxMessages=limit+120`，取尾 `limit` 条作本页、前 120 条只作折叠上下文 `lookback`；`HOST_PLUGIN/lib/mobile/session-snapshot.js:98-100,112,142-143`） |
| `afterSeq` | 安全非负整数字符串；增量轮询水位。上游历史接口不支持 `afterSeq`，插件改拉 `max(limit,200)` 窗口再筛 `seq > afterSeq`；折叠仍按整窗做，缺窗时给 `resyncRequired`（`HOST_PLUGIN/lib/mobile/session-snapshot.js:10-11,104-115,144-199`） |
| `thin` | `thin=1` 且无 `beforeSeq/afterSeq` 时启用入口薄窗口（按轮裁剪过程块，保留结构行/正文/三张轮尾卡，`HOST_PLUGIN/lib/mobile/session-snapshot.js:116-118`、`HOST_PLUGIN/lib/mobile/history-derive.js:1303-1440`） |

成功响应（`HOST_PLUGIN/lib/mobile/session-snapshot.js:200-208`）：

```json
{
  "ok": true,
  "items": [],
  "hasMore": false,
  "lastSeq": 0,
  "oldestSeq": 12,
  "resyncRequired": true,
  "toolResults": []
}
```

- `items`：**消息与结构化行混排**，按 `seq` 升序；不是简单 `{messages,tools}` 分层。
- `hasMore`：上游 `hasMore` 或存在 `lookback` 即为 true（向前翻页即使上游已到头也要继续翻完 lookback，`HOST_PLUGIN/lib/mobile/session-snapshot.js:172-173`）。
- `lastSeq`：全量时本窗最大 `seq`（空窗 0）；增量时若无 `resyncRequired` 为 `max(>afterSeq 的 seq, afterSeq)`，否则保持 `afterSeq`（游标不动，`HOST_PLUGIN/lib/mobile/session-snapshot.js:197-199`）。
- `oldestSeq`：本窗最小 `seq`，无事件时不出现（`HOST_PLUGIN/lib/mobile/session-snapshot.js:189-190,205`）。
- `resyncRequired`：仅增量可能出现；翻译更新导致目标 id 不在窗口内，或 `hasMore && oldestSeq > afterSeq` 时置 true，客户端应回退权威快照（`HOST_PLUGIN/lib/mobile/session-snapshot.js:191-196,206`）。
- `toolResults`：可选补丁数组 `{callId, state, output?, images?}`；整窗构造、按 `callId` 幂等合并；增量（`afterSeq`）和 `thin` 一律只回 `{callId, state}`（`HOST_PLUGIN/lib/mobile/session-snapshot.js:184-188`、`HOST_PLUGIN/lib/mobile/history-derive.js:225-258`）。

**`items[]` 的普通消息项**（`HOST_PLUGIN/lib/mobile/history-derive.js:514-523,760-848`）：

| 字段 | 类型/枚举与说明 |
|---|---|
| `id` | string，消息 id |
| `seq` | number，事件序号；排序与增量游标依据 |
| `time` | number，事件时间戳（同源 `e.time`） |
| `role` | `'user' | 'assistant'`（缺省按 assistant）；结构化行没有 `role` |
| `text` | string；user 剥 `U+2063` 照片说明行，assistant 拼所有 text 块（`HOST_PLUGIN/lib/mobile/history-derive.js:319-348,774-775`） |
| `blocks` | 数组，见下表；至少有一个可识别块或不可用图才入列表（`HOST_PLUGIN/lib/mobile/history-derive.js:261-316,804-807`） |
| `images` | 可选数组；`{mediaType, name?, width?, height?, bytes?, mediaIds?, attachmentId | data}`；有 `attachmentId` 走引用不带字节，老日志可能内联 `data`（`HOST_PLUGIN/lib/mobile/history-derive.js:98-133,781-792`） |
| `unavailableImages` | 可选；`{attachmentId, mediaType?, name?}`（`HOST_PLUGIN/lib/mobile/history-derive.js:793-803`） |
| `clientMessageId` | 可选，仅 user；来自 `msg.source.rpcId` / `msg.source.clientMessageId`（`HOST_PLUGIN/lib/mobile/history-derive.js:808,1503`） |
| `turn` | 可选 number；事件 `data.turn`，缺失时按 `turn/start` 边界反推（`HOST_PLUGIN/lib/mobile/history-derive.js:365-390,813`） |
| `turnProcess` | 可选 `{count, steps[], stepsTruncated?, startSeq?, endSeq?, endTime?}`；挂在开启该轮的消息上；`steps` 最多内联 24 条。步骤项：`{kind:'think', seq, index, summary}` 或 `{kind:'tool', callId?, name?, summary, state, seq, resultSeq?}`（`HOST_PLUGIN/lib/mobile/history-derive.js:56-57,698-757,1178-1195,1409-1435`） |
| `presentedFiles` | 可选 `[{path, description?}]`；仅来自 `deliverables/presented` 声明，按 turn 归并（`HOST_PLUGIN/lib/mobile/history-derive.js:453-470,587-610,834-837`） |
| `timing` | 可选，仅 assistant；`{runMs?, ttftMs?, decodeMs?, outputTokens?}`；缺 step 边界则不出现（`HOST_PLUGIN/lib/mobile/history-derive.js:617-675,839-841`） |
| `usage` | 可选，仅 assistant；`{uncachedInputTokens, outputTokens, cacheReadTokens, cacheWriteTokens}`；全 0 不出现（`HOST_PLUGIN/lib/mobile/history-derive.js:676-689,842-843`） |
| `turnLifecycle` | 可选；按 turn 的 `{turn, seq, startSeq, state:'running'|'completed'|'aborted'|'error'|'max-tokens', startedAt?, endedAt?}`（`HOST_PLUGIN/lib/mobile/turn-lifecycle.js:4-22`、`HOST_PLUGIN/lib/mobile/history-derive.js:1214-1223`） |
| 轮次事实 | 可选，来自 `turnFactsSnapshot`：`actualModel?`, `modelTrail[]`, `changesTruncated?`, `producedFiles[]`, `fileChanges:[{path, added?, removed?}]`（`HOST_PLUGIN/lib/mobile/turn-facts.js:209-223`、`HOST_PLUGIN/lib/mobile/history-derive.js:1215-1222`） |

`blocks[]` 具体形状（`HOST_PLUGIN/lib/mobile/history-derive.js:261-316`、`HOST_PLUGIN/lib/mobile/wire-cut.js:22-46,91-179`）：

- `{type:'text', text}`：空文本块静默跳过。
- `{type:'image', mediaType, name?, width?, height?, bytes?, mediaIds?, attachmentId | data}`。
- `{type:'tool-call', callId, name?, argsRaw?, phase?, state?, output?, images?}`：推理正文整块不下发；非白名单工具参数被收成骨架，仅 `exit_plan_mode`/`extension_present`/`schedule_create` 保留 `argsRaw`，`todo_write` 带瘦身 `phase`；工具结果正文默认不下发，仅 `schedule_create` 保留 output；`images` 会从 tool-call 块移到消息顶层 `images` 去重（`HOST_PLUGIN/lib/mobile/history-derive.js:764-773`）。
- 未知块兜底为 `{type:'text', text:'[未支持的内容块]\n...'}`。
- `state` 由 `HOST_PLUGIN/tool-result-state.js` 派生（running/done/error 等）；补丁按 `callId` 更新。

**结构化行 `items[]`（无 `role`，由 `kind` 区分）**（`HOST_PLUGIN/lib/mobile/history-derive.js:513-522,935-1175,1214-1295`）：

| `kind` | 主要字段 |
|---|---|
| `compaction` | `id=compactionId`, `state:'running'|'done'|'failed'`, `summary`, `error?`, `shadowedItemCount`, `shadowedTokenCount`, `shadowedTurnFrom/To`, `compactionCommandId`, `compactionTitle`, `compactionFallbackSummary`, `text:''`, `seq`, `time`, `turn?`；同轮多次尝试只占一行 |
| `retry` | `id=retryId`, `status:'scheduled'|'started'|'cancelled'`, `retry`, `maxRetries`, `delayMs?`, `failure?{code,message}`, `turn?`, `step?`, `seq`, `time` |
| `command` | `id=commandId`, `name`, `status:'running'|'done'`, `resultKind?`, `text?`, `seq`, `time`；被 `/compact` 认领的命令行不发出 |
| `wake` | `id`, `wakeSource:'schedule'`, `text`, `seq`, `time`（定时任务唤醒行，算一轮起点） |
| `question-reply` | `createQuestionReplyTracker` 折出的问题+回答行，见 `HOST_PLUGIN/question-reply.js` |
| `turn-error` | `id:'turn-<turn>'`, `message`, `code?`, `seq`, `time` |
| `max-tokens` / `turn-aborted` | `id:'turn-<turn>'`, `seq`, `time` |
| workflow 行 | `tool-workflow/*` 由 `HOST_PLUGIN/workflow-runs.js` 折成运行/阶段/成员行 |

**`deriveMessages` 折叠要点**（`HOST_PLUGIN/lib/mobile/history-derive.js:524-1301`）：

1. 缓存键 = 事件 `seq+type` 序列指纹 + lookback 长度 + 工具结果版本 + 译文版本 + 投影桶（`inlined`）（`HOST_PLUGIN/lib/mobile/history-derive.js:478-511,537-547`）。
2. 预扫描 `tool/result` 与 `lookbackEvents` 构建 `callId → {isError, code, seq, output, images}`；结果正文/ diff 过 `HOST_PLUGIN/wire-cut.js`；已记住的工具结果也并入，解决倒翻页边界（`HOST_PLUGIN/lib/mobile/history-derive.js:195-223,552-565`）。
3. 预扫描 `compaction/summary`、`turn/start` 轮边界、`deliverables/presented`、单步计时与 usage、turn facts / lifecycle（`HOST_PLUGIN/lib/mobile/history-derive.js:566-689,1178-1223`）。
4. 主循环：`user/message`（过滤 `source.kind !== 'user'` 的注入/上下文召回，`compact` 与 `schedule` 特殊处理）、`assistant/message`、`compaction/*`、`llm/retry*`、`command/*`、`turn/end`；`tool/call` 和 `tool/result` 仅喂问答追踪器（`HOST_PLUGIN/lib/mobile/history-derive.js:915-1177`）。
5. 回填 `turnProcess`、本轮图片、facts/lifecycle；`/compact` 认领命令行；严格按 `seq` 升序返回（`HOST_PLUGIN/lib/mobile/history-derive.js:1178-1300`）。
6. `thin=1` 按轮分组裁剪过程块，保留用户/正文/图/结构行与三种出卡工具 + `todo_write`，在 opener 的 `turnProcess` 上带 `count/steps/startSeq/endSeq`（`HOST_PLUGIN/lib/mobile/history-derive.js:1303-1440`）。

**翻页/增量用法**：

- 首次/history：`GET /session/messages?sessionId=...&limit=50&thin=1`（或按需不 thin），取 `items` 按 `id` 去重渲染，`lastSeq` 存水位。
- 向前翻更早：`GET ...&beforeSeq=<items[0].seq>&limit=50`，把返回 `items` 合并到头部并按 `id` 去重；`hasMore` 决定是否继续。
- 增量轮询（M1c 未开 SSE 时）：`GET ...&afterSeq=<lastSeq>&limit=200`，只按 `id` 合并增量 `items` 并应用 `toolResults` 补丁；保留 `compaction`/`command` 结构行按 id 覆盖；若 `resyncRequired:true` 则清空并重拉权威快照。
- 上游错误映射：`bad-request→400`、`session-not-found/subagent-not-found→404`、`subagent-unauthorized→403`、`host-unavailable→503`、其它→502，错误体 `{ok:false,error:{code,message}}`（`HOST_PLUGIN/lib/mobile/session-snapshot.js:28-46`）。

### 1.2 子智能体与团队看板

- **子会话历史**：与父会话走同一 `/session/messages`，但必须同时带 `parentSessionId` 和 `mode`（`one-shot|continuable`），插件转给宿主 `callSessions(ctx,'history',{...payload,parentSessionId,mode})`；宿主 0.2.1 起已删除 `subagents.history` 方法（`HOST_PLUGIN/lib/mobile/session-snapshot.js:8-9,89-97,124-132`）。
- `GET /session/children?sessionId=...`（`HOST_PLUGIN/lib/mobile/sessions.js:246-273`）：只返回 `{ok:true, items, generatedAt}`；`items` 是父会话直接派生的子会话行（`origin==='subagent' && parentSessionId===sessionId`），字段沿用 `/sessions` 行：`sessionId,title,running,blank,cwd,agentPreset?,pinned?,scheduled?,worktree?,updatedAt,lastMessage,origin:'subagent',parentSessionId,completed?,lastTurn?,lastTurnError?,pendingInteraction?,pendingCard?,lastTurn?`（`HOST_PLUGIN/lib/mobile/session-list-rows.js:91-148,224-244`）。无预览；冷启动时若投影未建会触发一次全量重建。
- `GET /subagents?sessionId=...`（`HOST_PLUGIN/lib/mobile/subagents.js:130-148`）：`{ok:true, entries, parentAvailable, rootSessionId?, rootAvailable?, capabilities}`；`capabilities` 为 `subagentPromptCapabilities(ctx)`。`entries` 最多 2000 条，按 id 去重（`HOST_PLUGIN/lib/mobile/subagents.js:23-33,109-128`）：
  - `kind:'child'`：**名称/状态/耗时/模型/子 sessionId/mode 字段现状**——`id`（子 sessionId）、`mode:'one-shot'|'continuable'|'unknown'|'external'`、`activity:'running'|'inactive'`、`hasChildren:boolean`、`name?`、`label?`、`description?`、`parentSessionId`/`parentId`、`path?`、`depth?`、`targetAvailable?`（仅 continuable 可能为 boolean/null，其余固定 false）。**没有 elapsedMs / duration、没有 model 字段**；耗时和模型需从 `/session/children` 行的 `updatedAt/lastTurn` 与 `/session/stats` 的 `modelTrail/actualModel` 或未来上游补字段获取（`HOST_PLUGIN/lib/mobile/subagents.js:63-102`）。
  - `kind:'diagnostic'`：`id, reason:'corrupt'|'unsupported'|'unavailable', name?/description?/path?, parentId?, parentSessionId?, depth?`。
  - `parentAvailable:boolean` 严格等于 true 才视为父在线；`rootSessionId`、`rootAvailable` 可选。
- `POST /subagents/prompt`（`HOST_PLUGIN/lib/mobile/subagents.js:205-266`）：`{parentSessionId, childSessionId, content|text, delivery?:'queue'|'steer', clientMessageId?, requestId?, clientTimeZone?}` → `{ok:true,accepted:true}`；只支持 `mode:'continuable'`，`clientMessageId` 幂等；图片需 `capabilities.images===true`。
- `POST /subagents/interrupt`（`HOST_PLUGIN/lib/mobile/subagents.js:268-293`）：`{parentSessionId, childSessionId}` → `{ok:true,accepted:true}`；宿主固定 `mode:'continuable'`。
- `POST /session/team-mode`（`HOST_PLUGIN/lib/mobile/session-team.js:40-50`）：`{sessionId, enabled:boolean}` → `{ok:true, enabled, ...}`；只有根会话可写，当前值读 `/session/stats` 的 `agentTeam.enabled`，宿主没装团队插件回 `host-unavailable`。

### 1.3 其它 M1c 只读端点

| 端点 | 请求/响应要点 |
|---|---|
| `GET /session?sessionId=` | `{ok:true,session:{sessionId,cwd,title,blank,agentPreset?,lastSeq,lastMessage:{role,text(≤200),at}|null}}`；标题/cwd/blank/agentPreset 取自 `session.list` 摘要，不从 history 猜（`HOST_PLUGIN/lib/mobile/sessions.js:381-419`） |
| `GET /session/step?sessionId=&kind=tool|think&callId&index&seq&resultSeq[&parentSessionId=&mode=]` | `{ok:true,step}`；`kind:'tool'` 返回 `{kind:'tool',name?,state,argsRaw?,output?,diffs?,truncated?}`；`kind:'think'` 返回 `{kind:'think',state:'ok',text,truncated?}`；缺细节 404 `step-not-found`（`HOST_PLUGIN/lib/mobile/session-step.js:97-171,173-234`） |
| `GET /session/changes?sessionId=&turn=[&parentSessionId=&mode=]` | `{ok:true,files:[{path,oldText?,newText?}],truncated?}`；按需读该轮已证实的文件前后文本（`HOST_PLUGIN/lib/mobile/session-changes.js:59-94`） |
| `GET /session/turn-outline?sessionId=&limit=1..200&cursor=<turn>&q=` | `{ok:true,available,total,turns:[{turn,seq,prompt,response}],hasMore,nextCursor,asOfSeq?}`；投影不可用时 `available:false,turns:[]`（`HOST_PLUGIN/lib/mobile/turn-outline.js:36-147`） |
| `GET /session/stats?sessionId=` | `{ok:true,projections}`；透传宿主 `tokenUsage / sessionStats / contextPressure / contextBreakdown / agentTeam` 等投影（`HOST_PLUGIN/lib/mobile/sessions.js:421-433`） |
| `GET /session/turn-steps`、`/session/run-timeline`、`/session/stop-summary`、`/session/answer-sources`、`/session/artifacts` | 已注册在 `HOST_PLUGIN/lib/routes/mobile-api.js:1044-1066`，按需使用；本审计优先 M1c 核心字段，未逐项展开 |
| `GET /sessions` | `{ok:true,items,hasMore,generatedAt,revision,emptyConfirmed}`；`?rev=` 命中回 `{unchanged:true}` 无 items；子会话行已对声明能力的客户端隐藏（`HOST_PLUGIN/lib/mobile/session-list-rows.js:33-68,224-257`、`HOST_PLUGIN/lib/mobile/sessions.js:323-325`） |

## 2. M2 SSE 与实时

### 2.1 两条流与响应头

- 会话流：`GET /api/mobile/v1/session/stream?sessionId=...&lastSeq=...[&parentSessionId=&mode=][&frameBatch=1]`（`HOST_PLUGIN/lib/mobile/stream.js:264,394-425`）。
- 设备流：`GET /api/mobile/v1/events/stream`（侧栏/清单信号，`HOST_PLUGIN/lib/mobile/events.js:5-15,221-235`）。
- 两条流在 `sealFrame`（即 v2 加密会话）存在时都回：
  `content-type: text/event-stream; charset=utf-8`、`x-dsh-heartbeat-ms: 15000`、`cache-control: no-cache`、`connection: keep-alive`、`x-accel-buffering: no`、`content-encoding: identity`、`x-dsh-proto: 2`（`HOST_PLUGIN/lib/mobile/stream.js:414-424`、`HOST_PLUGIN/lib/mobile/events.js:225-234`）。
- 首行注释 `": connected\n\n"`；之后每 15s 注释 `": keepalive\n\n"` + 一帧数据心跳（`HOST_PLUGIN/lib/mobile/stream.js:426,449-475`、`HOST_PLUGIN/lib/mobile/events.js:237,395-399`）。
- SSE 记录由 `HOST_PLUGIN/lib/shared/sse-write.js:199-272` 统一写：`retry: 3000`、`id: <stable>`、`data: <JSON>`，可选注释补齐行 `:     ...`（Android RN XHR 缓冲阈值，客户端忽略），记录末尾双换行。`stableEventId` 优先 `sessionId:event.seq`，否则按 `eventId/rpcId/id/approvalId` 或 `<sessionId>:<type>:<sha256前24字>`（`HOST_PLUGIN/lib/shared/sse-write.js:74-90`）。**`id:` 与 `retry:` 永远明文，不加密**（`HOST_PLUGIN/lib/shared/sse-write.js:208-213`）。
- `frameBatch=1` 时启用合帧：仅 `assistant/chunk` 可在最多 40ms / 8 条内合成 `{type:'batch', events:[...]}`；控制帧/心跳/收尾帧之前先 flush（`HOST_PLUGIN/lib/shared/sse-write.js:134-186,226-250`）。M1c/M2 初版可不传 `frameBatch=1`，逐帧消费。

### 2.2 E2EE 每帧加密与 `z` 压缩口径

- 这条流开启时 `HOST_PLUGIN/lib/mobile/guarded.js:110-112` 把 `{keys, req:{ts, nonce}}` 挂到 `req.__dshE2ee`；`createFrameSealer(req)` 取 `signedPath(req)`（从 `/api/mobile/v1/` 起的路径，不含 query）、`acceptEnc` 和请求 `ts/nonce`，并维护**每条连接从 1 开始的自增帧序号 `seq`**（`HOST_PLUGIN/lib/mobile/stream.js:274-287`）。
- 每帧处理（`HOST_PLUGIN/lib/mobile/stream.js:283-285`）：`JSON.stringify(payload)` → `compressPlain(..., acceptEnc)` → `e2ee.seal(keys.down, plain, e2ee.sseAad(path, request.ts, request.nonce, seq))` → `wrapper(sealed, z)`。
- 明文压缩（`HOST_PLUGIN/lib/shared/e2ee-plain.js:15-64`）：仅当请求头 `x-dsh-accept-enc` 含 `g` 且明文 ≥1024 字节且 gzip 后更小时执行，`z:'g'`；否则不出现 `z`。客户端解密后按 `z` 做 `gunzipSync`，未知 `z` 报错。
- 字节格式（`HOST_PLUGIN/lib/shared/e2ee.js:84-105`、`HOST_PLUGIN/lib/shared/e2ee-request.js:319-346`）：`seal()` 输出 `nonce(12B) || ciphertext || tag(16B)`；信封 `wrapper` 拆成 `{v:2, n: nonce.base64url, c: (ciphertext||tag).base64, z?:'g'}`。解密必须把 `base64url(n)` 与 `base64(c)` 拼回 `nonce||ciphertext||tag` 再 `aes-256-gcm` 解密。
- **AAD 精确字符串**：`v2|down|sse|${path}|${ts}|${nonce}|${seq}`（`HOST_PLUGIN/lib/shared/e2ee.js:112`）。`path` 是 `signedPath(req)`（`/api/mobile/v1/session/stream` 或 `/api/mobile/v1/events/stream`）；`ts` 是本次 GET 请求头 `X-Dsh-TS` 的原值字符串；`nonce` 是本次 GET 请求头 `X-Dsh-Nonce` 原值；`seq` 是**本连接逐帧自增整数**，从 1 起、不进明文信封、不连续于上一条连接。每帧独立随机 nonce，明文/密文均按 UTF-8 字节处理，不做任何规范化（`HOST_PLUGIN/lib/shared/e2ee.js:85-105,116-128`）。
- `X-Dsh-Proto: 2` 存在时 `data:` 的 JSON 必为上述信封；若已声明加密会话却收到明文帧，客户端应按畸形帧计数并重连（上游事件流对同样逻辑亦有注释，`HOST_PLUGIN/lib/mobile/events.js:135-137`）。

### 2.3 重放、缺口与心跳/重连

- 续传游标：`Last-Event-ID: <sessionId>:<seq>` 优先，或 `?lastSeq=<seq>`；`parseResumeSeq` 只认安全非负整数（`HOST_PLUGIN/lib/mobile/stream.js:239-261`）。设备流**没有 Last-Event-ID 续传**，重连靠 `replayKnownSignals()` 补发当前水位（`HOST_PLUGIN/lib/mobile/events.js:5-7,121-129,279-291`）。
- 连接建立顺序（`HOST_PLUGIN/lib/mobile/stream.js:537-595`）：先启动实时 mux 订阅，再按 `resumeSeq` 回放 `seq > resumeSeq` 的历史（`replaySince`，最多 3000 条、512KB、跨度 200；`HOST_PLUGIN/lib/mobile/stream.js:68-86,805-908`），用 `lastDeliveredSeq` 去重。带 seq 的帧推进水位；心跳、`session/live-steps`、`session/queue` 等无 seq 控制帧**不能推进水位**（`HOST_PLUGIN/lib/mobile/stream.js:226-237,491-493`）。
- 缺口出口：回放 `gap` 或 `farBehind`、字节达上限、翻译更新、mux 循环正常结束/异常时，发送 `{type:'session/resync-required', sessionId, oldestSeq, resumeSeq?, final?}` 并/或结束连接（`HOST_PLUGIN/lib/mobile/stream.js:551-556,633,721,786-793,833-837,890-893`）。客户端收到后应拉权威 `/session/messages` 快照，再带最新 `lastSeq` 重连，而不是静默跳过缺口。
- 心跳：每 15000ms 注释 + `session/heartbeat`（`{type:'session/heartbeat',sessionId,at}`，**不带 seq**）；设备流为 `device/heartbeat`。客户端活口阈值可取 35s（源码注释 `HOST_PLUGIN/lib/mobile/stream.js:229-234`），并遵守响应头 `x-dsh-heartbeat-ms`。重连退避建议参考 `retry: 3000`。
- 背压：会话流软水位 4MB 只丢无 seq 的 `assistant/chunk`；审批/提问卡、心跳、`session/turn-facts` 和所有带 seq 帧不丢；硬水位 16MB 收尾让客户端重连；`drain` 超时 20s（`HOST_PLUGIN/lib/shared/sse-write.js:17-46,222-224`、`HOST_PLUGIN/lib/mobile/stream.js:191-213`）。设备流 `shed` 立即断流重连（`HOST_PLUGIN/lib/mobile/events.js:121-140`）。

### 2.4 事件类型清单与 reducer 注意点

会话流（`HOST_PLUGIN/stream.js`）：

- `session/event`：实时宿主事件，形状 `{type:'session/event', sessionId, event:{type,seq,time,data}}`；回放路径写出的 data 是减过后的裸事件（`replaySince` 调 `writeSse(res, event, {payload})`），消费时以解密 `data.type` 判断（`HOST_PLUGIN/lib/mobile/stream.js:627-743,868-874`）。内层常见类型：`user/message`、`assistant/message`、`assistant/chunk`（`text-delta` / `tool-call-delta`；`reasoning-delta` 整帧丢弃；`tool-call-delta` 只留身份帧）、`tool/result`、`turn/start`、`turn/end`、`compaction/*`、`llm/retry*`、`command/*`、`deliverables/presented`、`tool-workflow/*`、`approval/asked`、`approval/decided`、`session/title`、`session/disposed`、`request/header` 等。
- `session/heartbeat`、`session/resync-required`。
- `session/live-steps`：`{type,sessionId,full,turn,steps}`；开流发 `full:true` 快照，之后 `full:false` 增量按 `key` 替换；**不带 seq**；换轮按 `turn` 隔离（`HOST_PLUGIN/lib/mobile/stream.js:506-517,582-587,689-695`）。
- `session/turn-facts`：`{type,sessionId,turn,...turnFactsSnapshot}`；开流与每轮变化时下发（`HOST_PLUGIN/lib/mobile/stream.js:577-580,664-669,725-731,895-901`）。
- `session/workflow-runs`：`{type,sessionId,runs}`；开流发当前树，事件变化时整树重发（`HOST_PLUGIN/lib/mobile/stream.js:588-595,670-685`）。
- `session/question-reply`：`{type,sessionId,item}`；由 `ask_user_question` 调用+结果折出（`HOST_PLUGIN/lib/mobile/stream.js:655-663`）。
- `session/queue`、`session/projection`、`session/jobs`：控制帧整帧转发；`session/jobs` 空数组也必须转发表示任务结束（`HOST_PLUGIN/lib/mobile/stream.js:744-753`）。
- `question/requested` / `question/resolved`、`approval/requested` / `approval/asked` / `approval/decided` / `approval/resolved`：可回答帧带**帧级 `rpcId`**；`approval/requested` 为宿主钩子形态，`approval/asked` 为持久化事件形态且不带 `rpcId`，插件为可回答两者合入 `rpcId`（`HOST_PLUGIN/lib/mobile/stream.js:130-140,754-763`）。
- `batch`：仅 `frameBatch=1` 时出现，`{type:'batch',events:[assistant/chunk,...]}`（`HOST_PLUGIN/lib/shared/sse-write.js:172-186`）。

设备流（`HOST_PLUGIN/lib/mobile/events.js:254-258,293-399,514-653`）：外层统一 `{type:'device/event', version:1, eventId?, sessionId?, rpcId?, payload}`；`payload` 常见 `device/list-changed`、`device/workspaces-changed`、`device/session-activity`、`device/session-state`、`device/catalog-changed`、`device/profile-changed`、`device/route-state`、`device/heartbeat`、`session/body`（暖缓存落定消息）、`session/summary`、`session/queue`、`session/subscribed`、`host/*`、`question/*`、`approval/*`，以及轻量化的 `session/event`（仅 `turn/start|turn/end|session/title|session/disposed`）（`HOST_PLUGIN/lib/mobile/events.js:168-215,253-267`）。

**Reducer 注意点**：

1. 按 `event.seq` 去重与排序；无 seq 帧不推进水位。增量草稿 `assistant/chunk` 可按 `(turn,step,chunk.index,chunk.type)` 合并（`HOST_PLUGIN/lib/mobile/stream.js:289-317`），但必须由带 seq 的 `assistant/message` 收尾落定，丢草稿不丢正文。
2. 历史与直播共用 `id` 合并；`compaction` / `command` / `retry` 按 id 原地升级；`toolResults` 补丁按 `callId` 合并即可，已 delivered 的只写状态。
3. `session/live-steps`、`session/turn-facts`、`session/workflow-runs` 是旁白快照/增量，不是会话事件；换轮按 `turn` 清空或替换；`session/queue`、`session/jobs` 无 seq 但必须处理。
4. `approval/requested` 的 `approvalId` 可能是占位 `m-<uuid>`，真 id 由 `approval/asked` 到达后补发同一张卡；用帧级 `rpcId` 回答，不用 `approvalId` 冒充（`HOST_PLUGIN/lib/mobile/stream.js:130-140`、`HOST_PLUGIN/lib/mobile/approvals.js:552-590`）。
5. 收到 `session/resync-required` 或连续畸形帧，停止增量，重新拉权威 history 再续流。

## 3. 发送 / 审批 / 模型 / 能力（M2/M3 前置）

### 3.1 发送与停止

- `POST /session/send`（`HOST_PLUGIN/lib/mobile/session-send.js:105-240`）：`{sessionId, content:[{type:'text',text}|{type:'image',mediaType,data|uploadId,name?}], mode?:'queue'|'steer', modelSelection?:{provider,model,reasoningEffort?}, clientMessageId?}` → `{ok:true,accepted:true}`。单文本块且以 `/` 开头派发 slash 命令，命中时回 `{ok:true,accepted:true,handledAs:'command'}`；未知命令回退普通消息。图片支持 `image/png|jpeg|webp|gif`。`modelSelection` 在 prompt 前落到当前会话，失败明确 400；失败错误统一经 `promptErrorObject`（含 `model-unavailable`、`prompt-failed`、`details.reason`）。
- 幂等与排队：`clientMessageId` 生成 `mobilePromptRpcId`，宿主 `request.requestId` 原样回带到 `user/message.source.rpcId`；按 `<sessionId>:<clientMessageId>` 缓存成功结果，**只缓存成功**，失败可重试；换通道重投与手点重发不会双发（`HOST_PLUGIN/lib/mobile/session-send.js:11-15,113-124,179-185,220-239`）。`mode:'steer'` 用于插话，仍受宿主繁忙语义与权限约束。
- `GET /session/delivery?sessionId=&clientMessageId=` 可核对宿主是否接受（`HOST_PLUGIN/lib/mobile/session-delivery.js:32`）；`POST /session/queue/update`（`{sessionId,itemId,action:{kind:'edit'|'remove'|'steer'}}`）管排队项（`HOST_PLUGIN/lib/mobile/sessions.js:435-451`）。
- `POST /session/stop`：`{sessionId}` → `{ok:true,accepted:true}`（`HOST_PLUGIN/lib/mobile/session-send.js:254-263`）。
- 相关：`POST /session/read` 清完成提醒（按设备）、`/session/rename`、`/session/fork`（`HOST_PLUGIN/lib/mobile/session-send.js:242-302`）。

### 3.2 审批与提问

- `POST /approval/respond`：`{rpcId, sessionId, approvalId, outcome:'allowed-once'|'rejected', reason?}` → `{ok:true,accepted:true}`；不认识或已失效回 409 `not-pending`（`HOST_PLUGIN/lib/mobile/approvals.js:46,721-768`）。`rpcId` 必须取可回答帧的帧级字段。
- `POST /question/respond`：`{rpcId, sessionId, answer:{answers}}` → `{ok:true,accepted:true}`；`answer.answers` 必须每题恰好一条、含合法 `selected`；同题同答案重发回 200，失效回 409 `not-pending`（`HOST_PLUGIN/lib/mobile/questions.js:477-531`）。
- 卡帧字段：`approval/requested` 见 `HOST_PLUGIN/lib/mobile/approvals.js:89-122`；`question/requested` / `question/resolved` 见 `HOST_PLUGIN/lib/mobile/questions.js:156-187`。

### 3.3 模型与能力

- `GET /session/models?sessionId=[&fresh=1]`（`HOST_PLUGIN/lib/mobile/session-models.js:35-130,177-205`）：`{ok:true,current:{provider,model,reasoningEffort?},defaultModel:{provider,model,reasoningEffort?},routable?,routableProviders[],groups:[{id,name,models:[{id,name,badge?,description?,reasoning?:{efforts:[{id,name,description?}],defaultEffort?}}]}],vendors?,options?,failures?,revision?,meta:{source:'host',age,revision?}}`；20 秒 TTL + stale-while-revalidate，`fresh=1` 强制等待宿主。
- `POST /session/select-model`：`{sessionId,provider,model,reasoningEffort?}` → `{ok:true,...}`；宿主不支持时明确 400（`HOST_PLUGIN/lib/mobile/session-models.js:207-223`）。
- `POST /session/model-option`：`{sessionId,provider,optionId,value}` → `{ok:true}`；provider 级设置影响该设备所有用它的会话（`HOST_PLUGIN/lib/mobile/session-model-options.js:167-186`）。
- `POST /session/team-mode` 见 §1.2。

### 3.4 已有 vs 缺口

- **已有**：M1c 只读消息/结构行/工具状态/统计/大纲/单步详情/子会话目录与历史；M2 两条 SSE、逐帧 E2EE、回放/续传、发送/停止/队列/审批/提问/模型选择/团队开关。**后端不需要为 M1c/M2 另做转发服务**。
- **明确缺口 / 注意**：
  1. `/subagents` 条目没有子代理耗时与模型字段（`HOST_PLUGIN/lib/mobile/subagents.js:63-102`）；如需在三级抽屉展示，需用 `/session/children` 的 `updatedAt/lastTurn` 与 `/session/stats` 的 `actualModel/modelTrail` 组合，或请上游插件补字段。
  2. 没有独立 `/version` 路由；版本/能力门控以 `/status` 的 `apiVersion`、`appVersion`、`capabilities`、`teamAvailable`、`subagentCapabilities` 为准。
  3. 设备级 `/events/stream` 无 `Last-Event-ID` 续传，重连必须补发当前水位快照（`HOST_PLUGIN/lib/mobile/events.js:5-7`）。
  4. 挂起审批/提问只活在插件进程内存，插件重载或宿主重启后回 409 `not-pending`，卡片需显示错误说明而不是直接收卡（`HOST_PLUGIN/lib/mobile/approvals.js:753-765`、`HOST_PLUGIN/lib/mobile/questions.js:514-528`）。
  5. 子会话发送必须走 `/subagents/prompt`（不能对 child sessionId 调 `/session/send` 或 `/session/models`，宿主回 `agent-busy`；`HOST_PLUGIN/lib/mobile/subagents.js:206-212`）。
  6. 流回放与设备流正文帧是「加速/暖缓存」，权威数据仍是 `/session/messages` 分页；不要把 `session/body` 当作唯一数据源（`HOST_PLUGIN/lib/mobile/events.js:39-71`）。

## 4. Swift 实现最小路径

### 4.1 M1c 推荐只读最小实现

按以下顺序解码即可复刻统一消息/工具/用量展示：

1. `GET /session` 取 `title/cwd/blank/agentPreset/lastSeq`；`GET /session/messages?sessionId=&limit=50&thin=1` 取首页 `items/lastSeq/hasMore/oldestSeq/toolResults`。
2. 只解码 `items[]` 的 `id, seq, time, role?, kind?, text?, blocks?, images?, turn?, turnProcess?, usage?, timing?, presentedFiles?, fileChanges?, producedFiles?, turnLifecycle?, state?, summary?, error?`。普通消息先渲染 `text` + `images`，`blocks` 中 `tool-call` 按 `callId` 建工具卡，用 `state/output/images` 或顶层 `toolResults` 补丁更新；`usage` 与 `timing` 挂 assistant 页脚。
3. 结构化行按 `kind` 映射到既有卡片；`compaction` 必须有 `text:''` 兼容；`retry/command/wake/turn-error/max-tokens/turn-aborted` 只按最小字段渲染。
4. 向前翻页用 `beforeSeq=items.first?.seq`，按 `id` 去重合并；增量用 `afterSeq=lastSeq`，`resyncRequired` 则全量重拉。
5. 子会话只读渲染：打开父会话时 `GET /session/children?sessionId=` + `GET /subagents?sessionId=` 得成员列表/状态/mode；进入子会话页用 `parentSessionId+mode` 调 `/session/messages`、`/session/step`、`/session/changes`、`/session/stream`。
6. 「模型随父会话」：`GET /session/models?sessionId=<父会话>` 作为默认选择与目录；子会话页显示父会话 `current.provider/model`，不单独调 `/subagents` 的模型字段（无此字段），发送时如需覆盖随 `session/send.modelSelection` 或 `/subagents/prompt`（具体是否允许需以宿主能力为准）。
7. 可先忽略：`vendors`、`options`、`failures`、`presented-file-stats` 的 size/mtime、`turn-outline` 搜索、workflow 树、answer-sources、run-timeline、stop-summary、batch 合帧、`x-dsh-params` 之外的私密查询参数加密、二进制分片上传。

### 4.2 M2 SSE 实现要点清单（Swift URLSession bytes）

1. 用 `URLSessionDataDelegate` 的 `didReceive data` 逐字节累积到缓冲区，按 `\n\n`（兼容 `\r\n\r\n`）切 SSE 记录；**不要等待响应结束**，并容忍任意分片边界。
2. 逐行解析：以 `:` 开头是注释（`: connected`、`: keepalive`、`:     ...` padding）直接忽略；`retry:` 记录重连毫秒；`id:` 存当前 `Last-Event-ID`；`data:` 拼接为 JSON 字符串（多行 data 用 `\n` 连接）。
3. 检查响应头 `x-dsh-proto == "2"`：`data:` JSON 解为 `{v,n,c,z?}`；校验 `v==2`；把 `n`（base64url）与 `c`（base64）拼成 `nonce||ciphertext||tag`，用 `keys.down` + `aes-256-gcm` + AAD `v2|down|sse|<signedPath>|<request ts>|<request nonce>|<frameSeq>` 解密；`frameSeq` 从 1 起逐条**数据帧**自增（注释/padding 不计），重连从 1 重新计；`z=="g"` 时先 gzip 解明文，未知 `z` 报错。`id:`/`retry:` 不参与解密。
4. 解出明文 JSON 后按 `type` 分发；`session/event` 取 `event.type/seq/time/data`；`batch` 展开 `events[]`。按 `seq` 去重、无 seq 帧不推进水位；换轮时按 `turn` 重置 live-steps/turn-facts/workflow-runs。
5. 心跳计时用 `x-dsh-heartbeat-ms`（15000）设置活口，超时未收到注释+`session/heartbeat` 则断线重连；重连带 `Last-Event-ID: <sessionId>:<lastSeq>` 或 `?lastSeq=`，首次/重连按 `retry: 3000` 退避。
6. 收到 `session/resync-required` 或连续畸形帧，拉权威 `/session/messages` 后重新开流；不要把 `session/body` 当唯一数据源。
7. 审批/提问帧保留帧级 `rpcId`；`approval/requested` 的占位 `approvalId` 可被 `approval/asked` 补发替换，回答一律用 `rpcId`。
