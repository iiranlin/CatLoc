import CoreLocation
import SwiftUI

struct LocationControls: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var feedback: CatLocFeedback
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var eventsExpanded = false

    let mode: LocationMode
    let selection: SavedPlace?
    let monitor: LiveCoreLocationMonitor
    let openPlaces: () -> Void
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
        if let selection {
            return String(format: "%.5f, %.5f", selection.latitude, selection.longitude)
        }
        return "在地图上选点"
    }

    private var accessoryTarget: TargetLocation? {
        selection.map {
            TargetLocation(latitude: $0.latitude, longitude: $0.longitude, altitude: $0.altitude ?? accessory.targetLocation.altitude)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            if mode == .virtual, virtual.joystickActive {
                JoystickPad { virtual.updateJoystick(vector: $0) }
                    .frame(width: 148, height: 148)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(status, systemImage: isRunning ? "dot.radiowaves.left.and.right" : mode.icon)
                        .font(.subheadline.weight(.semibold))
                    Text(coordinateLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    LiveSourceFlags(monitor: monitor)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                eventsDisclosure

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
                                virtual.pin = selection?.coordinate
                                virtual.startJoystick(pairing: pairing)
                            }
                        }
                    }

                    if mode == .virtual {
                        if virtual.hasActiveWork {
                            primary("停止定位", icon: "stop.fill", destructive: true) { virtual.stop() }
                        } else {
                            primary("开始定位", icon: "location.fill") {
                                guard let coordinate = selection?.coordinate else {
                                    virtual.lastError = "请先在地图选点或输入坐标。"
                                    return
                                }
                                virtual.teleport(to: coordinate, pairing: pairing)
                            }
                        }
                    } else if accessory.snapshot.isRunning {
                        if let target = accessoryTarget, target != accessory.targetLocation, accessory.snapshot.mode == .send {
                            primary("更新位置", icon: "location.fill") {
                                accessory.selectWGSLocation(target, name: selection?.name)
                                accessory.applyPendingLocationUpdate()
                            }
                            tool("stop.fill", title: "停止外设定位", action: stopAccessory)
                        } else {
                            primary("停止定位", icon: "stop.fill", destructive: true, action: stopAccessory)
                        }
                    } else {
                        primary("开始外设定位", icon: "location.fill") {
                            guard let target = accessoryTarget else {
                                feedback.show("请先在地图选点或输入坐标。")
                                return
                            }
                            accessory.selectWGSLocation(target, name: selection?.name)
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
            .simultaneousGesture(
                DragGesture(minimumDistance: 24).onEnded { gesture in
                    let translation = gesture.translation
                    guard abs(translation.height) > abs(translation.width) else { return }
                    setEventsExpanded(translation.height < 0)
                }
            )
        }
        .frame(maxWidth: 540)
        .disabled(devicePairing.isRunning)
    }

    private var eventsDisclosure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                setEventsExpanded(!eventsExpanded)
            } label: {
                Label(
                    eventsExpanded ? "下滑收起事件" : "上滑查看事件",
                    systemImage: eventsExpanded ? "chevron.down" : "chevron.up"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(eventsExpanded ? "收起最近事件" : "展开最近事件")

            if eventsExpanded {
                let events = mode == .virtual ? virtual.events : accessory.events
                if events.isEmpty {
                    Text("暂无事件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(events.suffix(3).reversed())) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(eventTitle(event))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(event.isError ? RelocTheme.crimson : .primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(event.timestamp, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func setEventsExpanded(_ expanded: Bool) {
        guard eventsExpanded != expanded else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            eventsExpanded = expanded
        }
    }

    private func eventTitle(_ event: ProtocolEvent) -> String {
        if mode == .virtual {
            return event.isError ? event.detail : event.name
        }
        switch event.name {
        case "session_started", "operation_failed": return event.detail
        case "pairing_auto_imported": return "已导入配对记录"
        case "connection_verified": return "设备连接已验证"
        case "connection_check_failed": return "设备连接验证失败"
        case "rppairing_connecting": return "正在连接外设"
        case "rppairing_service_connected": return "外设服务已连接"
        case "identification_accepted": return "外设识别成功"
        case "authentication_succeeded": return "外设认证成功"
        case "location_requested": return "系统请求外设定位"
        case "location_link_acknowledged": return "系统已确认定位数据"
        case "reconnecting": return "正在重连外设"
        case "stopped", "location_stopped": return "停止外设定位"
        case "finished": return "外设会话结束"
        case "error": return "外设连接失败"
        default: return event.name
        }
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


private struct LiveSourceFlags: View {
    @ObservedObject var monitor: LiveCoreLocationMonitor

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sample = freshSample(at: context.date)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    flag("虚拟", value: sample?.isSimulatedBySoftware)
                    flag("外设", value: sample?.isProducedByAccessory)
                    status(sample)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        flag("虚拟", value: sample?.isSimulatedBySoftware)
                        flag("外设", value: sample?.isProducedByAccessory)
                    }
                    status(sample)
                }
            }
        }
    }

    private func freshSample(at now: Date) -> LiveLocationTelemetry? {
        guard monitor.authorizationStatus == .authorizedAlways || monitor.authorizationStatus == .authorizedWhenInUse,
              let latest = monitor.latest,
              now.timeIntervalSince(latest.timestamp) <= 15 else { return nil }
        return latest
    }

    @ViewBuilder
    private func status(_ sample: LiveLocationTelemetry?) -> some View {
        if sample == nil {
            let denied = monitor.authorizationStatus == .denied || monitor.authorizationStatus == .restricted
            Text(denied ? "定位权限不足" : "等待最新定位")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func flag(_ title: String, value: Bool?) -> some View {
        let text = value.map { $0 ? "true" : "false" } ?? "未知"
        let tint = value.map { $0 ? RelocTheme.emerald : RelocTheme.crimson } ?? Color.secondary
        return Text("\(title) \(text)")
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.13), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }
}
