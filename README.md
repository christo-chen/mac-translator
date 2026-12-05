# Mac Translator

Swift 原生 macOS 菜单栏查词和翻译工具，支持离线词典、AI 翻译及同传字幕。

## 中文

### 功能与系统要求

- 菜单栏查词、词条详情、中英互查、词形、短语与同义词。
- 划词翻译、截图翻译、长文和文档翻译。
- 电脑声音／麦克风同传字幕：苹果设备端翻译，可选 DeepSeek 精修。
- 单词本、查询历史与导出。

需要 **macOS 26 或更新版本、Apple 芯片（M 系列）**。App 使用 SwiftUI + AppKit，无第三方运行时库，不使用 WebView。

### 安装

1. 从 [GitHub Releases](https://github.com/christo-chen/mac-translator/releases) 下载 ZIP 和对应的 `.sha256` 文件。将两者放在同一目录，运行 `shasum -a 256 -c MacTranslator-0.2.0.zip.sha256` 校验。
2. 解压，把 `MacTranslator.app` 拖入“应用程序”。
3. 本 App **未经苹果公证**。首次打开被拦截时，先尝试打开一次，再到“系统设置 → 隐私与安全性”点击“仍要打开”。参见 [Apple 的说明](https://support.apple.com/en-us/102445)。
4. 若提示“已损坏”，先重新下载并核对校验和；仅在确认来自本项目且文件未被改动时，可在终端执行后重新打开：

```bash
xattr -dr com.apple.quarantine "/Applications/MacTranslator.app"
```

### 权限与词典

- **辅助功能**：划词与系统牛津词典启用引导。
- **屏幕录制**：截图，以及同传采集电脑声音。
- **麦克风／语音识别**：对应的同传音源与设备端识别。

需要时 App 会提供申请权限的入口。同传可能需要先下载苹果语音模型和翻译语言包；录音不保存、不上传。

牛津词典来自本机 macOS“词典”App，可免费启用并下载一次；本 App 内有引导，勾选和下载由您操作。未启用或未下载时，仍可使用随 App 构建的 ECDICT、Open English WordNet 和 CC-CEDICT。仓库和发布包不包含牛津词典数据或原文导出，测试使用人工编写的合成示例。

### AI 与隐私

两种版本的数据处理、保留期限和联系方式见[隐私政策](PRIVACY.md)。

自动检查更新会访问 GitHub 公开接口，可在设置中关闭。

发布版本未填自己的 API Key 时，AI 相关文字经开发者的中转服务发送给 DeepSeek；中转不记录请求或回复内容。免费服务按 UTC 日计量：同传精修每天 60 分钟、文档每天 10 份；每设备每分钟最多 50 次请求，开发者全局日预算耗尽后暂停，次日恢复。保守预算预占可能提前暂停，同传精修额度耗尽后自动用苹果翻译。

填写自己的 DeepSeek Key 后，文字直接发送给 DeepSeek，绕过共享服务及其限制；正式 App 把个人 Key 存在系统钥匙串。离线词典查询不联网。免费服务保存随机设备／会话标识及额度元数据，保留窗口 7 天，日汇总 30 天，随后续请求清理；不关联个人资料。AI 译文可能出错，请自行核对。

### 从源码构建

需要 **Xcode 27**（含 macOS SDK）、Command Line Tools 和 Python 3；词库构建只用 Python 标准库。选择 Xcode 的开发工具后，在仓库根目录运行：

```bash
unset DEEPSEEK_API_KEY
bash App/scripts/prepare.sh
bash App/scripts/build.sh
```

`prepare` 自动下载词库并生成 SQLite 和图标，成功才替换旧资源，不依赖实验目录。后续构建复用缓存；也可通过 `ECDICT_CSV` 指定已有 CSV。产物在 `App/build/DerivedData/Build/Products/Release/MacTranslator.app`。

默认使用本机 ad-hoc 签名，无需账号。若希望使用固定开发签名，**不需要付费开发者计划**：在 Xcode → Settings → Accounts 添加自己的 Apple ID，选择 Personal Team → Manage Certificates 创建 Apple Development 证书，然后由您运行：

```bash
bash App/scripts/setup-signing.sh
bash App/scripts/build.sh
```

脚本只更新被忽略的 `App/Config/Local.xcconfig`，保留其他设置，不输出团队标识。开发签名不等于苹果公证。

源码构建的中转地址默认空，无自己的 Key 时会提示缺 Key。可按 [中转服务说明](server/proxy/README.md) 自行部署并设置公开的 `AI_PROXY_BASE_URL`。不要把任何服务 Key 写入 App 或配置。

### 打包与公开导出

版本号和构建号集中在 `App/Config/Base.xcconfig`。本地打包：

```bash
bash App/scripts/package-release.sh
```

输出 `App/build/release/MacTranslator-0.2.0.zip` 及 `.zip.sha256`，同时检查 Release 测试入口、架构、最低系统与签名，不上传或公证。

从私有开发仓库导出公开源码前，先提交准备导出的变更，再运行：

```bash
bash scripts/export-public.sh
```

默认输出 `~/Desktop/mac-translator-public`，新建 main 分支和全新历史；以后同步只提交实际变化。开发记录、实验、机器配置、词库和构建产物排除；安全扫描失败、源文件未提交或目标有本地改动时停止，不推送、不设置远程。

公开提交姓名、邮箱可通过 `--author-name`、`--author-email` 指定，增量提交信息用 `--message`（首次固定为初始发布信息），输出目录用 `--output`。默认邮箱为 `christo-chen@users.noreply.github.com`。请在 **GitHub Settings → Emails** 查到自己的专属 noreply 地址，新账号通常为 `ID+USERNAME@users.noreply.github.com`，通过参数替换；仅影响该次提交，不修改 Git 配置。参见 [GitHub 邮箱说明](https://docs.github.com/en/account-and-profile/reference/email-addresses-reference)。

```bash
bash scripts/export-public.sh --author-email 'YOUR_ID+christo-chen@users.noreply.github.com'
```

先把 `YOUR_ID` 替换成 GitHub 页面显示的真实数字前缀；姓名需要变化时再加 `--author-name 'Your public name'`。

### 截图

待补：菜单栏查词、文档翻译、同传字幕的浅色／深色截图。只使用无个人信息的合成内容。

### 许可证

软件采用 [MIT](LICENSE)。词库及第三方服务见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)，词库数据适用各自许可。

## English

Mac Translator is a native macOS menu bar dictionary and translation app. It includes word details, English–Chinese lookup, selection and screenshot translation, long text and document translation, live captions, a vocabulary book and history.

**Requires macOS 26 or later and Apple Silicon (M series).** Built with SwiftUI and AppKit, without a WebView or third-party app runtime libraries.

### Install and permissions

Download the ZIP and checksum from [Releases](https://github.com/christo-chen/mac-translator/releases). Verify with `shasum -a 256 -c MacTranslator-0.2.0.zip.sha256`, unzip and drag the app into Applications.

The app is **not notarized by Apple**. After an initial blocked launch, use System Settings → Privacy & Security → Open Anyway. See [Apple's guidance](https://support.apple.com/en-us/102445). If macOS reports damage, download again and verify the checksum first. Only for a trusted, intact download, the command above removes this app's quarantine attribute.

Accessibility is used for selection translation and dictionary setup guidance; Screen Recording for screenshots and computer audio; Microphone and Speech Recognition for captions. Apple speech and translation assets may need a separate download. Audio stays on the device and is not recorded.

Enable the system Oxford dictionaries once in Apple's Dictionary app; the app includes guidance. ECDICT, Open English WordNet and CC-CEDICT provide offline alternatives. Oxford dictionary data and original exports are absent from this repository and release bundle; tests use authored synthetic examples.

### AI and privacy

For data handling, retention and contact information for both editions, see the [privacy policy](PRIVACY.md).

Automatic update checks contact the public GitHub API and can be turned off in Settings.

Without a personal key, release builds send AI text through the developer's proxy to DeepSeek. The proxy does not log request or response content. The free allowance includes 60 caption-refinement minutes and 10 document sessions per UTC day, with 50 requests per device per minute and a shared daily developer budget. Reservations may pause service early; caption quota exhaustion falls back to Apple translation. Random identifiers and quota metadata have a seven-day retention window, daily summaries thirty days, cleaned on later requests.

With your own DeepSeek key, requests go directly to DeepSeek and bypass shared limits. Release builds store the key in Keychain. Offline dictionary queries do not use the network. Check AI output for errors.

### Build and distribute

Use **Xcode 27**, Command Line Tools and Python 3. Run `bash App/scripts/prepare.sh`, then `bash App/scripts/build.sh` at the repository root. Dictionary sources download automatically and become local SQLite resources. Build products are under `App/build/DerivedData/Build/Products/Release/`.

The default ad-hoc signature needs no account. A free Apple ID's Personal Team can create an Apple Development certificate in Xcode Settings → Accounts → Manage Certificates; then run `bash App/scripts/setup-signing.sh` and rebuild. Local signing configuration is ignored by Git. Development signing is not notarization.

Source builds have no proxy URL by default. Supply a personal key, or deploy an optional [proxy](server/proxy/README.md) and configure its public address. Never embed a service key in the app.

Set the version and build number in `App/Config/Base.xcconfig`. Run `bash App/scripts/package-release.sh` to produce the ZIP and SHA-256 file under `App/build/release/`.

The private development repository can export committed source with `bash scripts/export-public.sh`. It creates a separate public history and performs exclusion and safety checks, without publishing. Options are `--output`, `--message`, `--author-name` and `--author-email`. The default author is the project copyright holder, using `christo-chen@users.noreply.github.com`; replace the email with your ID-prefixed noreply address from **GitHub Settings → Emails**. Identity overrides apply only to that commit, leaving Git configuration intact.

Screenshots: placeholders for menu lookup, document translation and captions in light and dark mode; no personal content.

Software: [MIT](LICENSE). Dictionary licences and service acknowledgements: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
