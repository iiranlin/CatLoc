import CoreLocation
import SwiftUI
import UIKit

struct LocationControls: View {
    @EnvironmentObject private var virtual: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var tunnel: TunnelController
    @EnvironmentObject private var accessory: RelocViewModel
    @EnvironmentObject private var mitm: MitmSessionCoordinator
    @EnvironmentObject private var feedback: CatLocFeedback
    @ObservedObject private var devicePairing = DevicePairingCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var eventsExpanded = false
    @State private var showRefreshGuide = false
    @State private var showPaceEditor = false
    @State private var paceInput = ""

    let mode: LocationMode
    let selection: SavedPlace?
    @ObservedObject var monitor: LiveCoreLocationMonitor
    let openPlaces: () -> Void
    let stopAccessory: () -> Void

    private var status: String {
        if mode == .virtual { return virtual.status.label }
        if mode == .mitm { return mitm.statusLabel }
        if !accessory.snapshot.isRunning {
            return accessory.snapshot.lastError == nil ? L("待开始") : L("连接中断")
        }
        if accessory.snapshot.mode == .probe { return L("正在检测外设") }
        if accessory.snapshot.packetsAcknowledged > 0 {
            let sample = monitor.freshSample(since: accessory.sessionStartedAt ?? .distantPast)
            return sample?.isProducedByAccessory == true ? L("系统已采用外设位置") : L("等待系统采用外设位置")
        }
        return L("正在连接外设")
    }

    private var isRunning: Bool {
        switch mode {
        case .virtual: return virtual.isSpoofing
        case .accessory: return accessory.snapshot.isRunning
        case .mitm: return mitm.isActive
        }
    }

    private var coordinateLabel: String {
        if let selection {
            return String(format: "%.5f, %.5f", selection.latitude, selection.longitude)
        }
        return L("在地图上选点")
    }

    private var accessoryTarget: TargetLocation? {
        selection.map {
            TargetLocation(latitude: $0.latitude, longitude: $0.longitude, altitude: $0.altitude ?? accessory.currentTarget.altitude)
        }
    }

    private var accessorySessionStart: Date? {
        guard mode == .accessory,
              accessory.snapshot.isRunning,
              accessory.snapshot.mode == .send else { return nil }
        return accessory.sessionStartedAt
    }

