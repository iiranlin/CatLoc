import CoreLocation
import Foundation
import UIKit

enum MitmSessionPhase: Equatable {
    case idle
    case openingTunnel
    case active
    case stopping
    case failed(String)
}

@MainActor
final class MitmSessionCoordinator: ObservableObject {
    static let shared = MitmSessionCoordinator()

    @Published private(set) var phase: MitmSessionPhase = .idle
    @Published private(set) var isActive = false
    @Published private(set) var locationConfirmed = false
    @Published private(set) var needsLocationRefresh = false
    @Published private(set) var restoringRealLocation = false
    @Published private(set) var needsRestoreRefresh = false
    @Published private(set) var lastTarget: MitmTarget?
    @Published private(set) var selectedName = L("目标位置")
    @Published var message: String?
    @Published var successAlertTitle: String?
    @Published private(set) var events: [ProtocolEvent] = []

    let monitor = LiveCoreLocationMonitor()
    let tunnel = MitmTunnelController.shared

    private var currentTarget: MitmTarget?
    private var watchdogTask: Task<Void, Never>?
    private var restoreWatchdogTask: Task<Void, Never>?
    private var monitorPulseTask: Task<Void, Never>?
    private var restoreNoticeTask: Task<Void, Never>?

    var hasActiveWork: Bool {
        isActive || phase == .openingTunnel || phase == .stopping || restoringRealLocation
    }

    var statusLabel: String {
        switch phase {
        case .idle: return restoringRealLocation ? L("正在确认真实定位") : L("待开始")
        case .openingTunnel: return L("正在启动 MITM 隧道")
        case .active:
            if locationConfirmed { return L("系统已采用模拟位置") }
            return needsLocationRefresh ? L("等待刷新系统定位") : L("等待系统采用位置")
        case .stopping: return L("正在停止")
        case .failed(let reason): return reason
        }
    }

