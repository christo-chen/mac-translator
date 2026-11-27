# 共享 AI 中转

原生 App → Workers 入口流式转发 → DeepSeek。一个 SQLite Durable Object 只保存额度、预算预占、随机会话标识和统计，不接收对话内容。运行时没有第三方库；Wrangler、TypeScript、Miniflare 和类型包仅作开发依赖，版本及完整依赖树固定在 package.json / package-lock.json。

默认模型 deepseek-flash，非思考模式、temperature=0。自带 Key 的 App 直接请求 DeepSeek，不进入本服务；本服务不接受或保存客户端的个人 Key。

## 本地测试

Node 26.4.0 已验证。下面只使用本地 workerd、临时 SQLite 和假上游，不需要账号或 secret：

```bash
unset DEEPSEEK_API_KEY
cd server/proxy
npm ci
npm test
```

测试不运行 Wrangler 登录、部署或账号查询。Miniflare 采用与固定 Wrangler 相同的 5.20261127.0-beta 版本，使用它提供的 convertV4MiniflareOptions 适配器；显式载入编译后的三个模块。所有外部出站访问在夹具中拒绝。

## 由开发者本人部署

以下命令由账号所有者在自己的终端执行。不要把真实 Key、管理口令、Cloudflare 令牌发到聊天、写入配置或放进 App。

```bash
unset DEEPSEEK_API_KEY
cd server/proxy
npm ci
npm test
npx wrangler login
npx wrangler secret put DEEPSEEK_API_KEY
npx wrangler deploy
```

login 会打开浏览器，由您授权。secret put 提示后，粘贴**专门为本服务新建的 DeepSeek Key**；输入值只上传为 Cloudflare secret，不写入项目。首次若提示创建同名 Worker，请确认创建，再部署代码和 SQLite migration。Worker 名称在 wrangler.jsonc 的 name 中，可在首次部署前修改。记录 deploy 输出的 HTTPS workers.dev 地址。

App 配置：在项目根目录编辑已忽略的 `App/Config/Local.xcconfig`，加入下面一行，把域名替换为您刚部署的地址：

```xcconfig
AI_PROXY_BASE_URL = https:/$()/您的Worker名称.您的子域.workers.dev
```

`$()` 是空构建变量，用来避免 `//` 被 xcconfig 当作注释；展开后为普通 HTTPS URL。该配置经 Info.plist 的 AIProxyBaseURL 进入 App，只包含公开地址。Base.xcconfig 默认留空；留空或不合法时仍为原有缺 Key 行为。不要在 URL 中附带口令、查询参数或个人 Key。

回项目根目录构建：

```bash
unset DEEPSEEK_API_KEY
bash App/scripts/build.sh
```

部署后请自行验证免费／个人Key路由、额度和流式取消，不要记录正文或凭证。

## 限额与计量

| 配置项（wrangler.jsonc 的 vars） | 默认值 | 规则 |
|---|---:|---|
| REQUESTS_PER_MINUTE | 50 | 每设备固定 UTC 分钟窗口；chat、document/start、quota 共享计数，失败请求也计入 |
| CAPTION_SECONDS_PER_DAY | 3600 | 每设备 UTC 日；按 caption_segments 秒数向上取整到毫秒，合并求和，同句 ID 重试去重 |
| DOCUMENTS_PER_DAY | 10 | 每设备 UTC 日；同一 document_id 的暂停、继续、重试与续期不重复计次 |
| GLOBAL_DAILY_USD | 3 | 全设备共享的本服务预算，0 可暂停新免费请求 |
| DOCUMENT_TOKEN_TTL_SECONDS | 7200 | 文档令牌两小时或 UTC 日末到期，取较早者 |
| REQUEST_BODY_BYTES | 262144 | 流式读取时限制实际字节，不仅检查 Content-Length |
| PURPOSE_LIMITS_JSON | 见下表 | 可覆盖各用途 messages、bytes、output，带合法范围校验 |
| TOKEN_PRICES_JSON | 见下文 | 美元／百万 token，两档价格 |
| CHINESE_HOLIDAYS_JSON | [] | UTC 日期字符串数组；按官方节假日费率维护 |

