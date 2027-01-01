# Bark 本地桥（tools/bark-bridge）

把 **本机 DSH 移动插件** 的离线推送（`POST /p/2eca4a79c023be23b50de52ebd01dcfc/push/send`）转成 **Bark** 推送（`POST https://api.day.app/push`），让装了 Bark（官方 Finb 版）的手机收到「任务完成 / 失败 / 需要处理」通知。只用 Node 18+ 内置模块，无第三方依赖，不读写 `relay.json`。

```
dsh-mobile-plugin (push-notify) ──POST /p/<prefix>/push/send──▶ 127.0.0.1:<port>  bark-bridge ──POST /push──▶ api.day.app
         Authorization: Bearer <sendKey>                        （校验 sendKey、去重；默认不跳过）        device_key=<barkKey>
```

## 1. 配置

**路径优先级**：环境变量 `BARK_BRIDGE_CONFIG` → `~/.dsh/bark-bridge.json`（Windows：`%USERPROFILE%\.dsh\bark-bridge.json`）。**字段值**可用环境变量 `BARK_KEY` / `BARK_SEND_KEY` / `BARK_PORT` 覆盖（非空环境变量优先于文件）。启动时缺 `barkKey` 或 `sendKey` 直接非 0 退出，错误信息不回显任何值。

```json
{
  "barkKey": "<你的 Bark device_key，只放本机配置，不进仓库>",
  "sendKey": "<随机长串，必须与 relay.json 的 pushSendKey 完全相同>",
  "port": 18765,
  "instanceId": "<可选：relay.json 的 instanceId，仅用于诊断>",
  "barkApiBase": "https://api.day.app"
}
```

| 字段 | 必填 | 默认 | 说明 |
| --- | --- | --- | --- |
| `barkKey` | 是 | — | Bark App 里那串 device_key；只出现在发给 `barkApiBase` 的请求体里 |
| `sendKey` | 是 | — | 插件请求桥时 `Authorization: Bearer <sendKey>`；与 `relay.json` 的 `pushSendKey` 同一枚 |
| `port` | 否 | `18765` | 只绑定 `127.0.0.1`；`0` = 系统分配临时端口（测试用，启动日志会打印实际端口） |
| `instanceId` | 否 | — | 配置后，`x-dsh-instance` 与它不一致只在日志/诊断里标 `instance=mismatch`，**不拒绝**（鉴权只认 sendKey） |
| `barkApiBase` | 否 | `https://api.day.app` | 自建 Bark 服务或测试 mock 用；只接受 http(s) 入口，不能带查询串/片段 |
| `dedupeTtlMs` | 否 | `60000` | 扩展项：去重 TTL（毫秒），`0` 关闭去重 |
| `barkTimeoutMs` | 否 | `8000` | 扩展项：单次 Bark 请求超时；须小于插件 10s 的 POST 超时 |
| `skipWhenOnline` | 否 | `false` | **默认 false：即使 `excludeDeviceIds` 非空也照发 Bark**（插件的 exclude 只说明手机还挂着 SSE 长连接，不等于前台正在看这个会话/能弹本地通知；App 挂起、锁屏或开着会话 A 时会话 B 完成都会漏本地通知）。显式设 `true` 才恢复「有在线连接就跳过」（仅适合确认不会漏通知的场景）；环境变量 `BARK_SKIP_WHEN_ONLINE=true/false` 可覆盖 |

> 配置目录与 `relay.json` 同在家目录的 `.dsh` 下；该文件由本机管理员手写，**不要提交到仓库**。`sendKey` 可用 `node -e "console.log(require('crypto').randomBytes(24).toString('base64url'))"` 之类生成，然后同时填进 `relay.json` 的 `pushSendKey` 与本配置。

## 2. 启动

前台直接跑（`node` 路径按本机实际；本仓库门禁用的 node 示例）：

```powershell
$node = 'C:\Users\Administrator\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe'
& $node 'G:\IOS\Harness Mobile\tools\bark-bridge\bark-bridge.mjs'
# 指定别的配置文件： $env:BARK_BRIDGE_CONFIG = 'D:\secrets\bark-bridge.json'
```