    var body: some View {
        VStack(spacing: 10) {
            if mode == .virtual, virtual.joystickActive {
                JoystickPad { virtual.updateJoystick(vector: $0) }
                    .frame(width: 148, height: 148)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if mode == .accessory, accessory.joystickActive {
                VStack(alignment: .trailing, spacing: 4) {
                    JoystickPad(accent: mode.accent, onChange: accessory.updateJoystick)
                        .frame(width: 148, height: 148)
                    Button(accessory.cruiseLocked ? L("解除巡航") : L("锁定航向"), systemImage: accessory.cruiseLocked ? "lock.open" : "lock") {
                        accessory.toggleCruise()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(status, systemImage: isRunning ? "dot.radiowaves.left.and.right" : mode.icon)
                        .font(.subheadline.weight(.semibold))
                    Text(coordinateLabel)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    LiveSourceFlags(
                        monitor: monitor,
                        accessorySessionStartedAt: accessorySessionStart,
                        openRefreshGuide: { showRefreshGuide = true }
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                eventsDisclosure

                travelModes
                if mode == .accessory {
                    HStack {
                        Button {
                            paceInput = accessory.motionPaceText
                            showPaceEditor = true
                        } label: {
                            Label("\(accessory.motionPaceText) 分/公里", systemImage: "speedometer")
                                .font(.caption.weight(.semibold))
                        }
                        .accessibilityHint("自定义配速")
                        if let distance = accessory.routeDistance {
                            Spacer()
                            let distanceText = String(format: L("%.2f 公里"), distance / 1_000)
                            Text(distanceText)
                                .font(.caption.monospacedDigit())
                                .accessibilityLabel("路线已行进里程")
                        }
                    }
                }

                HStack(spacing: 8) {
                    tool("star", title: L("收藏与最近使用"), action: openPlaces)
                    if mode == .virtual {
                        tool(
                            virtual.joystickActive ? "gamecontroller.fill" : "gamecontroller",
                            title: virtual.joystickActive ? L("关闭摇杆") : L("开启摇杆")
                        ) {
                            if virtual.joystickActive {
                                virtual.stopJoystick()
                            } else {
                                virtual.pin = selection?.coordinate
                                virtual.startJoystick(pairing: pairing, tunnel: tunnel)
                            }
                        }
                    } else if mode == .mitm {
                        tool("network", title: L("MITM 隧道状态")) { feedback.show(mitm.tunnel.title) }
                    } else if accessory.routeDistance != nil {
                        tool("pause.circle", title: L("结束路线移动")) { accessory.stopMotion() }
                    } else {
                        tool(
                            accessory.joystickActive ? "gamecontroller.fill" : "gamecontroller",
                            title: accessory.joystickActive ? L("关闭外设摇杆") : L("开启外设摇杆")
                        ) {
                            if accessory.joystickActive {
                                accessory.stopMotion()
                            } else {
                                accessory.startJoystick(at: accessoryTarget)
                            }
                        }
                    }

                    if mode == .virtual {
                        if virtual.hasActiveWork {
                            primary(L("停止定位"), icon: "stop.fill", destructive: true) { virtual.stop() }
                        } else {
                            primary(L("开始定位"), icon: "location.fill") {
                                virtual.teleport(to: selection?.coordinate, pairing: pairing, tunnel: tunnel)
                            }
                        }
                    } else if mode == .mitm {
                        if mitm.isActive {
                            if let target = accessoryTarget,
                               mitm.lastTarget.map({ $0.latitude != target.latitude || $0.longitude != target.longitude || $0.altitude != target.altitude }) ?? true {
                                primary(L("更新位置"), icon: "location.fill") {
                                    mitm.update(target: target, name: selection?.name ?? L("目标位置"))
                                }
                                tool("stop.fill", title: L("停止 MITM 定位")) { mitm.stop() }
                            } else {
                                primary(L("停止定位"), icon: "stop.fill", destructive: true) { mitm.stop() }
                            }
                        } else {
                            primary(L("开始 MITM 定位"), icon: "shield.lefthalf.filled") {
                                guard let target = accessoryTarget else {
                                    feedback.show(L("请先在地图选点或输入坐标。"))
                                    return
                                }
                                mitm.start(target: target, name: selection?.name ?? L("目标位置"))
                            }
                        }
                    } else if accessory.snapshot.isRunning {
                        if let target = accessoryTarget, target != accessory.currentTarget, accessory.snapshot.mode == .send {
                            primary(L("更新位置"), icon: "location.fill") {
                                accessory.selectWGSLocation(target, name: selection?.name)
                                accessory.applyPendingLocationUpdate()
                            }
                            tool("stop.fill", title: L("停止外设定位"), action: stopAccessory)
                        } else {
                            primary(L("停止定位"), icon: "stop.fill", destructive: true, action: stopAccessory)
                        }
                    } else {
                        primary(L("开始外设定位"), icon: "location.fill") {
                            guard let target = accessoryTarget else {
                                feedback.show(L("请先在地图选点或输入坐标。"))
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
        .sheet(isPresented: $showRefreshGuide, onDismiss: PairingPiPPresenter.locationRefresh.teardown) {
            AccessoryLocationRefreshGuide(monitor: monitor)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: accessory.snapshot.isRunning) { _, running in
            if !running { showRefreshGuide = false }
        }
        .alert("自定义配速", isPresented: $showPaceEditor) {
            TextField("例如 6:30", text: $paceInput)
                .keyboardType(.numbersAndPunctuation)
            Button("使用预设") { accessory.customPaceSeconds = nil }
            Button("取消", role: .cancel) {}
            Button("保存", action: savePace)
        } message: {
            Text("输入每公里用时，格式为分:秒。")
        }
    }

    private var eventsDisclosure: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                setEventsExpanded(!eventsExpanded)
            } label: {
                Label(
                    eventsExpanded ? L("下滑收起事件") : L("上滑查看事件"),
                    systemImage: eventsExpanded ? "chevron.down" : "chevron.up"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(eventsExpanded ? L("收起最近事件") : L("展开最近事件"))

            if eventsExpanded {
                let events = mode == .virtual ? virtual.events : (mode == .mitm ? mitm.events : accessory.events)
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
        if mode == .virtual || mode == .mitm {
            return event.isError ? event.detail : event.name
        }
        switch event.name {
        case "session_started", "operation_failed": return event.detail
        case "pairing_auto_imported": return L("已导入配对记录")
        case "connection_verified": return L("设备连接已验证")
        case "connection_check_failed": return L("设备连接验证失败")
        case "rppairing_connecting": return L("正在连接外设")
        case "rppairing_service_connected": return L("外设服务已连接")
        case "identification_accepted": return L("外设识别成功")
        case "authentication_succeeded": return L("外设认证成功")
        case "location_requested": return L("系统请求外设定位")
        case "location_link_acknowledged": return L("外设通道已收到定位数据")
        case "route_completed": return event.detail
        case "reconnecting": return L("正在重连外设")
        case "stopped", "location_stopped": return L("停止外设定位")
        case "finished": return L("外设会话结束")
        case "error": return L("外设连接失败")
        default: return event.name
        }
    }

    private var travelModes: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { type in
                let selected = mode == .virtual ? type == virtual.travelMode : (mode == .mitm ? type == accessory.travelMode : type == accessory.travelMode && accessory.customPaceSeconds == nil)
                Button {
                    if mode == .virtual {
                        virtual.travelMode = type
                    } else {
                        accessory.travelMode = type
                    }
                } label: {
                    Image(systemName: type.icon)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? .white : .primary)
                        .background(selected ? AnyShapeStyle(mode == .virtual ? LocusTheme.ink : (mode == .mitm ? LocusTheme.accentSecondary : RelocTheme.accentDeep)) : AnyShapeStyle(.quaternary), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(type.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func savePace() {
        let parts = paceInput.replacingOccurrences(of: "：", with: ":")
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), let seconds = Int(parts[1]),
              (0...60).contains(minutes), (0...59).contains(seconds),
              (30...3_600).contains(minutes * 60 + seconds) else {
            feedback.show(L("请输入 0:30 至 60:00 之间的配速。"))
            return
        }
        accessory.customPaceSeconds = minutes * 60 + seconds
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
                .background(destructive ? LocusTheme.danger : (mode == .virtual ? LocusTheme.ink : (mode == .mitm ? LocusTheme.accentSecondary : RelocTheme.accentDeep)), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}


private struct LiveSourceFlags: View {
    @ObservedObject var monitor: LiveCoreLocationMonitor
    let accessorySessionStartedAt: Date?
    let openRefreshGuide: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let sample = monitor.freshSample(at: context.date)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        flag(L("虚拟"), value: sample?.isSimulatedBySoftware)
                        flag(L("外设"), value: sample?.isProducedByAccessory)
                        status(sample)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            flag(L("虚拟"), value: sample?.isSimulatedBySoftware)
                            flag(L("外设"), value: sample?.isProducedByAccessory)
                        }
                        status(sample)
                    }
                }
                if let startedAt = accessorySessionStartedAt, let sample,
                   sample.timestamp >= startedAt, context.date.timeIntervalSince(startedAt) >= 5,
                   sample.isProducedByAccessory == false {
                    Button("刷新定位服务", systemImage: "location.circle") {
                        openRefreshGuide()
                    }
                    .buttonStyle(.bordered)
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder
    private func status(_ sample: LiveLocationTelemetry?) -> some View {
        if sample == nil {
            let denied = monitor.authorizationStatus == .denied || monitor.authorizationStatus == .restricted
            Text(denied ? L("定位权限不足") : L("等待最新定位"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func flag(_ title: String, value: Bool?) -> some View {
        let text = value.map { $0 ? "true" : "false" } ?? L("未知")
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

private struct AccessoryLocationRefreshGuide: View {
    @ObservedObject var monitor: LiveCoreLocationMonitor
    @ObservedObject private var floatingGuide = PairingPiPPresenter.locationRefresh
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("系统当前仍在使用本机定位。保持 CatLoc 的外设会话运行，再按以下步骤重新检查。")
                    Label("在系统设置中打开「隐私与安全性 → 定位服务」。", systemImage: "1.circle")
                    Label("关闭「定位服务」，等待 7 秒后重新开启。", systemImage: "2.circle")
                    Label("返回 CatLoc，查看「外设」是否变为 true。", systemImage: "3.circle")
                }
                Section {
                    if floatingGuide.isSupported {
                        Button(floatingGuide.isActive ? L("关闭画中画提示") : L("显示画中画提示"), systemImage: "pip") {
                            floatingGuide.toggleLocationRefresh(monitor: monitor)
                        }
                    }
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        Button("打开 CatLoc 设置", systemImage: "gearshape") { openURL(settings) }
                    }
                    Button("重新读取定位", systemImage: "location.circle") {
                        monitor.requestAndStart()
                        dismiss()
                    }
                }
            }
            .navigationTitle("刷新定位服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
