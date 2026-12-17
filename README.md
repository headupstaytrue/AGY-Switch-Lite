# AGY Switch Lite

在 macOS 菜单栏查看 Antigravity 的剩余额度、订阅等级和本机 Token 用量。可为账号添加备注，并通过官方 CLI 发起账号切换。本项目由社区独立维护，与 Google 无隶属关系。

**切换前请保存工作。** 确认切换后，程序会先退出当前 Antigravity 账号，再打开浏览器，由你选择 Google 账号。取消登录不会自动恢复原会话。应用按 CLI 返回的实际账号显示结果，桌面端可能需要重启才能同步。

<p align="center">
  <img src="gauges.png" width="300" alt="菜单栏图标在深浅背景下的不同额度状态"><br>
  <img src="preview.png" width="390" alt="账号面板，显示每周和五小时额度、订阅与 Token 统计">
</p>

预览图使用模拟账号、位置和用量数据。

## 使用范围与免责声明

AGY Switch Lite 仅用于辅助管理你本人拥有或获授权使用的 Antigravity 账号。除账号切换、备注、额度与用量查看等配套功能外，本项目不提供其他服务，不代理或转发模型请求，也不会增加额度、解锁付费功能或改变订阅权益。

**严禁利用本软件、基于本软件开发的工具或修改版本，违反 Google 对相关服务的使用要求。** 不得通过轮换账号规避配额或频率限制，不得绕过访问控制、滥用订阅权益或未经授权使用他人账号。请遵守适用于你的 [Google 服务条款](https://policies.google.com/terms?hl=zh-CN)、[Antigravity 附加服务条款](https://antigravity.google/terms/)及所在组织的规定。源码的 MIT 许可不授予任何 Google 服务访问权。

本软件按现状提供。额度恢复时间和用量归属为估算，实际权益及账号状态以 Google 官方信息为准。项目维护者无法保证账号不受限制。在适用法律允许的范围内，因违规使用或自行修改软件产生的账号限制、服务中断或数据损失等后果，由使用者自行承担。

## 0.6.5 额度刷新修复

每次查询都会重新读取 macOS 已启用的 HTTPS 或 SOCKS 代理设置。使用透明网关且系统代理关闭时，查询沿用默认网络，无需在 Mac 上另外启动 Clash。应用不会修改系统或路由器设置。

遇到连接中断或超时，应用会重试一次。仍然失败时，面板会提示网络异常并保留历史记录，菜单栏暂停显示未经核实的额度。启用自动刷新且 Antigravity 正在运行时，应用会提前重试。也可以在网络恢复后点击刷新。登录和退出操作不会自动重试。

## 从源码运行

需要 Apple 芯片、macOS 14 或更高版本，以及带有 Swift 编译器的 Xcode Command Line Tools。请单独安装 [Antigravity 官方 CLI](https://antigravity.google/download/)。构建和模拟测试无需登录，也不需要安装 CLI。

在源码目录执行以下命令。

```sh
bash build.sh test
bash build.sh
open "build/AGY Switch Lite.app"
```

测试使用模拟账号，预览图保存在 build 目录。构建脚本仅做本地临时签名，不安装到“应用程序”，不会覆盖已有应用。再次构建前请先移走 build 中的旧应用。运行时从 ~/.local/bin、/opt/homebrew/bin 和 /usr/local/bin 查找 agy 或 antigravity，并校验签名。CLI 签名或输出格式改变时，部分功能可能不可用。

## 如何读数

- 左弧表示每周额度，右弧表示 5 小时额度。默认显示 Gemini，可在菜单中切换到 Claude/GPT。底部短弧始终显示 Claude/GPT 两种额度中较低的一项。
- 剩余量低于 20% 显示红色，20% 至不足 50% 显示橙色，达到 50% 显示绿色。灰色表示数据缺失。重置时间过后，蓝色虚线表示预计恢复至 100%。实际余额以重新查询为准。
- 只查询当前账号，其他账号显示上次记录。悬停额度行可以查看北京时间。30 秒内重新打开面板会复用当前账号的近期读数，可手动刷新。AGY 桌面端运行时默认约每 5 分钟更新额度，可在菜单中关闭。
- Token 数量按北京时间统计。输入与输出相加，缓存读取单列。账号归属按本机登录时段估算，外部切换或并行会话可能造成偏差。未匹配的记录显示为“未归属”。

## 数据与权限

| 功能 | 数据流向 |
| --- | --- |
| 登录、订阅与额度 | 由官方 CLI 处理身份验证和服务请求。订阅查询用临时 statusLine 命令提取邮箱和套餐名。临时文件位于权限为 0700 的目录，正常返回时清理。 |
| 本机记录 | UserDefaults 保存完整邮箱、备注、订阅、额度、时间及用邮箱哈希标记的登录时段。界面遮挡邮箱，磁盘记录未做应用层加密。移除非当前账号同时移除其时段关联。 |
| Token 统计 | 读取 ~/.gemini 下面 antigravity 和 antigravity-cli 的 brain 目录中的 transcript.jsonl 或 transcript_full.jsonl。读取的文件可能包含对话，统计模块只提取时间和计数，缓存在内存中，不上传日志，也不删除原文件。 |
| IP 位置，默认关闭 | 开启后向 https://ipinfo.io/json 发起查询。服务方会看到出口 IP，应用不附带账号信息。网络分流时结果可能与 AGY 的出口不同。 |
| Chrome 自动关页，默认关闭 | 开启后通过 lsof 识别登录进程的监听端口，登录成功约 3 秒后用 AppleScript 查找唯一匹配的本地回调标签页。需要 Chrome 自动化权限。匹配依据包括端口、路径和参数名，程序不验证 OAuth state 的值。 |

应用不内置 CLI 或反向代理，不保存登录密码和 OAuth 令牌。CLI 的凭据管理、网络行为和服务规则由提供方决定。使用前请确认账号及组织允许相应操作。

报告问题时请使用模拟数据，勿上传真实账号截图、登录回调地址、偏好设置或对话日志。

## 致谢

感谢以下项目的作者和贡献者，他们的作品给了 AGY Switch Lite 很多灵感。

- [lbjlaq / Antigravity Manager](https://github.com/lbjlaq/Antigravity-Manager) 让我开始思考，怎样把多账号管理和额度查看做成一个轻量的本机工具。
- [missuo / agyx](https://github.com/missuo/agyx) 启发了菜单栏弹窗的布局，以及用账号卡片并排展示额度和恢复时间的方式。
- [lingyired / Status Trio](https://github.com/lingyired/status-trio) 启发了三段圆弧的设计，让一个菜单栏图标就能显示三项额度。

也感谢 [OpenAI Codex](https://openai.com/codex/) 陪我从第一版原型一路做到开源，参与了 Swift 开发、界面调整、测试和性能排查，还帮我找到了让 CPU 占用接近 100% 的图标重绘问题。

## 许可证

本仓库源码采用 [MIT 许可证](LICENSE)。许可范围不包括单独安装的官方 CLI 或第三方商标。