启动成功会打一行：`... listening url=http://127.0.0.1:18765 version=1.0.0 dedupe=60000ms timeout=8000ms`。按 `Ctrl+C` 或发 `SIGTERM` 会打印 `shutdown` 并关闭监听。**常驻/开机自启/计划任务由 lead 的启动项负责，本工具不安装任何常驻进程。**

## 3. 与 `relay.json` 的关系（lead 配置）

| `relay.json` 字段 | 值 | 说明 |
| --- | --- | --- |
| `pushUrl` | `http://127.0.0.1:18765` | **不要带 `/p/...` 前缀**：插件 `withPrefix` 会自己拼 `/p/2eca4a79c023be23b50de52ebd01dcfc`，再拼 `/push/send` |
| `pushSendKey` | 与桥配置 `sendKey` 相同 | 插件发 `Authorization: Bearer <pushSendKey>` |
| `pushRegisterKey` | 不需要 | 有 `pushSendKey` 时 `ensurePushCredentials` 返回 `ready`，不会去注册；`pushConfiguredOf` 也因 `pushUrl`/`pushSendKey` 为真 |

`pushUrl` + `pushSendKey` + `instanceId` 齐全时 `pushSendTargetOf` 返回 `{ baseUrl: pushUrl + prefix, token: pushSendKey, instanceId }`。桥**不读也不改** `relay.json`；两边的 `sendKey` 必须一致，否则桥回 401，插件会重试并把帧放进发件箱。

## 4. 协议

### `GET /health`（只读）

`200`，示例：`{"ok":true,"configured":true,"uptime":42,"version":"1.0.0","counters":{"pushRequests":18,"sent":14,"deduped":3,"skippedOnline":1,"failed":4,"unauthorized":4,"badRequests":4},"recent":[{"at":"2027-01-01T10:00:00.000Z","kind":"completed","session":"session-","result":"sent"}]}`。
`recent` 最多 20 条，只含时间 / kind / sessionId 前 8 字符 / 结果（失败带 `reason`）；**不含 barkKey、sendKey、标题、正文**。`POST /health` → `405`。

### `POST /p/2eca4a79c023be23b50de52ebd01dcfc/push/send`

请求头（插件原样发送）：`content-type: application/json`、`authorization: Bearer <sendKey>`、`x-dsh-instance: <instanceId>`。
请求体是插件 payload（`title`、`body`、`sessionId`、`workspaceId?`、`kind: completed|failed|pending`、`category?`、`interaction?`、`eventId?`、`endedAt?`、`excludeDeviceIds?` …），上限 **64KB**。

| 响应 | 何时 | 插件视角 |
| --- | --- | --- |
| `200 {"ok":true}` | 已转发 Bark（Bark HTTP 200 且 `code === 200`） | 成功，删发件箱同事件 |
| `200 {"ok":true,"skipped":"online"}` | **仅当显式配置 `skipWhenOnline: true`** 且 `excludeDeviceIds` 为非空数组：有意不转发 Bark（默认 `false` 时不会发生） | 成功，不重试 |
| `200 {"ok":true,"deduped":true}` | 同 key 在 TTL 内已发成功 / 正在发且成功 | 成功，不重试 |
| `401 {"ok":false,"error":"unauthorized"}` | 缺/错/非 Bearer 的 `Authorization`（SHA-256 后常量时间比较） | 失败 → 重试 + 发件箱 |
| `400 {"ok":false,"error":"invalid_json"｜"invalid_payload"｜"bad_request"}` | body 不是 JSON / 不是对象 | 失败 → 重试 + 发件箱 |
| `413 {"ok":false,"error":"payload_too_large"}` | body > 64KB（按 content-length 或累计字节） | 失败 → 重试 + 发件箱 |
| `404 {"ok":false,"error":"not_found"}` | 其它路径 | — |
| `405 {"ok":false,"error":"method_not_allowed"}` | 已知路径但方法不对（带 `Allow`） | — |
| `502 {"ok":false,"error":"bark_failed","reason":"bark-http-500｜bark-code-400｜bark-code-invalid-json｜timeout｜network-<code>"}` | Bark 非 HTTP 200、HTTP 200 但 JSON `code ≠ 200`/非 JSON、超时（默认 8s）、网络错误 | 失败 → 重试 + 发件箱 |