管理统计不计入设备请求数，读取不会更改统计。UUID 是自报的安装实例标识，不是防伪身份；重新伪造标识或用途不能突破统一预算，但可绕过设备级计量。本轮不增加账户系统或 App 鉴权。

| purpose | 最大 messages | content 总 UTF-8 字节 | 最大输出 token |
|---|---:|---:|---:|
| lookup | 8 | 32768 | 4096 |
| chat | 64 | 131072 | 8192 |
| translate | 4 | 131072 | 8192 |
| caption | 4 | 196608 | 8192 |
| document | 4 | 32768 | 8192 |

只接受 system/user/assistant 的文字 messages。输入模型、温度、思考开关、最大输出、tools 等额外参数均不会传给上游；服务端按用途构造固定请求。

caption_segments 为 `[{"id":"本句随机UUID","seconds":12.5}]`，单项需大于0且不超过3600秒；同 ID 改时长会拒绝。App 取识别结果的音频范围，无法取得时才用单调识别时间差；不上传录音，不上传对齐元数据。缓存命中、临时苹果翻译和正式苹果翻译不消耗此时长。客户端上报的时长属于自报数据。

文档首次开始使用随机 document_id，先取得令牌再派发段落；重试与续期复用该 ID。重新载入文件会生成新 ID，跨 UTC 日重新申请也计新一次；令牌与设备、UTC日绑定，不绑定文件名或正文。开始后取消仍算已经开始的一份文档。App 保留原段落缓存，缓存命中的正文不会送往中转。

## 预算与价格

默认价（USD／1M tokens）：

```json
{
  "peak": {"hit": 0.006, "miss": 0.3, "output": 1.2},
  "offPeak": {"hit": 0.003, "miss": 0.15, "output": 0.6}
}
```

高峰按官方 UTC 工作日 01:00–04:00、06:00–10:00；周末及已配置的中国公众假日为非高峰。默认假日表为空，不确定的工作日假日会保守按高峰估算；请部署时维护 CHINESE_HOLIDAYS_JSON。跨费率边界取开始／结束两档中较高费率，统计是按配置估算的花费，不是上游账单查询。

金额以整数微美元和 BigInt 计算。转发前在同一个 SQLite 事务中检查设备限额及“已结算＋预占”，预占官方完整 1M context（保守取1048576）和该用途最大输出的最高档费用；输入取命中／未命中两者最高价，不依赖客户端估算 token 数。最终 `usage` 按缓存命中／未命中输入和输出分别结算并释放差额，归属请求准入时的 UTC 日。由于保守预占，余量不足一个最大请求时可能提前暂停。

设置 `stream_options.include_usage=true`。当前官方接口的最后内容块同时携带 usage 和 finish_reason；解析器同样支持独立 usage 块，不改变下发 SSE 字节。客户端断开／取消或120秒超时会取消上游；若 usage 缺失，预占保留到该 UTC 日结束，不把未知成本当零。存储失败时不新发请求；结算失败保留原预占。上游非200且无法证明费用时同样保留预占。查看统计时请同时看 spent_usd 与 reserved_usd。

本预算只覆盖这个服务；官方价格变化后应及时更新配置。它不能约束同一个 DeepSeek 账户的其他消费。平台自己的免费资源上限独立于3美元，可能更早导致服务不可用。

## 接口

原生 App 的设备接口均带 `X-Device-ID: 随机UUID`；POST 为 application/json，不开放浏览器 CORS。不接受重定向上游。

