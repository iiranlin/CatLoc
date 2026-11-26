import SwiftUI

struct LocationControls: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var tunnel: TunnelController
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared

    let mode: LocationMode
    let openPlaces: () -> Void
    let openDiagnostics: () -> Void
    let openSettings: () -> Void
    let stopAccessory: () -> Void

    private var status: String {
        if mode == .virtual { return virtual.status.label }
        if !accessory.snapshot.isRunning {
            return accessory.snapshot.lastError == nil ? "待开始" : "连接中断"
        }
        if accessory.snapshot.mode == .probe { return "正在检测外设" }
        if accessory.snapshot.packetsAcknowledged > 0 { return "外设定位运行中" }
        return "正在连接外设"
    }

    private var isRunning: Bool {
        mode == .virtual ? virtual.isSpoofing : accessory.snapshot.isRunning
    }

    private var coordinateLabel: String {
        if mode == .accessory {
            let location = accessory.inspectedLocation
            return String(format: "%.5f, %.5f", location.latitude, location.longitude)
        }
        if let coordinate = virtual.pin {
            return String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
        }
        return "在地图上选点"
    }

    var body: some View {
        VStack(spacing: 10) {
            if mode == .virtual, virtual.joystickActive {
                JoystickPad { virtual.updateJoystick(vector: $0) }
                    .frame(width: 148, height: 148)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(status, systemImage: isRunning ? "dot.radiowaves.left.and.right" : mode.icon)
                            .font(.subheadline.weight(.semibold))
                        Text(coordinateLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button(action: openSettings) {
                        Label(tunnel.title, systemImage: tunnel.isConnected ? "checkmark.shield.fill" : "network")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tunnel.isConnected ? .primary : .secondary)
                            .multilineTextAlignment(.trailing)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }

                if mode == .virtual { travelModes }

                HStack(spacing: 8) {
                    tool("star", title: "收藏与最近使用", action: openPlaces)
                    if mode == .virtual {
                        tool(
                            virtual.joystickActive ? "gamecontroller.fill" : "gamecontroller",
                            title: virtual.joystickActive ? "关闭摇杆" : "开启摇杆"
                        ) {
                            if virtual.joystickActive {
                                virtual.stopJoystick()
                            } else {
                                virtual.startJoystick(pairing: pairing)
                            }
                        }
                    } else {
                        tool("waveform.path.ecg", title: "实测与日志", action: openDiagnostics)
                    }

                    if mode == .virtual {
                        if virtual.hasActiveWork {
                            primary("停止定位", icon: "stop.fill", destructive: true) { virtual.stop() }
                        } else {
                            primary("开始定位", icon: "location.fill") {
                                guard let coordinate = virtual.pin else {
                                    virtual.lastError = "请先在地图选点或输入坐标。"
                                    return
                                }
                                virtual.teleport(to: coordinate, pairing: pairing)
                            }
                        }
                    } else if accessory.snapshot.isRunning {
                        if accessory.pendingLocation != nil, accessory.snapshot.mode == .send {
                            primary("更新位置", icon: "location.fill") {
                                accessory.applyPendingLocationUpdate()
                            }
                            tool("stop.fill", title: "停止外设定位", action: stopAccessory)
                        } else {
                            primary("停止定位", icon: "stop.fill", destructive: true, action: stopAccessory)
                        }
                    } else {
                        primary("开始外设定位", icon: "location.fill") {
                            accessory.start(mode: .send)
                        }
                    }
                }
            }
            .padding(14)
            .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.12), radius: 15, y: 6)
        }
        .frame(maxWidth: 540)
        .disabled(devicePairing.isRunning)
    }

    private var travelModes: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { type in
                let selected = type == virtual.travelMode
                Button {
                    virtual.travelMode = type
                } label: {
                    Image(systemName: type.icon)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? .white : .primary)
                        .background(selected ? AnyShapeStyle(LocusTheme.ink) : AnyShapeStyle(.quaternary), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(type.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func tool(_ icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.quaternary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func primary(_ title: String, icon: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(.white)
                .background(destructive ? LocusTheme.danger : (mode == .virtual ? LocusTheme.ink : RelocTheme.accentDeep), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
