# Mac Translator 隐私政策 / Privacy policy

## 中文

**本机数据。** 查询历史、单词本、翻译缓存和设置保存在 Mac 上。个人 DeepSeek API Key 保存在系统钥匙串。App 不同步这些数据库。你可以在设置中关闭历史记录、清空历史和缓存、删除个人 Key，也可以自行导出单词本、文档译文或字幕文本。

**离线功能。** 开源词库查词、截图文字识别、语音识别和苹果翻译在设备上完成。系统可能需要下载语言资源。App 不保存或上传截图图片和音频。选择 AI 翻译或精修时，识别出的文字按下述方式处理。

**AI 请求。** 发出的内容取决于你使用的功能，包括查询的词句、长文、文档段落、对话中已完成的问答上下文，或同传识别的句子与参考人名。提示词也可能包含用于解释的离线词语、例句或相邻字幕。App 不附上查询历史库或单词本。使用个人 Key 时，文字和用于认证的 Key 直接发送给 DeepSeek。

**开发者提供的免费额度。** 未填个人 Key 且配置了免费服务时，开发者在 Cloudflare Workers 上运行的中转接收文字、转交 DeepSeek，并将回复返回给 App。额度查询只请求余额，不需要翻译正文。中转收到随机设备标识，App Store 版还发送 App 版本。文档及同传计量使用随机会话或段落标识、令牌、时长。设备标识不作为 DeepSeek 提示内容。

中转代码不记录请求或回复正文。设备日用量、文档令牌、字幕段标识和预算预占使用 7 天清理窗口，日汇总与拒绝计数使用 30 天窗口。按分钟的限流计数清除早于当前分钟减 2 的记录。清理由后续请求触发，按 UTC 日期或分钟比较。运行日志包括功能、状态、处理时长、token 数与费用。Cloudflare 和 DeepSeek 对各自服务的数据处理见其政策。[Cloudflare](https://www.cloudflare.com/privacypolicy/) · [DeepSeek](https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html)

**版本与选择。** App Store 版在首次需要 AI 或查询免费额度时询问同意，设置 → 隐私可查看说明或撤回。撤回影响后续请求。GitHub 版的检查更新会访问 GitHub 的公开 Releases 接口，自动检查可在设置中关闭。App Store 版没有这项检查。

有隐私问题，请通过项目的公开 Issues 联系开发者。[GitHub Issues](https://github.com/christo-chen/mac-translator/issues)

## English

**On your Mac.** Lookup history, vocabulary, translation cache and preferences are stored locally. Your personal DeepSeek API key is stored in the system Keychain. The app does not sync these databases. Settings lets you disable history, clear history and cache, or delete your key. You can export vocabulary, translated documents or caption text yourself.

**On-device processing.** Offline dictionary lookup, screenshot text recognition, speech recognition and Apple translation run locally. macOS may download language assets. The app neither saves nor uploads screenshot images or audio. Recognized text can be sent when you use AI translation or refinement.

**AI requests.** Depending on the feature, requests include the words, sentences, longer text or document paragraphs you ask AI to process, completed turns from the current chat, or transcript text and reference names. Prompts can include relevant offline words, examples or surrounding captions. The app does not attach your lookup history database or vocabulary book. With a personal key, text and the authentication key go directly to DeepSeek.

**Developer-funded service.** When configured and used without a personal key, the developer’s Cloudflare Worker receives text, forwards it to DeepSeek and returns the response. A quota check requests the remaining allowance without translation text. The proxy receives a random device identifier and, in the App Store edition, the app version. Document and caption metering also uses random session or segment IDs, tokens and durations. The device identifier is not part of the prompt sent to DeepSeek.

The proxy code does not log request or response content. It applies a seven-day cleanup window to device usage, document tokens, caption segments and budget reservations, and a thirty-day window to daily totals and rejection counts. Per-minute rate counters older than the current minute minus two are deleted. Later requests trigger cleanup using UTC dates or minutes. Operational logs contain feature, status, elapsed time, token counts and cost. The providers explain their own data handling in their policies. [Cloudflare](https://www.cloudflare.com/privacypolicy/) · [DeepSeek](https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html)

**Editions and choices.** The App Store edition asks for consent when an AI request or free-quota check first needs it. Open Settings → Privacy to review or withdraw consent for future requests. The GitHub edition checks the public GitHub Releases endpoint for updates. Automatic checks can be disabled in Settings. The App Store edition does not perform this check.

Contact the developer through the project’s public issue tracker. [GitHub Issues](https://github.com/christo-chen/mac-translator/issues)
