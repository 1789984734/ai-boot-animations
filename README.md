# Codex 与 Antigravity 动态背景

一个 macOS 菜单栏应用，为 Codex 和 Antigravity 桌面窗口播放半透明、静音的循环视频。背景跟随窗口移动，点击仍然落在原应用上。你可以为两个应用分别选壁纸，也可以让它们共用同一个视频。

## 下载与安装

**[下载最新 macOS 二合一版（Apple 芯片，ZIP）](https://github.com/1789984734/ai-boot-animations/releases/latest/download/Codex-Antigravity-Unified-macOS.zip)** · [查看版本说明](https://github.com/1789984734/ai-boot-animations/releases/latest)

二合一版现仅面向搭载 **Apple 芯片（M 系列）** 的 Mac 构建。主程序需要 **macOS 13 或更新版本**。请先安装你要使用的 Codex 或 Antigravity 桌面应用。

1. 解压 ZIP，将 `CodexAntigravityBootAnimation.app` 拖入「应用程序」并打开。
2. 设置窗口会自动出现，也可以从菜单栏的动画图标打开「设置…」。窗口底部显示当前版本号。
3. 升级时，先从菜单栏退出旧版，再替换「应用程序」中的应用。设置和已下载壁纸保存在 `~/Library/Application Support/CodexAntigravityBootAnimation/`，新版会继续读取这些数据。

应用采用临时签名，未经 Apple 公证。确认来源后，如果 macOS 提示无法验证开发者，请关闭提示，再到「系统设置 → 隐私与安全性」选择「仍要打开」。[首次打开与旧版迁移说明](combined/README.txt)

<details>
<summary>Apple 芯片版的 ZIP 里包含什么？</summary>

Apple 芯片版的 ZIP 约 10 MB，包含 arm64 主程序、同架构的 Steam 下载器、源码和许可证。下载器自带经过部分裁剪的 .NET 10 运行时，保留完整的 SteamKit2 和 protobuf-net 库，无需另装 .NET 或 Steam 桌面客户端。包里没有内置视频。

</details>

## 设置循环背景

1. 在设置顶部选「Codex」或「Antigravity」，单独为一个应用选视频。选「两者」可以一次给两个应用设置同一个视频。
2. 点「选择 MP4…」使用本地视频，或点「从 Steam 创意工坊导入…」下载 Wallpaper Engine 的视频壁纸。
3. 选好视频后，打开对应的桌面应用，再点「开启循环背景」。勾选「启动时保留循环背景」后，只要动画工具正在运行，下次启动对应的桌面应用就会自动播放背景。
4. 点「关闭动画」停止当前播放，点「清除背景」取消所选视频。

在单个应用的设置里，可以分别调整背景不透明度，并选择失焦时「继续播放」「暂停留帧」或「暂停并隐藏浮层」。切回窗口时，暂停的背景会从原位置继续，隐藏的浮层会恢复。可见的背景随 macOS 桌面切换一起移动，文件选择框会显示在背景上方。

本地 MP4 通过原文件路径播放。如果移动了文件，请重新选择。

### 壁纸叠化切换

循环背景播放时，可以直接选择另一个本地 MP4、导入新作品，或从「已下载壁纸」换一张壁纸。原画面会保留到新视频的首帧就绪，随后在 **0.5 秒** 内平滑过渡到新画面。新视频未通过检查或加载失败时，原壁纸会继续播放。

叠化只在更换壁纸时触发，同一段视频循环到开头时不会叠化。切换期间，Codex 和 Antigravity 各自的失焦设置仍然生效。

## 从 Steam 创意工坊导入

粘贴 Wallpaper Engine 的作品链接，点「导入并设为背景」。首次下载时，用已购买 Wallpaper Engine 的 Steam 账号扫码或输入账号密码登录，按提示完成 Steam Guard 验证。Mac 上无需安装 Steam 桌面客户端。

请选择类型为「视频」（Video）且包含独立 MP4 的作品。网页、场景和应用程序壁纸无法导入。下载器的系统兼容性请参阅 [.NET 10 系统要求](https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md)。

### Steam 登录与隐私

- 默认将 Steam 会话保存在 macOS 钥匙串。会话有效时，下次粘贴链接即可一键导入。
- 勾选「不保存 Steam 登录」后，应用会记住这个选择。每次下载时临时登录，跳过已有会话，也不保存新会话。
- 取消勾选后可恢复使用原会话。要删除已保存的会话，请先取消勾选，再点「清除 Steam 登录」。

### 下载失败时

导入窗口会显示失败阶段和原因，例如登录验证超时、获取清单时被拒绝或写入文件失败。若有 HTTP 或 Steam 错误码，提示中也会显示。读取本地会话失败时，已保存的登录会保留。

点「复制诊断信息」可以只复制本次导入的记录。应用在本机的 `~/Library/Logs/CodexAntigravityBootAnimation.SteamWorkshop.log` 中记录时间、耗时、登录方式、阶段和结果，文件达到 256 KiB 后重新开始记录。诊断中不含账号、密码、验证码、令牌、二维码、作品链接或文件路径，也不会自动上传。

### 下载与播放的安全检查

| 检查项 | 应用如何处理 |
| --- | --- |
| 作品与来源 | 核对 Wallpaper Engine 的应用 ID（`431960`）和作品类型。只从允许的 Steam HTTPS 地址下载文件，拒绝重定向。 |
| 下载范围 | 每次只下载 MP4 和 `project.json`，最多 **16 个文件**，合计不超过 **2 GiB**，每份 JSON 最多 **1 MiB**。 |
| 文件与权限 | 拒绝指向下载目录之外的路径、符号链接和有多个硬链接的文件。移除下载文件的执行权限，最终只把选中的 MP4 存入壁纸库。 |
| 视频格式 | 检查 MP4 容器结构和视频轨，拒绝仅修改扩展名的非视频文件，以及引用其他本地文件或网络资源的视频。 |

本地导入和创意工坊下载都会检查视频格式。生成缩略图和静态大图、播放预览或循环背景时也会检查。检查不会修改你选择的本地原文件。

### 管理已下载壁纸

点「已下载壁纸…」查看从创意工坊下载的 MP4。列表显示缩略图和正在使用该壁纸的应用，选中壁纸后右侧显示静态大图，点「播放预览」才会播放视频。

可以把壁纸应用到 Codex、Antigravity 或两者，也可以移到废纸篓。移除正在使用的壁纸时，对应应用的循环背景也会清除。

## GitHub Actions 构建与发布

本项目只在 GitHub Actions 上构建（`macos-15` Apple 芯片运行器），本地不需要安装 .NET SDK，也不运行构建脚本。所有构建产物均不含内置视频。

- **推送到 `main`**：自动触发构建，在该次运行的 Actions **Artifacts** 中提供 `Codex-Antigravity-Unified-macOS.zip`（保留 30 天），不改动现有 Release。
- **手动触发**：在 GitHub 仓库「Actions → macos-unified → Run workflow」运行。填写 `release_tag`（如 `v1.0.5`）会把 ZIP 发布（或覆盖更新）到对应 Release；留空则只生成 Actions 产物。
- **推送标签发布**：推送 `v*` 标签（如 `git push origin v1.0.5`）会自动构建并把 `Codex-Antigravity-Unified-macOS.zip` 上传到该标签的 Release（不存在则新建并标记为 Latest）。App 内版本号取自标签去掉 `v` 后的部分。

## 来源与授权

本项目基于 wynneceles 的 AI Boot Animations。代码采用 GPL-3.0 许可证，仓库里的原始动画素材按各自的 `assets/LICENSE.md` 授权。 [上游项目](https://github.com/wynneceles/ai-boot-animations) · [代码许可证](LICENSE)

## English

A macOS menu-bar app that plays muted, looping video backgrounds inside Codex and Antigravity windows. Use a local MP4 or import a Wallpaper Engine video from Steam Workshop. Set each app independently or share a background between them.

When you switch wallpapers, the app waits for the first frame, then crossfades over 0.5 seconds. If loading fails, the current wallpaper stays in place. The app checks for self-contained MP4 video, restricts Workshop download sources and file sizes, and lets you sign in to Steam without saving the session.

The unified app targets Apple silicon (arm64) and requires macOS 13 or later. [Download the latest macOS build](https://github.com/1789984734/ai-boot-animations/releases/latest/download/Codex-Antigravity-Unified-macOS.zip)