    func start(target: TargetLocation, name: String = L("目标位置")) {
        guard !hasActiveWork else { return }
        #if targetEnvironment(simulator)
        phase = .failed(L("启动 MITM 模拟需要真机 iPhone。"))
        #else
        guard MitmCompatibility.isVulnerable else {
            phase = .failed(MitmCompatibility.unsupportedMessage)
            return
        }
        guard MitmTunnelController.isBundled else {
            phase = .failed(L("当前安装包不包含 CatLocTunnel 扩展，无法启动 MITM 代理。"))
            return
        }
        cancelRestoreMonitoring()
        let proxyTarget = makeTarget(for: target)
        currentTarget = proxyTarget
        lastTarget = proxyTarget
        selectedName = name
        locationConfirmed = false
        needsLocationRefresh = false
        phase = .openingTunnel
        appendEvent("启动 MITM 隧道", detail: "\(proxyTarget.latitude), \(proxyTarget.longitude)", isError: false)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.tunnel.startMitm(target: proxyTarget)
            if ok {
                self.isActive = true
                self.phase = .active
                self.successAlertTitle = L("尽量在室内操作。请前往「设置」→「隐私与安全性」→「定位服务」，关闭定位服务，等待 10 秒后重新开启。然后打开地图验证定位是否生效。如果没有效果，可以重启手机后再试。")
                self.beginMonitoring()
                self.appendEvent("MITM 已连接", detail: "目标坐标已下发", isError: false)
            } else {
                self.isActive = false
                self.phase = .failed(self.tunnel.message ?? L("无法启动 MITM 本机隧道。"))
                self.appendEvent("MITM 启动失败", detail: self.tunnel.message ?? "未知错误", isError: true)
            }
        }
        #endif
    }

    func update(target: TargetLocation, name: String = L("目标位置")) {
        guard isActive else { return }
        let proxyTarget = makeTarget(for: target)
        currentTarget = proxyTarget
        lastTarget = proxyTarget
        selectedName = name
        tunnel.updateTarget(proxyTarget) { [weak self] in
            guard let self, self.isActive, self.currentTarget == proxyTarget else { return }
            self.successAlertTitle = L("尽量在室内操作。请前往「设置」→「隐私与安全性」→「定位服务」，关闭定位服务，等待 10 秒后重新开启。然后打开地图验证定位是否生效。如果没有效果，可以重启手机后再试。")
        }
        locationConfirmed = false
        needsLocationRefresh = false
        phase = .active
        appendEvent("更新目标坐标", detail: "\(proxyTarget.latitude), \(proxyTarget.longitude)", isError: false)
        scheduleWatchdog()
        monitor.pulseForAccessoryLock(requestSingleFix: true)
    }

    func stop() {
        if isActive || phase == .openingTunnel {
            phase = .stopping
            stopMonitoring()
            isActive = false
            tunnel.stopIfStartedForSession()
            phase = .idle
            appendEvent("停止 MITM 模拟", detail: "隧道已请求断开", isError: false)
            if let lastTarget {
                currentTarget = lastTarget
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, !self.isActive, self.lastTarget != nil else { return }
                    self.beginRestoreMonitoring()
                }
            }
            return
        }
        if case .failed = phase {
            tunnel.stopIfStartedForSession()
            phase = .idle
        }
    }

    func reset() {
        stop()
        cancelRestoreMonitoring()
    }

    func requestLocationRefresh() {
        if restoringRealLocation || needsRestoreRefresh {
            startAutoRefresh(mode: .restore)
        } else if isActive {
            startAutoRefresh(mode: .lock)
        }
    }

    private enum RefreshMode { case lock, restore }

    private func startAutoRefresh(mode: RefreshMode) {
        let until = Date().addingTimeInterval(mode == .lock ? 40 : 25)
        PairingPiPPresenter.locationRefresh.startSession(deadline: until)
        PairingPiPPresenter.locationRefresh.toggleLocationRefresh(monitor: monitor)
        monitorPulseTask?.cancel()
        monitorPulseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(mode == .lock ? 25 : 15)
            while Date() < deadline && !Task.isCancelled {
                self.monitor.pulseForAccessoryLock(requestSingleFix: true)
                try? await Task.sleep(for: .seconds(3))
                if mode == .lock, self.locationConfirmed { break }
                if mode == .restore, self.realLocationRestored { break }
            }
        }
    }

    private func beginMonitoring() {
        monitor.setBackgroundUpdates(true)
        monitor.requestAndStart()
        scheduleWatchdog()
    }

    private func stopMonitoring() {
        watchdogTask?.cancel()
        watchdogTask = nil
        monitor.stop()
    }

    private func scheduleWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, self.isActive, let target = self.currentTarget else { return }
            self.evaluateConfirmation(target)
            if !self.locationConfirmed {
                self.needsLocationRefresh = true
                self.appendEvent("等待系统采用位置", detail: "未在预期范围内确认目标坐标", isError: true)
            }
        }
    }

    private func evaluateConfirmation(_ target: MitmTarget) {
        guard let sample = monitor.freshSample() else { return }
        let expected = CLLocation(latitude: target.latitude, longitude: target.longitude)
        let actual = CLLocation(latitude: sample.latitude, longitude: sample.longitude)
        locationConfirmed = expected.distance(from: actual) <= 500
        if locationConfirmed {
            needsLocationRefresh = false
        }
    }

    private var realLocationRestored: Bool {
        guard let last = lastTarget, let sample = monitor.freshSample() else { return false }
        let expected = CLLocation(latitude: last.latitude, longitude: last.longitude)
        let actual = CLLocation(latitude: sample.latitude, longitude: sample.longitude)
        return expected.distance(from: actual) > 500
    }

    private func beginRestoreMonitoring() {
        restoringRealLocation = true
        needsRestoreRefresh = false
        monitor.setBackgroundUpdates(true)
        monitor.requestAndStart()
        restoreWatchdogTask?.cancel()
        restoreWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.restoringRealLocation else { return }
            if self.realLocationRestored {
                self.finishRestoreMonitoring()
            } else {
                self.needsRestoreRefresh = true
                self.appendEvent("真实定位尚未恢复", detail: "可点击刷新定位", isError: true)
            }
        }
    }

    private func finishRestoreMonitoring() {
        restoringRealLocation = false
        needsRestoreRefresh = false
        restoreWatchdogTask?.cancel()
        restoreWatchdogTask = nil
        monitor.stop()
    }

    private func cancelRestoreMonitoring() {
        restoreWatchdogTask?.cancel()
        restoreWatchdogTask = nil
        restoreNoticeTask?.cancel()
        restoreNoticeTask = nil
        restoringRealLocation = false
        needsRestoreRefresh = false
    }

    private func makeTarget(for target: TargetLocation) -> MitmTarget {
        return MitmTarget(
            latitude: target.latitude,
            longitude: target.longitude,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            altitude: target.altitude
        )
    }

    private func appendEvent(_ name: String, detail: String, isError: Bool) {
        events.append(ProtocolEvent(name: name, detail: detail, isError: isError))
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }
}
