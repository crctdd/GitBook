# GitBook for iOS

**像刷小红书一样，逛GitHub。**

用双列图文卡片和中文导读发现开源项目。先看效果图，遇到感兴趣的项目再读 README、源码和最近的提交。无需登录就能浏览公开仓库、收藏项目和记录私人笔记。

[官网](https://gitbook.liuwa.xyz/) · [使用帮助](https://gitbook.liuwa.xyz/support) · [隐私政策](https://gitbook.liuwa.xyz/privacy) · [安全说明](SECURITY.md) · [MIT 许可证](LICENSE)

![GitBook 的发现、项目详情、热榜、源码和收藏界面](Docs/Preview.png)

## 快速运行

需要 macOS、支持 Swift 6 和 iOS 18 SDK 的 Xcode，以及一台 iOS 18 或更新系统的 iPhone 或模拟器。应用使用 SwiftUI，无第三方运行时依赖。

~~~bash
git clone https://github.com/zhulin025/GitBook.git
cd GitBook
open GitBook.xcodeproj
~~~

选择共享的 GitBook scheme 和一台 iPhone 模拟器，按 ⌘R 运行。默认可使用访客功能。授权、同步关注、管理 Star 和公开回复需要[另行配置](#开发者授权配置)。

在自己的 iPhone 上调试时，请在 Signing & Capabilities 选择开发团队并使用唯一的 Bundle ID。若使用 XcodeGen 重新生成工程，请同步更新 project.yml 里的包标识。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| [Sources/Data](Sources/Data) | GitHub 请求、OAuth、关注同步、本地资料和缓存 |
| [Sources/Views](Sources/Views) | 信息流、热榜、项目、源码、讨论、收藏与账号页面 |
| [Sources/Content](Sources/Content) | 随包精选、榜单快照和图片 |
| [Tests](Tests) 与 [UITests](UITests) | 单元测试、模拟接口、交互回归与截图测试 |
| [Scripts](Scripts) | 构建、可选的本机授权配置以及凭据隔离测试 |

## 操作指南

| 入口 | 主要操作 |
| --- | --- |
| 发现 | 双列浏览 36 篇中文精选，继续下滑会加载 GitHub 仓库。点击爱心记录喜欢，长按可收藏和分享。下拉刷新，重复点首页回到顶部。 |
| 兴趣频道 | 选择 AI、效率、苹果、设计、影音等主题。偏好会前移对应频道，并影响精选排序。 |
| 关注 | 未登录时点击「去授权登录」。登录后查看 GitHub 已关注作者和本机关注的公开项目。点头像进入作者主页，点「全部」按登录名搜索，下拉可同步。 |
| 最新 | 在线查看近 30 天创建、超过 10 Star 的活跃公开项目。滑到底部追加新项目，网络失败时点击底部「重试」。下拉刷新时，原列表保留到新数据到达。 |
| 热榜 | 总榜按总 Star 排序。1、3、7 天按采集到的新增标星事件排序。最新页按更新时间排序。点击统计说明查看口径。 |
| 搜索 | 在中文导读和 GitHub 查询关键词，支持语言筛选、最多 Star、最近更新。可输入仓库名或 GitHub 链接。 |
| 底部加号 | 粘贴仓库链接或输入 owner/repo，收藏后进入详情。已收藏的项目不会重复添加。 |
| 项目详情 | 左右切换预览，点开后双击或双指缩放、拖动查看。查看语言、许可证、更新时间和标签，进入作者页，使用系统分享。 |
| 浏览源码与动态 | 读取默认分支的目录和文件，按文件名筛选当前目录。支持代码换行、字号、文本选择、图片预览、README 阅读和原文切换、近期提交跳转。 |
| 私人笔记 | 每个仓库一条可编辑笔记，在详情页添加、修改或删除，在「我的」集中回看。 |
| 讨论 | 详情列出近期更新的开放 Issues，排除合并请求。点击一条议题查看评论和回复。提交前会要求确认目标和身份。 |
| 收藏夹 | 分别管理本机收藏、喜欢以及已连接账号的 GitHub Stars。 |
| 我的 | 查看浏览记录、关注和笔记，管理账号、兴趣、深浅色外观和历史记录。 |

## 数据与账号

- 中文精选随包提供。打开详情优先复用已加载的仓库信息，下拉刷新可重新校验。普通搜索结果保留原简介，详情可调用 iOS 系统翻译。可用语言和离线语言包取决于设备。部分项目不含截图，改用项目卡片或 GitHub 预览图。
- 总榜随包附带前 16 个仓库的采集快照。分时热榜使用 [ClickHouse 公开 GitHub 事件库](https://clickhouse.com/demos/explore-github-with-clickhouse-powered-real-time-analytics) 的 WatchEvent。以数据集最新事件时间为截止点，回溯 24、72、168 小时。库可能漏采或有延迟，事件数未扣除取消标星。榜单标注 UTC 截止时间。查询只包含固定统计语句和天数。
- 从「关注 → 去授权登录」或「我的 → 连接 GitHub」进入，默认点「使用 GitHub 登录」。已经连接过的设备可点「重新授权 GitHub」。通过系统网页核对应用和账号，确认后自动返回。GitHub 可能要求登录或二次验证。无需手填 GitBook 短码。
- 如需备用方式，展开「设备授权」，点击「获取一次性授权码」。页面会显示短码和倒计时。点「复制并打开 GitHub」才会复制到本机剪贴板并打开 iOS 系统登录窗口。按提示登录，在 [GitHub 设备验证页](https://github.com/login/device) 粘贴短码，核对自己配置的应用与开发者后确认。请勿将短码发给他人。
- 设备授权确认后，GitBook 按 GitHub 要求的时间间隔检查授权。拿到授权结果时系统窗口自动关闭，账号验证成功后回到原页面。手动关窗不会取消授权，回到前台会继续检查。临时网络中断会在短码有效期内自动重试。若已授权但读取账号多次失败，请点「重试读取账号」，无需重填短码。
- 显式取消、离开账号页或系统终止进程都会丢弃未完成的登录进度。GitHub 拒绝授权或短码过期时需重新获取短码。完成登录后才保存已验证的凭据。
- 应用通过 [GitHub OAuth 网页或设备授权](https://docs.github.com/zh/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps) 获取凭据。管理 Star 和公开回复使用 [public_repo 权限](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/scopes-for-oauth-apps)，该权限还允许其他公开仓库写入。未申请私有仓库访问权限。使用 offline_access 申请可自动续期的凭据。组织策略和账号权限仍可能限制操作。
- GitBook 先向 api.github.com/user 验证身份，再把凭据存入仅本机解锁时可访问的钥匙串。应用升级时可继续读取 1.0 的已存登录信息。断开连接只清除本机凭据，若需撤销已授予的权限，请到 [GitHub 授权管理](https://github.com/settings/applications)。不要将个人访问令牌或应用密钥写入源码。
- 登录后使用 [GitHub 的关注列表接口](https://docs.github.com/en/rest/users/followers#list-the-people-the-authenticated-user-follows) 分页读取你主动关注的作者。所有页成功后才替换缓存，退出或更换账号时会清除上一个账号的列表。作者列表合并本机关注，按 GitHub 登录名去重并标明来源。应用不会更改你在 GitHub 的关注关系。已在 GitHub 关注的作者可点「GitHub 已关注」前往官方页面管理。
- 关注页按每组最多 20 个作者查询近期更新的公开仓库，展示各组最近更新的最多 24 个项目。滚动加载下一组，点作者头像可继续查看该作者的其他项目。网络故障时保留旧数据并提供重试。
- Star 操作会变更 GitHub 账号，公开回复会写入所选 Issue。应用无独立的评论服务器。请避免把无关评论发给开源维护者。本地喜欢、关注、笔记、收藏和历史不会提交给 GitHub。
- 本地资料以原子写入和 iOS 完整文件保护保存。支持保留最近 200 条浏览记录、8 条搜索记录。卸载会清除应用沙盒中的本地资料。关闭历史记录后停止新增，可单独清空已有记录。
- 公开 API 可能限流，失败时显示重试入口。大于 400 KB 的文本、大于 8 MB 的图片以及不支持的二进制文件可跳转 GitHub 查看。超长文本在 20 万字符截断。README 翻译使用前 8000 个字符。

## 开发者授权配置

公开仓库不包含官方应用的 Client ID、Client Secret、令牌或签名文件。访客模式不需要额外配置。开发者可以在 [GitHub Developer Settings](https://github.com/settings/developers) 注册自己的 OAuth App。

1. 配置回调地址为 `app.starleaf.explore://oauth/callback`，启用 Device Flow。独立发布时请使用自己的回调 scheme，并同步修改 [GitHubOAuth.swift](Sources/Data/GitHubOAuth.swift) 及 [GitHubLoginWindow.swift](Sources/Views/GitHubLoginWindow.swift) 中的值。
2. 在项目根目录创建 `.work/oauth-client-id`，只写入你自己的 **Client ID**，不带引号。这个文件已被 Git 忽略。
3. 重新构建，在「我的 → 连接 GitHub → 设备授权」使用设备短码。模拟器始终不打包网页授权密钥。
4. 如需在真机验证网页登录，可运行 `bash Scripts/prepare-login.sh import`，在本机安全输入框中录入你自己的 **Client Secret**。运行 `bash Scripts/prepare-login.sh status` 只显示配置状态。独立构建也可以通过 `GITBOOK_OAUTH_SECRET_FILE` 指向仓库以外的受保护文件。不要把密钥本身写入这个设置。

网页授权通过系统认证窗口和 PKCE S256 校验回调。每次会话生成独立的 state 和 verifier。当前真机 Release 构建要求配置网页授权。真机包中注入的客户端配置可被提取，请在对外分发前阅读[安全说明](SECURITY.md)。登录后的用户访问凭据单独保存在 iPhone 钥匙串中。

## 缓存和额度

在「我的 → 账号与数据 → 缓存管理」查看当前磁盘占用、缓存命中、合并请求和 GitHub 最近报告的额度。数据缓存上限 50 MB，图片 200 MB。未过期的相同读取复用结果，过期后按接口能力用 ETag 或 Last-Modified 校验。缓存按授权会话、路径、查询、分页、表示形式和文件版本隔离。校验登录和公开写操作不复用缓存。清理不会移除本机收藏、笔记、喜欢和登录状态，已经显示的页面仍可继续阅读。

| 内容 | 首次读取后默认有效期 |
| --- | --- |
| 最新、频道、发现推荐、搜索 | 3、15、30、10 分钟 |
| 总榜、1 天、3 天和 7 天涨星 | 2 小时、15 分钟、30 分钟 |
| 关注名单、分组动态、作者、仓库详情 | 1 小时、5 分钟、30 分钟、30 分钟 |
| README 与源码、提交、Star、讨论 | 6 小时、5 分钟、10 分钟、2 分钟 |
| 图片与头像 | 7 天 |

自动刷新保留已读列表，检测到新项目时可点提示更新。手动下拉会跳过有效期并保留条件校验。超时、限额和服务器错误可回退至已有内容。账号切换清除接口缓存，图片缓存只用于无认证请求。限额按 search 和 core 分开计算，余量紧张时限制热榜补充请求。统计仅在本机内存记录，App 重启后归零。

## 开发验证

工程文件已生成。新增源码或修改工程配置后，可使用 XcodeGen 重新生成。

~~~bash
xcodegen generate
xcodebuild -project GitBook.xcodeproj -scheme GitBook -destination 'generic/platform=iOS Simulator' build
xcodebuild -project GitBook.xcodeproj -scheme GitBook -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO build
~~~

测试可从 Xcode 的 Test 导航器运行。也可以在终端使用如下命令，替换成已安装的模拟器机型。

~~~bash
TEST_RUNNER_GITBOOK_NETWORK_TESTS=1 xcodebuild test -project GitBook.xcodeproj -scheme GitBook -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5' -parallel-testing-enabled NO
~~~

默认跳过实时只读接口测试。网络测试只访问公开数据。Star 与评论写入测试使用本地 URLProtocol 拦截，不会操作真实账号。UI 测试使用单独的临时资料文件。分页和授权测试使用 Debug 且可控的模拟响应，不会写入 GitHub 或把测试短码复制到系统剪贴板。

[素材与采集来源](Docs/Sources.md) · [封面与图标生成提示词](Docs/Artwork.json)

## 贡献与许可

欢迎通过 [Issues](https://github.com/zhulin025/GitBook/issues) 提交使用反馈。提交代码前请运行相关测试和 `bash Scripts/test-oauth-config.sh`。更新 project.yml 后请重新生成共享工程。

本项目的原创程序代码按 [MIT License](LICENSE) 开源，版权归 Lin Zhu 所有。第三方仓库内容、截图、头像、标识与商标归各自权利人所有，适用其各自的许可或使用条件。项目图标、品牌、插画和第三方素材不包含在源码的 MIT 授权中。详见[素材与采集来源](Docs/Sources.md)。

GitBook 由 [zhulin025](https://github.com/zhulin025) 独立开发，与 GitHub 及同名文档服务无官方关联。官网代码在 [Gitbook-release](https://github.com/zhulin025/Gitbook-release) 单独维护。
