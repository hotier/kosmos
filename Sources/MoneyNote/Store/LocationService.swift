import Foundation
import CoreLocation
import MapKit

/// 手机定位 → 地址字符串（「记录地点」用）。
/// 遵循 NotificationManager 的规范：权限在使用时按需请求，不启动即弹。
/// 用法：await LocationService.shared.currentPlaceName() -> String?（失败/无权限返回 nil）。
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private override init() {
        super.init()
        manager.delegate = self
    }

    private let manager = CLLocationManager()
    private var continuations: [UUID: CheckedContinuation<CLLocation?, Never>] = [:]
    private var authWaiters: [CheckedContinuation<CLAuthorizationStatus, Never>] = []

    private var isAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: return true
        default: return false
        }
    }

    /// 仅在设置开启时取一次当前位置，供各类记账入口共用。
    func currentPlaceNameIfEnabled(_ enabled: Bool) async -> String? {
        guard enabled else { return nil }
        return await currentPlaceName()
    }

    /// 取当前位置的「地名」文本（反地理编码后的 name / 街道）。失败返回 nil。
    /// 首次调用会按需弹权限请求；用户拒绝则直接 nil。
    func currentPlaceName() async -> String? {
        // 1) 已授权 → 直接取位置
        if isAuthorized { return await fetchPlace() }
        // 2) 未决定 → 请求
        if manager.authorizationStatus == .notDetermined {
            let status = await requestAuthorization()
            guard status == .authorizedWhenInUse || status == .authorizedAlways else { return nil }
            return await fetchPlace()
        }
        // 3) 被拒/受限 → 不给
        return nil
    }

    private func requestAuthorization() async -> CLAuthorizationStatus {
        await withCheckedContinuation { cont in
            authWaiters.append(cont)
            manager.requestWhenInUseAuthorization()
        }
    }

    /// 请求单次位置 → 反地理编码成地名。
    private func fetchPlace() async -> String? {
        let loc = await requestOneLocation()
        guard let loc else { return nil }
        guard let request = MKReverseGeocodingRequest(location: loc) else { return nil }
        let items = (try? await request.mapItems) ?? []
        guard let item = items.first else { return nil }
        // 优先 name（POI 名）→ 短地址 → 完整地址
        if let n = item.name, !n.isEmpty { return n }
        if let addr = item.address {
            if let s = addr.shortAddress, !s.isEmpty { return s }
            if !addr.fullAddress.isEmpty { return addr.fullAddress }
        }
        return nil
    }

    private func requestOneLocation() async -> CLLocation? {
        await withCheckedContinuation { cont in
            let id = UUID()
            continuations[id] = cont
            manager.requestLocation()
            // 超时保护：3 秒没回调就返回 nil（避免 continuation 永久挂起）
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                if let pending = continuations.removeValue(forKey: id) {
                    pending.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - CLLocationManagerDelegate
    // CoreLocation 回调在主线程 → 用 assumeIsolated 回到 MainActor 上安全访问状态。
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            let waiters = authWaiters
            authWaiters = []
            waiters.forEach { $0.resume(returning: status) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        MainActor.assumeIsolated {
            let all = continuations.values
            continuations = [:]
            all.forEach { $0.resume(returning: loc) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            let all = continuations.values
            continuations = [:]
            all.forEach { $0.resume(returning: nil) }
        }
    }
}
