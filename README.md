# Codex 与 Antigravity 动态背景

一个 macOS 菜单栏应用，为 Codex 和 Antigravity 桌面窗口播放半透明、静音的循环视频。背景跟随窗口移动，点击仍然落在原应用上。你可以为两个应用分别选壁纸，也可以让它们共用同一个视频。

## 下载与安装

**[下载最新 macOS 二合一版（ZIP）](https://github.com/1789984734/ai-boot-animations/releases/latest/download/Codex-Antigravity-Unified-macOS.zip)** · [查看版本说明](https://github.com/1789984734/ai-boot-animations/releases/latest)

主程序支持 **macOS 13 或更新版本**，包含 Apple 芯片和 Intel 两种架构。请先安装你要使用的 Codex 或 Antigravity 桌面应用。

1. 解压 ZIP，将 `CodexAntigravityBootAnimation.app` 拖入「应用程序」并打开。
2. 设置窗口会自动出现，也可以从菜单栏的动画图标打开「设置…」。窗口底部显示当前版本号。
3. 升级时，先从菜单栏退出旧版，再替换「应用程序」中的应用。设置和已下载壁纸保存在 `~/Library/Application Support/CodexAntigravityBootAnimation/`，新版会继续读取这些数据。

应用采用临时签名，未经 Apple 公证。确认来源后，如果 macOS 提示无法验证开发者，请关闭提示，再到「系统设置 → 隐私与安全性」选择「仍要打开」。[首次打开与旧版迁移说明](combined/README.txt)

## 设置循环背景

1. 在设置顶部选「Codex」或「Antigravity」，单独为一个应用选视频。选「两者」可以一次给两个应用设置同一个视频。
2. 点「选择 MP4…」使用本地视频，或点「从 Steam 创意工坊导入…」下载 Wallpaper Engine 的视频壁纸。
3. 选好视频后，打开对应的桌面应用，再点「开启循环背景」。勾选「启动时保留循环背景」后，只要动画工具正在运行，下次启动对应的桌面应用就会自动播放背景。
4. 点「关闭动画」停止当前播放，点「清除背景」取消所选视频。

在单个应用的设置里，可以分别调整背景不透明度，并选择失焦时「继续播放」「暂停留帧」或「暂停并隐藏浮层」。切回窗口时，暂停的背景会从原位置继续，隐藏的浮层会恢复。可见的背景随 macOS 桌面切换一起移动，文件选择框会显示在背景上方。

本地 MP4 通过原文件路径播放。如果移动了文件，请重新选择。

## 从 Steam 创意工坊导入

粘贴 Wallpaper Engine 的视频壁纸作品链接，点「导入并设为背景」。使用已购买 Wallpaper Engine 的 Steam 账号扫码或用账号密码登录，并按提示完成 Steam Guard 验证。可以在 Mac 上直接登录并下载，下载器随应用一起提供。

导入的作品需包含可播放的 MP4。Steam 下载器内置 .NET 10，创意工坊导入的系统兼容性以微软的运行时支持列表为准。[.NET 10 系统要求](https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md)

### 登录与下载限制

默认将 Steam 会话保存在 macOS 钥匙串，方便下次直接粘贴链接导入。勾选「不保存 Steam 登录」后，应用会记住这个选择。需要下载时会跳过已有会话，扫码或使用账号密码临时登录，结束后不会保存新会话。取消勾选可继续使用原会话。要删除已保存的会话，请点「清除 Steam 登录」。

下载器只从允许的 Steam HTTPS 地址获取文件，拒绝重定向。每个作品最多下载 16 个匹配文件（MP4 和 project.json），合计不超过 2 GiB，每份 JSON 最多 1 MiB。应用只保留选中的 MP4，并移除执行权限。导入、预览和播放均检查 MP4 结构，拒绝引用网络或其他文件的媒体。

### 管理已下载壁纸

点「已下载壁纸…」查看从创意工坊下载的 MP4。列表显示缩略图和正在使用该壁纸的应用，选中壁纸后右侧显示静态大图，点「播放预览」才会播放视频。

可以把壁纸应用到 Codex、Antigravity 或两者，也可以移到废纸篓。移除正在使用的壁纸时，对应应用的循环背景也会清除。

## 从源码构建

需要 Xcode 命令行工具。首次构建会自动下载用于编译 Steam 下载器的 .NET SDK。

```sh
git clone https://github.com/1789984734/ai-boot-animations.git
cd ai-boot-animations
zsh combined/build.sh
```

构建结果位于 `combined/build/CodexAntigravityBootAnimation.app`。

## 来源与授权

本项目基于 wynneceles 的 AI Boot Animations。代码采用 GPL-3.0 许可证，仓库里的原始动画素材按各自的 `assets/LICENSE.md` 授权。 [上游项目](https://github.com/wynneceles/ai-boot-animations) · [代码许可证](LICENSE)

## English

A macOS menu-bar app that plays muted, looping video backgrounds inside Codex and Antigravity windows. Use a local MP4 or import a Wallpaper Engine video from Steam Workshop. Set each app independently or share a background between them. [Download the universal macOS build](https://github.com/1789984734/ai-boot-animations/releases/latest/download/Codex-Antigravity-Unified-macOS.zip)
