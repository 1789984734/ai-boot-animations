Codex 与 Antigravity 动画二合一版（Apple 芯片）

仅适用于搭载 Apple 芯片（M 系列）的 Mac。主程序需要 macOS 13 或更新版本。请先安装要使用的 Codex 或 Antigravity 桌面应用。

1. 双击 CodexAntigravityBootAnimation.app。设置窗口会自动打开，也可以点菜单栏的动画图标重新打开设置。
2. 选「Codex」或「Antigravity」，通过「选择 MP4…」或「从 Steam 创意工坊导入…」单独设置循环背景，再调整不透明度。选「两者」可一次应用同一个视频。
3. 预览时先打开对应桌面应用，再点「开启循环背景」。打开「启动时保留循环背景」后，下次启动对应桌面应用会自动使用所选背景。
4. 点「清除背景」可移除当前选择。在选好视频前，对应应用会正常显示原窗口。
5. 在 Codex 或 Antigravity 的「循环背景失焦时」中选择「继续播放」「暂停留帧」或「暂停并隐藏浮层」。切回窗口后，浮层会恢复显示，视频从暂停处继续。
6. 点「已下载壁纸…」可浏览缩略图、查看使用中的应用、应用壁纸，或把视频移到废纸篓。选中壁纸时右侧会显示静态大图，点「播放预览」即可播放视频。移除使用中的壁纸会清除对应应用的循环背景。

Steam 导入支持 Wallpaper Engine 的视频壁纸作品链接。首次用已购买 Wallpaper Engine 的 Steam 账号扫码或用账号密码登录。账号、密码和 Steam Guard 验证码都支持 ⌘V。下载组件已随应用打包，Mac 无需安装 Steam 桌面客户端。

默认在 macOS 钥匙串中保存 Steam 会话。勾选「不保存 Steam 登录」后，后续下载将使用临时登录，已有会话保留且不参与下载。取消勾选后可恢复使用或点「清除 Steam 登录」删除它。

下载失败时，导入窗口会提示失败阶段和原因。点「复制诊断信息」只会复制本次导入的记录。本机日志位于 ~/Library/Logs/CodexAntigravityBootAnimation.SteamWorkshop.log，最多 256 KiB。日志不含账号、密码、验证码、令牌、二维码、作品链接或文件路径，不会自动上传。

每次导入最多 16 个匹配文件（MP4 和 project.json），总计不超过 2 GiB，每份 JSON 最多 1 MiB。下载器只允许指定的 Steam HTTPS 来源，拒绝重定向，移除下载文件的执行权限。导入、缩略图和播放仅支持不引用外部资源的独立 MP4。

Steam 下载器随包提供 .NET 10。系统支持范围见微软说明。https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md

更新或从独立版切换

如果正在运行旧的二合一版，请先从菜单栏退出，再替换「应用程序」中的旧版。

首次启动会读取独立版的 Codex 和 Antigravity 设置。为避免重复播放，请先退出旧版 GPTBootAnimation 和 AntigravityBootAnimation，再打开合并版。可在「活动监视器」中找到这两个进程。

首次打开

此包采用临时签名，未经 Apple 公证。如果 macOS 提示无法验证开发者，关闭提示后可在「系统设置 → 隐私与安全性」中选择对应应用的「仍要打开」。Apple 说明见 https://support.apple.com/zh-cn/102445

源码

原始项目由 wynneceles 发布。https://github.com/wynneceles/ai-boot-animations
源码和许可证位于应用的 Contents/Resources。可从仓库或解压后的包内源码运行 zsh combined/build.sh。
