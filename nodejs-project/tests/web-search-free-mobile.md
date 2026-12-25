# `dsh-web-search-free@1.11.1` 手机本机 DSH 契约核查

> 只读审计本机桌面安装的 `dsh-web-search-free@1.11.1`（MIT）：`C:\Users\Administrator\.dsh\profiles\desktop\node_modules\dsh-web-search-free`，以下称 `PLUGIN`。未联网访问真实服务，未写真实 Key/URL，未改插件源码。
>
> 与本仓库的关系：`nodejs-project/package.json` 固定依赖 `dsh-web-search-free: 1.11.1`；provider 的 `insert` 注册行由 `main.mjs` 启动前通过 `patches/ensure-web-search-free-profile-patch.mjs` 幂等写入手机自己的 web profile 用户 patch `$DSH_HOME/profiles/web/cordis.patch.yml`（`DSH_HOME=HARNESS_MOBILE_DATA/home/.dsh`），**不再**写进命令行 overlay `patches/web-ios.yml`，也不加载插件自带 `PLUGIN/cordis.patch.yml`、不写 `- id: web` 覆盖默认；`main.mjs` 的 `registerHooks.resolve` 仍把 `dsh-web-search-free` 显式映射到 App 内 `node_modules/dsh-web-search-free/dist/index.js`（DSH profile loader 不会自动从该目录解析第三方包）。离线回归见 `tests/web-search-free-profile-patch.test.mjs` 与 `tests/web-search-free-hook.test.mjs`。

## 1. 依赖与包形态

- `PLUGIN/package.json`：ESM（`"type": "module"`），`exports["."] = ./dist/index.js`，`exports["./client"] = ./dist/client.js`，`engines.dsh >= 0.2.2-rc.2`；仅生产依赖 `@deepseek-ai/schemastery: ^3.18.3`，peer 为 `@deepseek-ai/cordis: ^4.0.1`（optional）。本仓库 `package.json` 固定 `@deepseek-ai/schemastery: ~3.20.1`，满足 `^3.18.3`（同 3.x 且 ≥3.18.3），CI `npm install --omit=dev --os=ios --cpu=arm64 --ignore-scripts --no-audit --no-fund --loglevel=error` 无 lockfile，npm 会按依赖树复用 3.20.1，无需提交 lock 更新。
- 只用插件 host 半边 `dist/index.js`；`dist/client.js` 是 React 浏览器卡片，手机 Swift 自绘，无需加载。不要把整个桌面 profile 拷进 App。
- `main.mjs` 的解析钩子只映射根入口与受限子路径；`dist/index.js` 内部的 `./providers/*.js` 等相对导入从真实 file URL 直接解析，`@deepseek-ai/schemastery` 沿该 file URL 向上找到 `nodejs-project/node_modules/@deepseek-ai/schemastery`。回归测试见 `nodejs-project/tests/web-search-free-hook.test.mjs`。
- 静态检查：本机 Node v24.22.3 `node --check` 对 `PLUGIN/dist/*.js`（6 个）与 `PLUGIN/dist/providers/*.js`（16 个）共 22 个文件全 PASS。

## 2. 默认 provider 与官方包

- 官方 `web` 行：`PLUGIN` 自己的 `cordis.patch.yml` 会把 `web.searchProvider/fetchProvider` 钉成 `web-search-free`；**我们的 `web-ios.yml` 与 web profile 用户 patch 刻意都不应用它**，因此默认仍按 DSH rc.4 `@deepseek-ai/dsh-web/src/index.ts` 的官方 `WebRuntime` 选择规则：
  - 未显式配置 `searchProvider` 时，DeepSeek 模型路由（`deepseek-official` / `deepseek-account`）优选 `deepseek-official`；其它模型路由或非模型请求优选 `deepseek-search-api`。
  - 未显式配置 `fetchProvider` 时，只有一个可用 provider 才自动选中；多个可用时需显式配置，否则 `WEB_PROVIDER_AMBIGUOUS`。
  - `web` 行 `static.Config` 为 `z.object({ searchProvider: z.string().volatile(), fetchProvider: z.string().volatile() })`；每次调用实时读取，设置变更无需重启。