**错误语义**：非 2xx 一律让插件按自身策略重试（同一次收尾约 1s/3s/9s 退避，仍失败则进 `~/.dsh/mobile-push-outbox.json`，约 24h 内按 2s/10s/30s/60s/5min 退避重放；重启后也会补发）。桥的 Bark 超时（默认 8s）小于插件的 10s，保证插件先拿到明确失败而不是自己超时。**失败不记去重**，所以插件重试会真正再发一次 Bark。

### 转发到 Bark 的字段

`POST ${barkApiBase}/push`，`content-type: application/json`：

| Bark 字段 | 取值 |
| --- | --- |
| `device_key` | 配置 `barkKey` |
| `title` | `payload.title` 去空白后非空则用它；否则 `Harness Mobile` |
| `body` | `payload.body` 去空白后非空则用它；否则按 kind 回退：`completed`→`任务已完成`、`failed`→`任务失败`、`pending`→`需要你的处理`、未知 kind→`有新通知` |
| `group` | 固定 `Harness Mobile` |
| `url` | `payload.sessionId` 为非空字符串时：`harnessmobile://session?id=<encodeURIComponent(sessionId)>`；否则**不传** |
| `sound` / `level` | **不传**：Bark 默认铃声、默认 active 级别（不激进用 `timeSensitive`） |

`category`、`interaction`（审批/提问按钮、`rpcId`、`approvalId` 等）**不转发给 Bark**：Bark 通知不支持就地作答按钮；用户点通知由 Bark 直接打开 `url` 深链回到 App 会话（App 侧由 build 134 深链任务支持）。`eventId` 只用于去重，不发给 Bark。

## 5. 去重（内存，短 TTL）

- **key**：优先 `eventId`（插件对轮次用 `sessionId:turn:N:status`、对卡用 `sessionId:card:rpcId:approvalId`，天然区分「同一会话连续两轮」与「占位 approvalId → 真 id 升级」）。没有 `eventId` 时退回内容哈希：`sessionId + kind + title + body + category + interaction.rpcId + interaction.approvalId + endedAt + turn`，尽量不合并连续轮次。
- **TTL**：默认 60s（`dedupeTtlMs` 可调，`0` 关闭）。**只在 Bark 成功后记**；失败立即删除，重试不会被吞。
- **并发**：同一 key 同时到达时共享同一发 Bark；都成功 → 一个 `200 {ok:true}`、其余 `200 {ok:true,deduped:true}`；Bark 失败 → 都得到 502（让插件重试）。
- 去重只在内存、不跨重启；超过 TTL 的 outbox 补发会再次弹 Bark。这能兜住插件「成功响应丢失后的重试」以及「同一事件重复 POST」，同时不会把连续多轮完成通知合并。

## 6. 安全注意

- 只 `listen('127.0.0.1')`，不监听 `0.0.0.0`；本机其它用户/进程能访问该端口，`sendKey` 是唯一门槛，请用长随机串。
- `barkKey`、`sendKey` **只放在 `~/.dsh/bark-bridge.json`（仓库外）** 或环境变量；本目录文件、README、测试只含占位符/假值。建议把该配置文件 ACL 限制为当前用户。
- 桥的 stdout 日志与 `/health` 不打印/不返回任何 key、`Authorization`、标题或正文（`/health` 的 `recent` 只有 sessionId 前 8 字符）；配置解析失败也不回显原文。
- 默认 `barkApiBase=https://api.day.app` 走 HTTPS；若改成明文 `http://` 的非本机地址，`device_key` 会明文传输——自建服务请用 HTTPS，明文只用于本机 mock。
- 不要提交 `relay.json`、`~/.dsh/bark-bridge.json`、`~/.dsh/mobile-push-outbox.json`；仓库内 `git grep` 不应出现真实 key。

## 7. 自测（不会真发 Bark）

