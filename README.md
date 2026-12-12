<p align="center">
  <a href="FoldBar.png"><img src="FoldBar/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" height="112" alt="FoldBar"></a>
</p>
<h1 align="center">FoldBar</h1>
<p align="center">一键收起 macOS 菜单栏里不常用的图标，想用时再展开。</p>
<p align="center">macOS 15+　·　Swift 6　·　无第三方依赖　·　<a href="LICENSE">MIT</a></p>

![FoldBar 操作示意。单击箭头收起左侧六个图标，再次单击展开，右侧常用图标保持原位。](docs/foldbar-demo.gif)

FoldBar 常驻菜单栏，不显示 Dock 图标。默认模式无需授权。上图是 5 秒循环操作示意，实际折叠效果取决于 macOS 版本和菜单栏剩余空间。

## 快速开始

用 Xcode 打开 `FoldBar.xcodeproj`，选择 `FoldBar` 和「My Mac」，按 `⌘R` 启动。也可以从命令行[构建与测试](#构建与测试)。

1. 单击 `<` 展开，按住 `⌘` 拖动图标。把想收起的图标放到分界线左侧，常用图标留在箭头右侧。
2. 单击 `>` 收起，或等待默认的 5 秒自动折叠。调整位置时可以暂时关闭自动折叠。
3. 右键或按住 `Control` 单击箭头打开设置。按 `Esc` 或点击面板外部关闭。面板打开期间自动折叠暂停。

在设置中可把倒计时调到 2–30 秒、切换单双箭头、显示或隐藏分界线，以及设置登录时启动。误拖了 FoldBar 按钮时，点击「重置菜单栏位置」。

在 macOS 26 和 27 上，Wi-Fi、蓝牙、电池等系统图标可按住 `⌘` 拖到 FoldBar 左侧一并折叠，也可在 FoldBar 设置中点击 `打开「菜单栏」系统设置…` 管理。macOS 15 仍可在 FoldBar 中逐项隐藏和恢复常用系统图标。控制中心和时钟由 macOS 固定。

## macOS 27 可选原生隐藏

基础模式通过占位条折叠图标。macOS 27 可能限制占位条宽度，导致部分图标仍然可见，或额外显示系统的溢出箭头。遇到这种情况，可以尝试默认关闭的「原生隐藏」。该模式以 FoldBar 箭头为界，按应用分组，无需分界线。

1. 退出正在运行的 FoldBar，将 Release 版 `FoldBar.app` 放入 `/Applications` 并从那里启动。Debug、Release 和登录项共用单实例锁，重复启动会保留先启动的进程。
2. 右键点击 FoldBar 箭头，开启「原生隐藏（实验性）」。未授权时，在 FoldBar 的提示中点击「打开系统设置…」。macOS 27.2.1 的入口为「隐私与安全 → 设备控制和数据访问」。如果列表中没有 FoldBar，点击「＋」添加 `/Applications/FoldBar.app`。允许后回到 FoldBar 再次开启原生隐藏。
3. 按住 `⌘` 把要隐藏的第三方应用图标拖到箭头左侧。每次折叠时按应用分组，同一个应用在两侧都有图标时优先保留。展开、关闭原生模式或退出时解除限制。

> [!WARNING]
> 原生隐藏通过辅助功能读取菜单栏图标位置。这项系统权限也允许控制其他应用，请仅向可信构建授权。该模式动态加载 Apple 私有框架 `MenuBarClientCore`，系统更新可能使其失效。时钟点击、专注模式、录音或摄像头提示可能受到影响，位于 `/Applications` 之外的应用也可能意外隐藏。出现异常时请关闭原生隐藏或退出 FoldBar。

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

默认构建使用本机 ad-hoc 签名。更新后如果原生隐藏提示缺少权限，即使系统设置中仍显示已开启，也可能需要移除旧的 FoldBar 记录，再添加新版 `/Applications/FoldBar.app` 并重新开启原生隐藏。分发时请使用同一开发者团队签署主应用及内嵌设置 bundle。

## 许可证

[MIT](LICENSE)