- 官方 provider 注册（`HOST_PLUGIN` = 桌面 profile `node_modules`）：
  - `HOST_PLUGIN/@deepseek-ai/dsh-base/cordis.patch.yml`：`web-search-deepseek` 注册 `deepseek-search-api`；`web-deepseek-api`；`web-fetch-http` 注册 `http`；`web` 行默认 `fetchProvider: http`（`dsh-base` 虽注释 `searchProvider: deepseek-official`，但 `dsh-web` 的 `WebRuntime.Config` 不声明该默认，且 `dsh-web-app/cordis.patch.yml` 的 `web` 行也不设它；运行期由 `WebRuntime` 优选规则决定）。
  - `HOST_PLUGIN/@deepseek-ai/dsh-web-app/cordis.patch.yml`：`web` 行只覆写 `host/port/tls/compression/compressionLevel/compressionThresholdBytes`，不设 `searchProvider/fetchProvider`；`web-search-deepseek` 与 `web-fetch-http` 仍由 base 提供。
  - `HOST_PLUGIN/@deepseek-ai/dsh-llm-deepseek-api-key` 与 `dsh-llm-deepseek-account` 提供 `deepseek-official` / `deepseek-account` 模型路由。手机包 `nodejs-project/package.json` 当前只列 `@deepseek-ai/dsh`、`dsh-fs-sandbox`、`dsh-llm-pi-ai`、`dsh-user-approval`、`dsh-web-search-free`；`dsh` 的 `dependencies` 包含 `dsh-base`、`dsh-web-app`、`dsh-web-search-deepseek`、`dsh-web-deepseek-api`、`dsh-web-fetch-http`、`dsh-settings`、`dsh-api-settings-controller` 等，因此这些官方包随 `@deepseek-ai/dsh@0.3.0-rc.4` 一起安装，不需要在手机 `package.json` 逐个追加。

## 3. 插件注册与设置字段

- `PLUGIN/dist/index.js` 导出 `name='web-search-free'`、`inject=['web']`、`SETTINGS_NAMESPACE='web-search-free'`、`Config`、`apply(ctx, config)`。注册两个 provider id 均为 `web-search-free`：
  - `ctx.web.registerSearchProvider({ id:'web-search-free', available: () => getActiveProviders('search').length > 0, ... })`（`dist/index.js:704-706`）。
  - `ctx.web.registerFetchProvider({ id:'web-search-free', available: () => enableFetch!==false && ... , ... })`（`dist/index.js:792-807`）。
- 在 DSH rc.4 中 `SettingsForms` 以 profile entry id 为 namespace，投影 `volatile` 字段；`SettingsController` 把 `describe()` 与 `update/replace/mutate` 暴露在 `settings` Remote：
  - `settings/describe` 返回 `{writable, hasDocument, namespaces:[{ns, schema, value, base?, user?, secrets, revision, ...}]}`；`value` 经 `redactSecrets` 脱敏（`role('secret')` 字段才脱敏）。
  - 未保存过配置时 `web-search-free` 是否仍在 `namespaces`：按 rc.4 `SettingsForms.describe()`，只要 entry 已激活且 `volatileForm(schema)` 非空就列出该 ns，跟 `user` 是否为空无关；插件 `Config` 全字段 `.volatile()`，因此**理论上必定出现**（`value` 含 schema 默认值，`user` 可为空，`revision` 从 0 起）。真机仍需确认 entry 激活无异常；若前端要额外保险，可用 `GET /api/web-search-free/stats`（200 即 host 已加载，404 即未加载）做二次探测，但该路由无 `ok/value` 外壳，不能直接用 `rawRouteJSON` 解析。
  - `settings/mutate` args：`{ ns, ops:[{op:'set', path:[...], value} | {op:'unset', path:[...]}], expectedRevision? }`。`expectedRevision` 来自 `describe` 对应 namespace 的 `revision`，省略则无条件写；版本漂移返回 `settings/conflict {expected, actual}`，需重读再写。