```powershell
& $node 'G:\IOS\Harness Mobile\tools\bark-bridge\test-bridge.mjs'
```

脚本用内置模块：在 `127.0.0.1` 随机端口起 mock Bark（记录收到的 JSON），把假 `barkKey`/`sendKey` 与 `barkApiBase` 写进临时目录的配置文件，用随机端口（`port: 0`）启动桥子进程，逐项断言；结束时杀子进程、关 mock、删临时目录。覆盖 25 项（默认端口 18765 空闲时 25 通过；桥正在常驻占用时该项 skip，24 passed + 1 skipped）：`/health`、404/405、缺失/错误/非 Bearer 令牌 401、completed/failed/pending/未知 kind 的字段与回退、`sessionId` 深链编码、`excludeDeviceIds` 非空仍默认转发 / 显式 `skipWhenOnline=true` 才跳过（含空数组转发）、同 eventId 去重、连续两轮不误合并、无 eventId 的内容+endedAt 去重、Bark 500 / `code≠200` / 非 JSON / 超时 → 502 且失败不记去重、同 eventId 并发合并、`x-dsh-instance` 不符仅诊断、64KB 超限（content-length 与 chunked）、非法 JSON/数组、`/health` 诊断不含秘密、环境变量覆盖与 `dedupeTtlMs=0`、7 个启动失败场景非 0 退出且不回显秘密、缺省端口 18765（被占用则跳过该条）、日志单行且不含 key/请求头。

> 测试子进程的 stdout/stderr 走临时文件 fd（不是管道）：Windows 沙箱下 `spawn` 的 pipe stdio 会 `EPERM`；这不影响桥本身。测试里 Bark 是 mock，**不要**把 `barkApiBase` 指向真实 `https://api.day.app` 跑测试；真实发送由 lead 配好真 key 后手工验证。

**手工冒烟（真实配置下会真发到手机，先确认 `barkKey` 正确）**：

```powershell
Invoke-RestMethod http://127.0.0.1:18765/health
$headers = @{ 'content-type' = 'application/json'; authorization = "Bearer $env:BARK_SEND_KEY" }  # 或把 <sendKey> 填进变量，别写进脚本文件
$body = @{ title = 'Bark 桥测试'; body = '来自本地桥的手工测试'; sessionId = 'session-123'; kind = 'completed'; eventId = 'manual-smoke-1' } | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:18765/p/2eca4a79c023be23b50de52ebd01dcfc/push/send' -Headers $headers -Body $body
```

## 8. 诊断与排错

- `Invoke-RestMethod http://127.0.0.1:18765/health` 看 `counters` 与 `recent`（`sent`/`deduped`/`skipped-online`/`failed`+`reason`）。
- 日志行示例：`2027-01-01T10:00:00.000Z push kind=completed session=session- result=sent`、`... result=skipped-online`、`... result=deduped`、`... result=failed reason=bark-http-500`、`... result=unauthorized`、`... push kind=pending session=abcd1234 result=sent instance=mismatch`。
- 常见问题：插件一直重试/发件箱涨 → 看 `/health` 的 `unauthorized`（两边 sendKey 不一致）或 `failed` 的 `reason`；`bark-code-400` 多为 `barkKey` 无效；`network-*`/`timeout` 检查网络与 `barkApiBase`；默认不应出现 `skip`（除非显式开了 `skipWhenOnline=true`）。

## 9. 未做 / 边界

- 不转发审批/提问按钮（Bark 无对应能力）；通知只负责「叫醒 + 点开深链」。
- 不做 Bark 注册/撤销、不做多设备 fan-out（单个 `barkKey`）、不保存 Bark 历史、不做持久化去重。
- 不实现 `/p/<prefix>/push/token/delete`（返回 404）：吊销手机授权时插件对「推送服务」的撤销调用会失败返回 `false`（调用方不阻塞本地吊销）；Bark 侧本来也没有登记可撤。
- 不管理 `relay.json`、不安装常驻/自启、不代发真实测试通知（由 lead 用真实配置验证）。
- 非 ASCII 标题/正文按 JSON 原样发给 Bark；不额外截断（插件已把完成/失败正文截到 200 字符）。
