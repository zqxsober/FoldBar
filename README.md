<p align="center">
  <a href="FoldBar.png"><img src="FoldBar/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" height="112" alt="FoldBar"></a>
</p>
<h1 align="center">FoldBar</h1>
<p align="center">一键收起 macOS 菜单栏里不常用的图标，想用时再展开。</p>
<p align="center">macOS 15+　·　Swift 6　·　无第三方依赖　·　<a href="LICENSE">MIT</a></p>
<p align="center"><a href="https://github.com/zqxsober/FoldBar/releases/tag/v1.0.3">下载 v1.0.3 · Apple 芯片与 Intel 通用版</a></p>

## macOS 27.3 · 一键收起蓝色访问指示器

菜单栏里多了一个**蓝色图标和数字**？这是 macOS 27.3 的[系统访问指示器](https://www.macworld.com/article/3289705/apple-has-a-handy-new-menu-bar-icon-in-macos-27-3-heres-what-it-does.html)。点开它，可以查看哪些应用正在或最近访问过键盘、鼠标或其他应用。

![macOS 27.3 操作示意。蓝色指示器显示数字 3，展开列表中是微信输入法、ChatGPT 和 ChatGPT Computer Use 的示例访问记录。点击 FoldBar 双箭头后，指示器随左侧图标收起，再次点击后恢复。](docs/foldbar-macos-27-3.gif)

右键点击 FoldBar 箭头，开启[原生隐藏（实验性）](#macos-27-可选原生隐藏)。当指示器在箭头左侧时，单击 `>>` 可将它和左侧图标一起收起，单击 `<<` 再展开查看。

**收起图标不会撤销权限，也不会停止应用访问。** 上图中的访问记录为演示数据，实际显示取决于系统版本和菜单栏布局。

## 快速开始

FoldBar 常驻菜单栏，不显示 Dock 图标。只想整理普通应用图标时，可以使用无需授权的基础模式。

![FoldBar 基础操作示意。单击箭头收起左侧六个图标，再次单击展开，右侧常用图标保持原位。](docs/foldbar-demo.gif)

从 [GitHub Releases](https://github.com/zqxsober/FoldBar/releases/latest) 下载通用版 DMG。升级时先退出旧版，打开镜像，把 FoldBar 拖到「应用程序」，推出镜像后从「应用程序」启动。

> [!IMPORTANT]
> 安装包使用本地临时签名，未通过 Apple 公证，macOS 可能会阻止首次打开。你也可以审阅源码后用 Xcode 打开 `FoldBar.xcodeproj`，选择 `FoldBar` 和「My Mac」，按 `⌘R` 启动，或从命令行[构建与测试](#构建与测试)。

1. 单击 `<` 展开，按住 `⌘` 拖动图标。把想收起的图标放到分界线左侧，常用图标留在箭头右侧。
2. 单击 `>` 收起，或等待默认的 5 秒自动折叠。调整位置时可以暂时关闭自动折叠。
3. 右键或按住 `Control` 单击箭头打开设置。按 `Esc` 或点击面板外部关闭。面板打开期间自动折叠暂停。

在设置中可把倒计时调到 2–30 秒、切换单双箭头、显示或隐藏分界线，以及设置登录时启动。误拖了 FoldBar 按钮时，点击「重置菜单栏位置」。

在 macOS 26 和 27 上，Wi-Fi、蓝牙、电池等系统图标可按住 `⌘` 拖到 FoldBar 左侧一并折叠，也可在 FoldBar 设置中点击 `打开「菜单栏」系统设置…` 管理。macOS 15 仍可在 FoldBar 中逐项隐藏和恢复常用系统图标。控制中心和时钟由 macOS 固定。

## 检查更新

从 v1.0.3 起，FoldBar 启动后会在后台检查 GitHub 最新正式版，检查成功后约 24 小时再查。发现新版本时，可以选择「下载安装包」「稍后提醒」或「跳过此版本」。自动检查失败不会弹窗。右键菜单栏箭头，点击版本号旁的「检查更新」，可随时重新检查，包括已跳过的版本。

确认下载后，FoldBar 会校验 GitHub 提供的 SHA-256 摘要，并将 DMG 保存到「下载」文件夹。可随时打开镜像，退出 FoldBar 后将新版拖入「应用程序」。FoldBar 不会自动退出或替换正在使用的版本。

**升级后恢复授权**　如果原先启用了原生隐藏，升级后权限失效，FoldBar 会提示重新授权。选择「稍后处理」可继续使用基础模式，之后可从设置面板点击「前往授权」。等待期间，FoldBar 会定期检测系统授权状态。手动关闭原生隐藏后会停止检测。

## macOS 27 可选原生隐藏

基础模式通过占位条折叠图标。macOS 27 可能限制占位条宽度，导致部分图标仍然可见，或额外显示系统的溢出箭头。在 macOS 27 上，未保存过开关设置时默认启用「原生隐藏」。原生接口不可用时会切回基础模式。缺少授权时会保留开启偏好，暂时使用基础模式。该模式以 FoldBar 箭头为界，按应用分组，无需分界线。

1. 退出正在运行的 FoldBar，将 Release 版 `FoldBar.app` 放入 `/Applications` 并从那里启动。Debug、Release 和登录项共用单实例锁，重复启动会保留先启动的进程。
2. 右键点击 FoldBar 箭头，开启「原生隐藏（实验性）」。未授权时，点击「前往授权」。在「隐私与安全」中，macOS 27.3 的入口为「系统与App保护覆盖」，27.2.1 的入口为「设备控制和数据访问」。如果列表中没有 FoldBar，可点击「＋」添加 `/Applications/FoldBar.app`。系统确认授权后，FoldBar 自动恢复原生隐藏，无需重启或重新打开开关。
3. 按住 `⌘` 把要隐藏的第三方应用图标拖到箭头左侧。每次折叠时按应用分组，同一个应用在两侧都有图标时优先保留。展开、关闭原生模式或退出时解除限制。

> [!WARNING]
> 原生隐藏通过辅助功能读取菜单栏图标位置。整机授权允许控制 Mac 和所有 App、访问所有数据，请仅向可信构建授权。该模式动态加载 Apple 私有框架 `MenuBarClientCore`，系统更新可能使其失效。时钟点击、专注模式、录音或摄像头提示可能受到影响，位于 `/Applications` 之外的应用也可能意外隐藏。出现异常时请关闭原生隐藏或退出 FoldBar。

**图标顺序**　从 v1.0.2 起，原生隐藏会在本次运行中记住折叠前的图标顺序。展开时若发现错位，FoldBar 会尝试模拟 ⌘ 拖动进行校正。手动按住 ⌘ 拖动后，下次折叠会重新记录顺序。从 v1.0.3 起，校正范围覆盖当前菜单栏所在的显示器，包括位于主屏左侧的内建屏。仅校正位置明确的单图标应用，鼠标移动或无法确认图标位置时会跳过校正。

**登录后自动折叠**　从 v1.0.1 起，开启自动折叠后，如果启动时箭头还没就绪或暂时找不到可隐藏图标，FoldBar 会在应用和菜单栏布局稳定后再尝试一次。等待期间沿用设置中的倒计时，最多等待 30 秒。手动点击箭头或打开设置会取消这次重试。

检测到接口失效、权限缺失或无法保留右侧应用时，FoldBar 会退回基础模式。感谢 [Hidden Bar](https://github.com/consolelabs/hidden) 公开分享 [macOS 27 兼容性记录](https://github.com/consolelabs/hidden/blob/develop/docs/macos27-known-limits.md)。

## 运行要求与性能目标

- macOS 15.0 或更新版本。macOS 26 起使用原生 Liquid Glass，macOS 15 使用 AppKit 毛玻璃材质。
- 基础模式无需系统授权。macOS 26 和 27 会按当前菜单栏空间自适应折叠宽度，在切换前台应用或改变显示器配置时重新计算，无需轮询。
- FoldBar 运行在菜单栏，无 Dock 图标，无第三方依赖。
- 冷启动折叠后的目标为空闲内存低于 15 MB、空闲 CPU 及 GPU 为 0%。内存以进程的物理占用计。
- AppKit 主进程负责菜单栏和自动折叠。打开设置时，FoldBar 用同一可执行文件启动临时进程加载 SwiftUI，并通过匿名管道实时同步设置。打开期间两个进程会同时占用内存，关闭面板后设置进程退出。自动折叠只在需要时安排一次延迟任务。
- Release 主可执行文件目标小于 3 MB。

## 构建与测试

使用带 macOS 26 SDK 的 Xcode 26 或更新版本。仓库已包含 Xcode 工程，只有修改 [project.yml](project.yml) 后才需要安装 XcodeGen 并运行 `xcodegen generate`。

```sh
git clone https://github.com/zqxsober/FoldBar.git
cd FoldBar
xcodebuild -project FoldBar.xcodeproj -scheme FoldBar -configuration Debug -derivedDataPath /tmp/FoldBarDerivedData build
xcodebuild -project FoldBar.xcodeproj -scheme FoldBar -configuration Release -derivedDataPath /tmp/FoldBarDerivedData build
xcodebuild test -project FoldBar.xcodeproj -scheme FoldBar -destination 'platform=macOS' -derivedDataPath /tmp/FoldBarDerivedData
open /tmp/FoldBarDerivedData/Build/Products/Release/FoldBar.app
```

默认构建使用本机 ad-hoc 签名。更新后如果原生隐藏提示缺少权限，即使系统设置中仍显示已开启，也可能需要移除旧的 FoldBar 记录，再添加新版 `/Applications/FoldBar.app` 。分发时请使用同一开发者团队签署主应用及内嵌设置 bundle。

## 许可证

[MIT](LICENSE)