- 本次加载后 `namespaces` 应包含 `ns:'web'`（`value.searchProvider` / `value.fetchProvider`，`revision`）与 `ns:'web-search-free'`（`value` / `user` / `revision`）。典型切换：`settings/mutate` ns=`web` set `['searchProvider']='web-search-free'` 与 `['fetchProvider']='web-search-free'`，或 `unset` 二者恢复官方默认；写后回读 `settings/describe` 确认 `revision` 与新值。作用域是 profile 的 `cordis.patch.yml`，重启保留。
- **build42 真机保存失败根因与架构结论**：`dsh-config-editor/src/index.ts` 的 `replaceConfig()` 要求 entry 的声明 `index < prefix.length`（即声明必须在 bundle/profile patch 前缀内）。build42 把 `- insert: - id: web-search-free` 放在 `--patch patches/web-ios.yml` 命令行 overlay 中，overlay 位于 prefix 之后，因此 `settings/mutate` 对 `web-search-free` 必抛 `Configuration for "web-search-free" is overridden by a home patch or command-line overlay`。修复后 `main.mjs` 启动前用 `patches/ensure-web-search-free-profile-patch.mjs` 把该 insert 行幂等迁入 `$DSH_HOME/profiles/web/cordis.patch.yml`（profile patch 属 prefix），并保留其余 overlay 内容与所有已保存的用户配置行；DSH 写设置时会在同一文件追加 `- id: web-search-free ... config:`，再次启动的 seed 只检查 insert 声明、不覆盖该 config。本地已用真实 DSH config-editor/settings HTTP 接口复现「overlay 拒绝 / profile patch 保存成功」两态（见 `tests/web-search-free-profile-patch.test.mjs`）；iOS 真机仍需重新构建安装后验收。
- `PLUGIN/dist/index.js:63-120` 的 `Config` 把全部字段 `.volatile()`，因此可直接 `settings/mutate` 写入 `web-search-free` 并即时生效，无需重启；`liveConfig()` 在每次 search/fetch 时读 volatile 引用（`dist/index.js:124-144,430`）。
  - `searxngApiKey`：`Schema.string()`，多行一行一个 SearXNG 实例 URL（带 `/search` 或尾斜杠会被 `searxng.js:6-21` 清理）；实例需启用 JSON 格式（`search.formats` 含 `json`），否则 403。SearXNG 只支持搜索，`supportsFetch:false`（`dist/providers/searxng.js:22-25,65-68`）。
  - `tinyfishApiKey`：`Schema.string()`，多行一行一个 TinyFish API Key；支持搜索 + 抓取（`supportsFetch:true`，`dist/providers/tinyfish.js:9-11,22-99`）。
  - `providerOrder`：`Schema.array(Schema.union([...13 个引擎]))`，默认含全部 13 个（`['tinyfish','searxng','anysearch','baidu','tavily','brave','exa','firecrawl','volcengine','serpapi','jina','serpingapi','keenable']`）。只写 `["searxng","tinyfish"]` 或 `["tinyfish","searxng"]` 可避免其它引擎被隐式尝试；注意 `getActiveProviders` 会把 `Object.keys(availableProviders)` 追加到顺序表尾，但只有对应 `<name>ApiKey` 非空才进入调用链，其它字段保持空时不会影响这两个引擎（`dist/index.js:453-481`）。
  - `enableFetch`：`Schema.boolean().default(true)`；`false` 时 provider `available()` 返回 false，seam 对 `web_fetch` 报 `WEB_PROVIDER_CONFIGURED_UNAVAILABLE`，工具本身不消失。
  - 其它字段：`fetchSource` 默认 `'providers'`、`searchStrategy` 默认 `'fallback'`、`parallelEngines` 默认 2、`region/language/freshness`、`blockedDomains/preferredDomains`、`snippetLength`、`keylessJinaFetch` 默认 true、`cacheMinutes` 默认 10、`showSidebarPanel` 默认 true（手机 Swift 不需用）。
- **脱敏状态**：`tinyfishApiKey` 与 `searxngApiKey` 在 `Config` 中都是 `Schema.string()`，没有 `.role('secret')` 标记；因此 `settings/describe` 的 `value` 字段**返回明文字符串**（只在 `redactSecrets` 对 `role('secret')` 时才脱敏）。客户端仅判断非空、不要把值回显或写入日志/仓库；服务端 `testKeys` 返回 `maskKey(key)` 的脱敏标记（`dist/index.js:259-273`）。

## 4. 测试路由与 `rawRouteJSON` 兼容

