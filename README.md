# CatLoc

CatLoc 是一个运行在 iOS 18 及更新版本的 SwiftUI 本机定位工具。首页和设置都可切换定位模式。

- **虚拟定位**使用 Locus 的开发者定位会话，提供定点、摇杆、道路规划、手绘路线和 GPX 导入导出。
- **外设**使用 Reloc 的外设定位会话，提供坐标更新、后台保活、连接检测、实测定位和协议日志。
- 两种模式共用地图、搜索、坐标输入、收藏、历史、配对引导和隧道设置。

## 构建

需要 Xcode 27 和 XcodeGen。仓库包含设备端静态库、Reloc 桥接库，以及可直接打开的 `CatLoc.xcodeproj`。修改工程结构后运行 `xcodegen generate` 重新生成。

```sh
xcodebuild -project CatLoc.xcodeproj -scheme CatLoc -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

真机安装时在 Xcode 为 `CatLoc` 和 `CatLocTunnel` 两个 target 选择同一个开发团队。主应用的默认标识是 `dev.catloc.ios`，扩展标识在主应用标识后添加 `.CatLocTunnel`。内置隧道需使用支持 Packet Tunnel Provider 的签名配置。

外设构建需要把配套的 MFi 凭据放到 `Resources/MFi/certificate.p7b` 和 `Resources/MFi/identity.pk8`。构建会把它们复制到应用包，设置里的「MFi 认证」显示加载状态。这两个文件排除在 Git 跟踪之外。应用包含有私钥，应仅用于自己的设备。

## 使用

1. 在「设置 → 本机隧道」确认回环地址，默认是 `10.7.0.1`。可以连接内置隧道、打开 LocalDevVPN，或使用手动配置了相同回环地址的外部代理。
2. 在「设备配对」中导入 `RPPairing`，两种模式均可使用。Lockdown 配对文件可供外设模式使用。
3. 在 iOS 27 及更新版本的 iPhone 上，也可启动本机配对。打开系统「设置 → 隐私与安全性 → 开发者模式」，按画中画浮窗显示的 6 位配对码完成配对。
4. 回到首页选择模式和目标位置。切换运行中的定位模式时，CatLoc 会先请求确认停止该会话。

模拟器可预览界面。定位会话、画中画配对和内置隧道需要在真实 iPhone 上验证。

## 来源

- 开发者定位、路线和摇杆基于 [Locus](https://github.com/ChrisMack32/Locus)，见 `Licenses/Locus-MIT.txt`。
- 外设引擎、画中画指引和问题提示基于 [Reloc](https://github.com/Reukix/Reloc)，见 `LICENSE`。
- 内置回环扩展使用 SideStore 团队的 [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) 源码，见 `Licenses/LocalDevVPN.txt`。外置应用通过 LocalDevVPN 的 URL Scheme 调用。
