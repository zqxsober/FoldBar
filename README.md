<p align="center">
  <a href="FoldBar.png"><img src="docs/foldbar-icon.png" width="112" height="112" alt="FoldBar"></a>
</p>
<h1 align="center">FoldBar</h1>
<p align="center">一键收起 macOS 菜单栏里不常用的图标，想用时再展开。macOS 27.3 新增的蓝色访问指示器也可以隐藏！！！</p>
<p align="center">macOS 27　·　Swift 6　·　无第三方依赖　·　<a href="LICENSE">MIT</a></p>
<p align="center"><a href="https://github.com/zqxsober/FoldBar/releases/tag/v1.0.10">下载 v1.0.10 · Apple 芯片与 Intel 通用版</a></p>

![FoldBar 操作示意。单击箭头收起左侧图标及 macOS 27.3 蓝色访问指示器，再次单击展开，右侧常用图标保持原位。](docs/foldbar-demo.gif)

FoldBar 常驻菜单栏，不显示 Dock 图标。v1.0.10 仅支持 macOS 27 的[原生隐藏](#macos-27-原生隐藏)，折叠前需完成系统授权；旧版用户请注意，从 v1.0.4 起已移除基础模式，macOS 15 和 26 用户请继续使用 [v1.0.3](https://github.com/zqxsober/FoldBar/releases/tag/v1.0.3)。

**一键收起 macOS 27.3 蓝色访问指示器**　菜单栏里多了一个**蓝色图标和数字**？这是 macOS 27.3 的[系统访问指示器](https://www.macworld.com/article/3289705/apple-has-a-handy-new-menu-bar-icon-in-macos-27-3-heres-what-it-does.html)，点开可查看哪些应用正在或最近访问过键盘、鼠标或其他应用。当指示器在 FoldBar 箭头左侧时，单击 `>` 可将它和左侧图标一起收起，单击 `<` 再展开查看。**收起图标不会撤销权限，也不会停止应用访问。** 上图为操作示意，实际显示取决于系统版本和菜单栏布局。

## 快速开始

从 [GitHub Releases](https://github.com/zqxsober/FoldBar/releases/latest) 下载通用版 DMG。升级时先退出旧版，打开镜像，把 FoldBar 拖到「应用程序」，推出镜像后从「应用程序」启动。

**找不到 FoldBar？** 从「应用程序」再次打开 FoldBar，菜单栏箭头会短暂高亮，并显示「FoldBar 正在运行」。首次授权后，箭头下方会显示左右键操作引导，点击「知道了」即可关闭，也可等待 8 秒自动消失。日常手动启动时提示显示 3 秒，登录自动启动时不显示气泡。

> [!IMPORTANT]
> 安装包使用本地临时签名，未通过 Apple 公证，macOS 可能会阻止首次打开。你也可以审阅源码后用 Xcode 打开 `FoldBar.xcodeproj`，选择 `FoldBar` 和「My Mac」，按 `⌘R` 启动，或从命令行[构建与测试](#构建与测试)。

1. 单击 `<` 展开，按住 `⌘` 拖动图标。把想收起的图标放到箭头左侧，常用图标留在箭头右侧。
2. 单击 `>` 收起，或等待默认的 5 秒自动折叠。调整位置时可以暂时关闭自动折叠。
3. 右键或按住 `Control` 单击箭头打开设置。按 `Esc` 或点击面板外部关闭。面板打开期间自动折叠暂停。

在「自动折叠」下拉菜单中选择常用时长，或通过「自定义」选择 2–30 秒内的任意整数秒。选择「永不」可关闭自动折叠。设置中还可切换单双箭头、设置登录时启动。

请前往「系统设置 → 菜单栏」管理 Wi-Fi、蓝牙、电池等系统图标。控制中心和时钟由 macOS 固定。

## 检查更新

从 v1.0.3 起，FoldBar 启动后会在后台检查 GitHub 最新正式版，检查成功后约 24 小时再查。自动检查失败不会弹窗；发现新版本时会弹出居中液态玻璃浮卡，可选择「下载安装包」「稍后提醒」或「跳过此版本」。右键菜单栏箭头，点击面板底部的「检查更新」或「查看新版本」，可随时重新检查（包括已跳过的版本）。

手动检查时会立即弹出居中液态玻璃浮卡，展示小黑猫巡逻扫描过渡动画，并在同一张卡片内平滑切换为「发现新版本」「已是最新版本」或「检查更新失败」（支持直接重试）。确认下载后，卡片就地切换为奔跑小黑猫下载进度条（含已下载体积、百分比与取消入口）；下载完成后自动校验 GitHub 提供的 SHA-256 摘要，并将 DMG 保存到「下载」文件夹，可在卡片中直接点击「打开安装包」。退出 FoldBar 后将新版拖入「应用程序」，FoldBar 不会自动退出或替换正在使用的版本。

**升级后恢复授权**　如果升级后原生隐藏权限失效，FoldBar 会提示重新授权。选择「稍后处理」会暂停折叠，之后可从设置面板点击「前往授权」。等待期间，FoldBar 会定期检测系统授权状态。

## macOS 27 原生隐藏

FoldBar 以箭头为界，按应用分组隐藏图标。授权完成后会自动恢复折叠，无需重启。

1. 退出正在运行的 FoldBar，将 Release 版 `FoldBar.app` 放入 `/Applications` 并从那里启动。Debug、Release 和登录项共用单实例锁，重复启动会保留先启动的进程。
2. 未授权时，在提示框或右键设置面板中点击「前往授权」。在「隐私与安全」中，macOS 27.3 的入口为「系统与App保护覆盖」，27.2.1 的入口为「设备控制和数据访问」。如果列表中没有 FoldBar，可点击「＋」添加 `/Applications/FoldBar.app`。系统确认授权后，FoldBar 自动恢复原生隐藏，无需重启。
3. 按住 `⌘` 把要隐藏的第三方应用图标拖到箭头左侧。每次折叠时按应用分组，同一个应用在两侧都有图标时优先保留。展开或退出时解除限制。

> [!WARNING]
> 原生隐藏通过辅助功能读取菜单栏图标位置。整机授权允许控制 Mac 和所有 App、访问所有数据，请仅向可信构建授权。该模式动态加载 Apple 私有框架 `MenuBarClientCore`，系统更新可能使其失效。时钟点击、专注模式、录音或摄像头提示可能受到影响，位于 `/Applications` 之外的应用也可能意外隐藏。出现异常时请退出 FoldBar。

**图标顺序**　从 v1.0.2 起，原生隐藏会在本次运行中记住折叠前的图标顺序。展开时若发现错位，FoldBar 会尝试模拟 ⌘ 拖动进行校正。手动按住 ⌘ 拖动后，下次折叠会重新记录顺序。从 v1.0.3 起，校正范围覆盖当前菜单栏所在的显示器，包括位于主屏左侧的内建屏。仅校正位置明确的单图标应用，鼠标移动或无法确认图标位置时会跳过校正。

**登录后自动折叠**　从 v1.0.1 起，开启自动折叠后，如果启动时箭头还没就绪或暂时找不到可隐藏图标，FoldBar 会在应用和菜单栏布局稳定后再尝试一次。等待期间沿用设置中的倒计时，最多等待 30 秒。手动点击箭头或打开设置会取消这次重试。

检测到接口失效、权限缺失或无法保留右侧应用时，FoldBar 会展开图标并暂停折叠。感谢 [Hidden Bar](https://github.com/consolelabs/hidden) 公开分享 [macOS 27 兼容性记录](https://github.com/consolelabs/hidden/blob/develop/docs/macos27-known-limits.md)。

## 运行要求与性能目标

- 折叠功能仅支持 macOS 27，需将应用安装到 `/Applications` 并授予辅助功能权限。
- FoldBar 运行在菜单栏，无 Dock 图标，无第三方依赖。
- 冷启动折叠后的目标为空闲内存低于 15 MB、空闲 CPU 及 GPU 为 0%。内存以进程的物理占用计。
- AppKit 主进程负责菜单栏和自动折叠。SwiftUI 设置界面、启动引导气泡、授权提示与检查更新/下载浮卡均编入同一可执行文件，按需以临时子进程展示，关闭后子进程退出以保持主进程低内存占用。如果设置面板、授权提示或更新浮卡的子进程启动失败、提前退出或 3 秒内未就绪，主进程会自动兜底显示。自动折叠只在需要时安排一次延迟任务。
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

默认构建使用本机 ad-hoc 签名。更新后如果原生隐藏提示缺少权限，即使系统设置中仍显示已开启，也可能需要移除旧的 FoldBar 记录，再添加新版 `/Applications/FoldBar.app`。

## 许可证

[MIT](LICENSE)
