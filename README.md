<div align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/CatLoc.png" alt="CatLoc 应用图标" width="96" height="96" />
  <h1>CatLoc</h1>
  <p><strong>Reloc + Locus + LocalDevVPN + WLOC MITM = CatLoc</strong></p>
  <p>iPhone 本机定位工具 · 外设、虚拟、WLOC MITM</p>
</div>

**简体中文** · [English](README.en.md)

## 项目简介

CatLoc 是一个面向 iOS 18 及更新版本 iPhone 的 SwiftUI 本机定位工具，适合在自有设备上调试地图、路线和定位功能。首页与设置均可切换定位模式。外设、虚拟和 MITM 三种模式共用地图、搜索、坐标输入、收藏和历史。

| 组件 | 在 CatLoc 中的用途 |
| --- | --- |
| **Reloc · 外设定位** | 提供定点定位、运行中更新坐标、实时摇杆、航向巡航、配速、路线播放、后台保活及 Core Location 实测。 |
| **Locus · 虚拟定位** | 提供地图选点、摇杆、道路规划、手绘路线和 GPX 导入导出。 |
| **LocalDevVPN · 内置隧道** | 使用 SideStore Team 的 LocalDevVPN 回环代码，集成到随主应用安装的 `CatLocTunnel` 扩展。签名支持时，安装一个 CatLoc 即可在应用内连接隧道，供虚拟定位模式使用。 |
| **MITM · 本机代理定位** | 应用通过 `CatLocTunnel` 走 gs-loc MITM（CVE-2026-114015）把 gs-loc.apple.com / gs-loc-cn.apple.com 的 HTTPS 请求交给扩展内的 Go 代理 |

## 软件下载

在 iPhone 或 iPad 上打开公测链接，通过 TestFlight 下载并安装 CatLoc。

[加入 CatLoc2 公测(等待公测审核，通过后可以加入)](https://testflight.apple.com/join/N4PMJXqk)

[加入 CatLoc 公测(当前已满)](https://testflight.apple.com/join/rj9vERy6)


## 快速开始

1. **外设定位。** 选择「外设」，选点并开始定位。外设直连无需配对或 VPN。若实测显示「外设 false」，点「刷新定位服务」，按提示关闭系统定位服务，等待 7 秒后重新开启，再返回复测。引导支持画中画。
2. **虚拟定位。** 连接内置或外置回环隧道，导入 RPPairing 文件，再开始定位。默认回环地址为 `10.7.0.1`。iOS 27 及更新版本支持本机配对，iOS 18 至 26 可以从电脑获取配对文件。[idevice_pair](https://github.com/jkcoxson/idevice_pair)
3. **MITM 定位。** 在首页或设置选择「MITM」，选点后点击「开始 MITM 定位」。此模式需要 iPhone 真机和支持 Packet Tunnel Provider 的签名，会占用系统 VPN。可在设置的「MITM 本机代理」中查看兼容性和隧道状态。
4. **路线与收藏。** 外设和虚拟模式支持 GPX 路线播放。MITM 模式使用所选路线的起点作为定点目标。外设模式还支持多途经点、手绘续画、中段起跑、循环和里程目标。收藏与路线可以通过 JSON 备份迁移。系统「快捷指令」可指定外设坐标、选择收藏、播放路线或停止定位。

定位会话、画中画和内置隧道需要在真实设备上验证。

## 工作原理

- **外设模式**基于 Reloc 本机外设直连，使用 iAP2、MFi-v3 和 NMEA-0183 提供外设定位。[Reloc 上游](https://github.com/Reukix/Reloc)
- **虚拟模式**沿用 Locus 的流程，通过 `RPPairing` 和 `idevice` FFI 建立本机开发者会话，调用 Apple DVT 的位置模拟服务。[Locus 上游](https://github.com/ChrisMack32/Locus)
- **内置隧道**通过 iOS Network Extension 的 Packet Tunnel Provider 提供本机回环。默认只把 `10.7.0.1/32` 加入隧道路由，虚拟定位会话可通过这个地址访问本机服务。[LocalDevVPN 上游](https://github.com/jkcoxson/LocalDevVPN)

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
社区与致谢

## ❤️ 赞助支持
**[☕ 前往爱发电赞助 CatLoc](https://ifdian.net/a/iiranlin)**

如果 CatLoc 对你有所帮助，欢迎通过爱发电支持项目的持续开发与公测维护。
每一份支持，都是我持续更新的动力，感谢你的陪伴！

