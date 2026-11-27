<div align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/CatLoc.png" alt="CatLoc 应用图标" width="96" height="96" />
  <h1>CatLoc</h1>
  <p><strong>Reloc + Locus + LocalDevVPN = CatLoc</strong></p>
  <p>iPhone 本机定位三合一 · 外设定位、虚拟定位、内置回环隧道</p>
</div>

## 项目简介

CatLoc 是一个面向 iOS 18 及更新版本 iPhone 的 SwiftUI 本机定位工具，适合在自有设备上调试地图、路线和定位功能。首页与设置均可切换定位模式。两种模式共用地图、搜索、坐标输入、收藏、历史、配对引导和隧道设置。

| 组件 | 在 CatLoc 中的用途 |
| --- | --- |
| **Reloc · 外设定位** | 提供定点定位、运行中更新坐标、后台保活、连接检测、Core Location 实测和协议日志。 |
| **Locus · 虚拟定位** | 提供地图选点、摇杆、道路规划、手绘路线和 GPX 导入导出。 |
| **LocalDevVPN · 内置隧道** | 使用 SideStore Team 的 LocalDevVPN 回环代码，集成到随主应用安装的 `CatLocTunnel` 扩展。签名支持时，安装一个 CatLoc 即可在应用内连接隧道，供两种定位模式使用。 |

## 快速开始

1. **连接隧道。** 在「设置 → 本机隧道」选择「内置隧道」，点「连接内置隧道」。首次连接时允许 iOS 添加 VPN 配置，默认回环地址为 `10.7.0.1`。也可选择「外置隧道」，并在 Shadowrocket 或其他支持本机回环的工具中配置相同地址。
2. **完成配对。** 在 iOS 27 及更新版本的 iPhone 上，可从「设备配对」发起本机配对，再到系统「设置 → 隐私与安全性 → 开发者模式」选择「与 CatLoc 配对」，按画中画浮窗显示的 6 位配对码完成操作。iOS 18 至 26 首次可在电脑上通过 [idevice_pair](https://github.com/jkcoxson/idevice_pair) 获取 `RPPairing` 文件，再导入 CatLoc。`RPPairing` 可供两种模式使用，Lockdown 配对文件仅供外设模式使用。
3. **开始定位。** 回到首页选择「虚拟」或「外设」，在地图上选取位置或输入坐标。切换运行中的定位模式时，CatLoc 会先请求确认停止当前会话。

模拟器可预览界面。定位会话、画中画配对和内置隧道需要在真实 iPhone 上验证。
 [CatGo](https://github.com/iiranlin/catgo) 提供安卓外设方式

## 工作原理

- **外设模式**沿用 Reloc 的流程，通过 Remote Pairing 或 Lockdown 建立会话，连接 iOS 的 `com.apple.carkit.service`。完成 iAP2 链路协商和 MFi-v3 认证后，发送 NMEA-0183（`$GPGGA`、`$GPRMC`）定位报文。[Reloc 上游](https://github.com/Reukix/Reloc)
- **虚拟模式**沿用 Locus 的流程，通过 `RPPairing` 和 `idevice` FFI 建立本机开发者会话，调用 Apple DVT 的位置模拟服务。[Locus 上游](https://github.com/ChrisMack32/Locus)
- **内置隧道**通过 iOS Network Extension 的 Packet Tunnel Provider 提供本机回环。默认只把 `10.7.0.1/32` 加入隧道路由，两种定位会话均可通过这个地址访问本机服务。[LocalDevVPN 上游](https://github.com/jkcoxson/LocalDevVPN)

## 从源码构建

需要 Xcode 27 和 XcodeGen。仓库包含设备端静态库、Reloc 桥接库，以及可直接打开的 `CatLoc.xcodeproj`。修改工程结构后运行 `xcodegen generate` 重新生成。

```sh
xcodebuild -project CatLoc.xcodeproj -scheme CatLoc -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

真机安装时在 Xcode 为 `CatLoc` 和 `CatLocTunnel` 两个 target 选择同一个开发团队。主应用的默认标识是 `dev.catloc.ios`，扩展标识在主应用标识后添加 `.CatLocTunnel`。内置隧道需使用支持 Packet Tunnel Provider 的签名配置。

外设构建需要将有权使用的配套 MFi 凭据放到 `Resources/MFi/certificate.p7b` 和 `Resources/MFi/identity.pk8`。这两个文件已由 Git 忽略，但构建时会被复制到应用包。请在自有设备上使用含有私钥的构建。需要分发构建时，请使用明确获准随包分发的材料。

## 开源许可与致谢

CatLoc 的主应用以 **GNU Affero General Public License v3.0（AGPL-3.0-only）** 发布。CatLoc 于 2026-11-26 将 Reloc 外设引擎、Locus 虚拟定位和 LocalDevVPN 回环扩展整合到同一个 iPhone 应用中。各上游组件的版权声明和适用条款见下文。[CatLoc LICENSE](LICENSE)

- **Reloc（Reukix），AGPL-3.0-only。** 外设引擎和画中画配对指引基于 Reloc。分发修改版时须保留适用声明和许可文本，并显著标明修改及日期。分发 IPA 等二进制时，须按第 6 条提供该版本的完整对应源代码，包括构建所需脚本。若修改版支持用户通过网络远程交互，须按第 13 条向这些用户显著提供免费的对应源代码获取方式。[Reloc 许可说明](https://github.com/Reukix/Reloc#免责声明与许可证) · [AGPL 正文](LICENSE)
- **Locus（ChrisMack32 和 Locus 贡献者），MIT。** 虚拟定位、摇杆和路线功能使用并改编了 Locus 代码。复制或再分发其代码的全部或实质性部分时，须保留原版权声明和 MIT 许可文本。随项目使用的 `idevice` FFI 也采用 MIT，适用其自身的版权声明和许可文本。[Locus 许可证](Licenses/Locus-MIT.txt) · [idevice 许可证](https://github.com/jkcoxson/idevice/blob/master/LICENSE.txt)
- **LocalDevVPN（SideStore Team），StosVPN License。** `CatLocTunnel` 使用并改编了 LocalDevVPN 的回环隧道代码。分发时须保留原版权及许可声明、显著注明原项目和作者，并明确说明使用了上游代码。使用相同或近似名称或品牌再分发、重新冠名或发布整个上游项目或其高度相似的复制品，需要取得明确书面许可。[LocalDevVPN 上游](https://github.com/jkcoxson/LocalDevVPN) · [StosVPN License 正文](Licenses/LocalDevVPN.txt)

整包分发须同时满足适用的许可条款。若各项义务无法同时满足，AGPL 第 12 条禁止分发受其约束的作品。[AGPL 正文](LICENSE)