- `POST /v1/chat`：purpose、messages，以及 caption 的 caption_segments 或 document 的 document_token；返回 SSE。
- `POST /v1/document/start`：`{"document_id":"UUID"}`；返回 document_token、expires_at（Unix秒）。
- `GET /v1/quota`：返回 caption_seconds、document_count、global_paused；不含金额或其他设备信息。
- 错误 JSON 为 `{"error":{"code":"..."}}`。bad_request=400，rate_limited/caption_quota/document_quota=429，global_paused=503，upstream_error=502。SSE 已开始后的中断通过流错误／关闭表现，不向正文插入错误文字。

## 只读每日统计

默认没有 ADMIN_SECRET，接口关闭（404）。需要时由您本人设置独立管理口令：

```bash
npx wrangler secret put ADMIN_SECRET
node scripts/admin-stats.mjs https://您的Worker地址.workers.dev
```

脚本交互读取管理口令且不回显，不从环境读取，不放进命令参数或文件；只输出当前 UTC 日总请求数、按配置估算的已结算花费、未结算预占、按错误码的拒绝数。接口是 `GET /v1/admin/stats`，使用独立 Bearer 管理口令，不能用 App 设备 UUID 读取。

关闭管理接口：`npx wrangler secret delete ADMIN_SECRET`。代码只输出 purpose、状态、耗时、输入命中／未命中 token、输出 token 和估算花费；默认关闭持久化 Workers observability，不记录请求／回复、设备ID或 secret。平台可能仍处理访问元数据，按其平台政策处理。

## 日常维护

- 暂停新免费请求：把 wrangler.jsonc 的 GLOBAL_DAILY_USD 改为字符串 `"0"`，再 `npx wrangler deploy`；已在途请求可正常收尾。恢复为 `"3"` 后部署即可。
- 更换 Key：再次运行 `npx wrangler secret put DEEPSEEK_API_KEY`，按提示粘贴新的专用 Key。
- 修改限额／价格：编辑 vars 后部署。TOKEN_PRICES_JSON 和 PURPOSE_LIMITS_JSON 在 vars 中是 JSON **字符串**；不要把任何 secret 放进 vars。
- 存储保留设备／文档／句子ID／预占记录7天、每日汇总30天；不保存正文。后续请求每分钟机会式清理，服务无访问时不会定时删除；UTC日期查询自动复位，无需定时外部任务。

## 免费计划选择与官方资料（2026-11-27核对）

SQLite Durable Objects 可用于免费计划，提供事务一致性；本实现把准入操作集中在一个对象，避免多对象之间预算竞争。免费额度为每日100000次DO请求、13000 GB-s、500万行读取、10万行写入及5GB存储；普通AI请求有准入、结算两次DO调用及多次行写入。Workers另有每日100000请求与10ms CPU等平台限制。较KV约1000次日写入更适合逐请求计数，但不承诺平台免费资源可支撑无限请求；超限不自动升级付费。

- [Durable Objects价格](https://developers.cloudflare.com/durable-objects/platform/pricing/)
- [SQLite事务API](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/)
- [Workers平台限制](https://developers.cloudflare.com/workers/platform/limits/)
- [Request取消信号](https://developers.cloudflare.com/workers/runtime-apis/request/)（兼容日期2026-11-27包含客户端断开信号）
- [Secret配置](https://developers.cloudflare.com/workers/configuration/secrets/)
- [Wrangler命令](https://developers.cloudflare.com/workers/wrangler/commands/)
- [Miniflare本地测试](https://developers.cloudflare.com/workers/testing/miniflare/)
- [DeepSeek模型及价格](https://api-docs.deepseek.com/quick_start/pricing/)
- [DeepSeek流式usage及参数](https://api-docs.deepseek.com/api/create-chat-completion/)

本地测试使用生产流式模块注入假 fetch，验证请求 abort 与 response cancel 均取消上游且仅结算一次；SQLite额度通过本地 workerd真实API验证。Miniflare的Node service-binding桥未能观测跨桥abort，所以不把这些组件结果当成部署后取消链路已经实测；部署后仍需实测取消和预算保留。