- `PLUGIN/dist/index.js:377-379,931-975`：通过 `ctx.connection.fetch.register` 注册三条 exact route（共享 `/api` 连接，已由 Host/Origin fence + Cookie 鉴权）：
  - `GET /api/web-search-free/stats` → `{since, cacheHits, rows, version, routeOverrides}`（无 `ok` 外壳）。
  - `POST /api/web-search-free/test-keys` → body `{engine:'searxng'|'tinyfish', keys?:string[]}` → `{engine, results:[{key(masked), ok, ms, results?, error?}]}`（无 `ok` 外壳；`MAX_TEST_KEYS=10`；`keys` 省略时用已存配置）。
  - `GET /api/web-search-free/check-update`（仅需要时）。
- Swift `WebEngine.rawRouteJSON(path, method, body, timeout)`（`HarnessMobile/WebEngine.swift:144-184`）直接向 `origin + path` 发送带登录 Cookie 的普通 HTTP：
  - **路径与认证**：完全匹配（都是 `origin + '/api/web-search-free/test-keys'`，Cookie 同源），无需 `/api/<method>` 的 client-request envelope。**但响应解析契约不兼容**：`rawRouteJSON` 要求顶层 `ok:true` 并取 `reply["value"]`，或顶层 `error`；插件返回的是裸 `{engine,results}` / `{since,...}`（不含 `ok`），会被 `rawRouteJSON` 抛成「返回了无法解析的响应（HTTP 200）」。
  - 203ms 级网络测试超时可直接用较长 `timeout`；前端若继续使用 `rawRouteJSON`，需要另加一个接受裸 JSON 的 HTTP 方法，或让上游插件给响应加 `{ok:true, value:...}`（当前版本不会）。

## 5. NodeMobile 兼容性风险

- host 半边 `dist/index.js` 只用 `node:fs` / `node:os` / `node:path`（读 `package.json` 版本与旧 settings.yaml 迁移提示）、`@deepseek-ai/schemastery`、`fetch`、`AbortController`、`setTimeout`、`process.env.DSH_HOME`、`new URL`、`Response`；无动态 `import()`、无 `require()`、无 native addon、无 `worker_threads`/`net`/`vm`（`dist/index.js:1-4,184,331-349,384-391,964`；`dist/providers/*` 全用全局 `fetch`/`URL`）。与 Node 24 / iOS NodeMobile 的 ESM 宿主加载兼容面较好。
- 唯一需真机确认的全局：`AbortSignal.timeout(8_000)` 仅用于可选的 `check-update` 路由（`dist/index.js:964`），不影响搜索/抓取/测试路由。
- `--experimental-vm-modules` 不是必须：官方 Cordis loader 以原生 ESM 加载插件；`node-cli.mjs` 的受控 ESM 不参与此路径。
- `ctx.connection.fetch.register` 在 rc.4 是否提供 exact-route registry 需真机加载确认；插件代码对缺失服务做了降级（不注册 stats/test/check-update 路由，`dist/index.js:926-934`），届时前端探测 404 即可。
- 网络访问仍由宿主进程直接发 `fetch`（TinyFish/SearXNG），不经 `node-cli` 的受控网络门；用户填写的 URL/Key 不进入本仓库或日志。

## 6. 前端注意事项摘要

1. 默认仍走官方 DeepSeek；`web` 行没有 `- id: web` 覆盖，用户切到 `web-search-free` 后 `settings/mutate` 写 `web.searchProvider/fetchProvider`。
2. `web-search-free` 的 provider 注册行必须在 `$DSH_HOME/profiles/web/cordis.patch.yml`（由 `main.mjs` 幂等 seed，不能回退到 `--patch` overlay），之后设置字段可直接 `settings/mutate` 写，即时生效且持久化；`tinyfishApiKey`/`searxngApiKey` 在 `describe` 中是明文，前端只判空、不回显。
3. 只启用 SearXNG + TinyFish 时，`providerOrder` 写 `["searxng","tinyfish"]` 或 `["tinyfish","searxng"]`，并把其它 `*ApiKey` `unset`；SearXNG 只搜索、不抓取，抓取由 TinyFish / keyless Jina / `http` 本地兜底负责。
4. `/api/web-search-free/test-keys` 的路径/Cookie 与 `rawRouteJSON` 匹配，但响应没有 `ok/value` 包装；需新增裸 JSON 解析或上游适配，且失败时错误体是 `{error:string}` 而非 `{error:{code,message}}`。
