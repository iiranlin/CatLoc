<div align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/CatLoc.png" alt="CatLoc app icon" width="96" height="96" />
  <h1>CatLoc</h1>
  <p>On-device location testing with Accessory, Virtual, and WLOC MITM modes</p>
</div>

[简体中文](README.md) · **English**

## Overview

CatLoc is a SwiftUI app for testing maps, routes, and location features on your own iPhone. It requires iOS 18 or later. CatLoc is free and requires no activation code.

Switch between **Accessory**, **Virtual**, and **MITM** modes on the home screen or in Settings. All three modes share the map, place search, coordinate entry, favorites, and recent locations.

| Component | Role in CatLoc |
| --- | --- |
| **Reloc** | Accessory location, live coordinate updates, joystick control, heading hold, custom pace, route playback, background operation, and Core Location diagnostics. |
| **Locus** | Virtual location, joystick control, road routing, freehand routes, and GPX support. |
| **LocalDevVPN** | The built-in `CatLocTunnel` packet tunnel extension provides a loopback connection for Virtual mode when the signing configuration supports it. |
| **MITM** | Uses the built-in `CatLocTunnel` extension for fixed-point location testing and supports updating the target during a session. |

## Download

Open the public beta invitation on your iPhone or iPad, then download and install CatLoc through TestFlight. [Join the CatLoc beta](https://testflight.apple.com/join/rj9vERy6)

## Quick start

1. **Accessory location.** Select **Accessory**, choose a point on the map, and start the session. Direct accessory mode requires no device pairing or VPN connection. If Core Location reports that the location is not coming from an accessory, open the location refresh guide. Follow the on-screen instructions to turn Location Services off, wait seven seconds, turn it back on, and check again in CatLoc. The guide supports Picture in Picture.
2. **Virtual location.** Connect the built-in or an external loopback tunnel, import an RPPairing file, then start the session. The default loopback address is `10.7.0.1`. On-device pairing is available on iOS 27 and later. For iOS 18 through 26, use a computer to generate the pairing file. [idevice_pair](https://github.com/jkcoxson/idevice_pair)
3. **MITM location.** Select **MITM** on the home screen or in Settings, choose a point, and start the MITM session. This mode requires a physical iPhone and signing that supports Packet Tunnel Provider. It uses the system VPN connection. The MITM section in Settings shows compatibility and tunnel status.
4. **Routes and favorites.** Accessory and Virtual modes support GPX route playback. MITM mode uses the first point of a selected route as its fixed target. Accessory mode also supports multiple waypoints, extending freehand routes, starting partway through a route, looping, and distance targets. Export your favorites and routes as a JSON backup. Apple Shortcuts can start an accessory session at a coordinate or favorite, play a saved route, or stop the session.

Location sessions, Picture in Picture, and the built-in tunnel require testing on a physical device.

## How it works

- **Accessory mode** uses Reloc's on-device accessory connection and iAP2, MFi v3, and NMEA 0183. [Reloc](https://github.com/Reukix/Reloc)
- **Virtual mode** follows Locus's approach. It uses an RPPairing record and the `idevice` FFI to open a local developer session and access Apple's DVT location simulation service. [Locus](https://github.com/ChrisMack32/Locus)
- **The built-in tunnel** uses an iOS Network Extension Packet Tunnel Provider. By default, it routes only `10.7.0.1/32` through the tunnel for access to local services. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN)

## Build from source

You need Xcode 27 and XcodeGen. Open `CatLoc.xcodeproj` in Xcode. If you modify the project structure, run `xcodegen generate` to regenerate it.

To check that the project builds without signing, run the following command.

```sh
xcodebuild -project CatLoc.xcodeproj -scheme CatLoc -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

To install on a physical device, select the same development team for the `CatLoc` and `CatLocTunnel` targets. The default bundle identifiers are `dev.catloc.ios` and `dev.catloc.ios.CatLocTunnel`. The tunnel extension requires a signing configuration that supports Packet Tunnel Provider.

Accessory builds require the appropriate MFi credentials. The project reads `Resources/MFi/certificate.p7b` and `Resources/MFi/identity.pk8`. Git ignores both files, and Xcode includes them in the app bundle when present. Use credentials you are authorized to use. If you distribute a build, include only credentials you have explicit permission to redistribute.

## License and credits

CatLoc is licensed under **GNU Affero General Public License v3.0 only (AGPL-3.0-only)**. CatLoc combined Reloc, Locus, and LocalDevVPN on November 26, 2026. On December 2, 2026, it added a direct accessory connection and route, joystick, and location refresh features based on Reloc v1.0.7. [CatLoc license](LICENSE)

- **Reloc**, by Reukix, is licensed under AGPL-3.0-only. CatLoc adapts its accessory engine and Picture in Picture guidance. Distribution of modified versions requires preserving applicable notices and identifying changes and their dates. Binary distribution is subject to the corresponding source requirements in AGPL section 6. Section 13 applies where users interact with a modified version remotely over a network. [Reloc project and license notes](https://github.com/Reukix/Reloc)
- **Locus**, by ChrisMack32 and contributors, is licensed under MIT. CatLoc adapts its virtual location, joystick, and route features. The bundled `idevice` FFI also carries its own MIT notice. [Locus license](Licenses/Locus-MIT.txt) · [idevice license](https://github.com/jkcoxson/idevice/blob/master/LICENSE.txt)
- **LocalDevVPN**, by the SideStore Team, uses the StosVPN License. `CatLocTunnel` adapts its loopback implementation. Its attribution and redistribution conditions apply to that code. [LocalDevVPN project](https://github.com/jkcoxson/LocalDevVPN) · [StosVPN License](Licenses/LocalDevVPN.txt)

## ❤️ Support CatLoc

If CatLoc has been helpful to you, you can support ongoing development and maintenance of the public beta through Afdian.

Every contribution helps me keep CatLoc up to date. Thank you for your support!

**[☕ Sponsor CatLoc on Afdian](https://ifdian.net/a/iiranlin)**
