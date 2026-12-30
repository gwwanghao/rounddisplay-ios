import Foundation

/// 导航出行方式：决定路线请求调用高德哪个 v5 路径规划接口。
/// rawValue 同时是接口名与持久化取值，改动要一起看 AmapDirectRouteProvider。
enum NavigationTravelMode: String, CaseIterable, Identifiable {
    case driving
    case walking
    case bicycling

    /// 与主题背景等设置同一前缀，存在 App 自己的 UserDefaults。
    static let storageKey = "squaredisplay.TravelMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .driving: return "驾车"
        case .walking: return "步行"
        case .bicycling: return "骑行"
        }
    }

    var symbolName: String {
        switch self {
        case .driving: return "car.fill"
        case .walking: return "figure.walk"
        case .bicycling: return "bicycle"
        }
    }

    var previewFooter: String {
        switch self {
        case .driving: return "高德驾车路线 · 预计时间会随路况变化"
        case .walking: return "高德步行路线 · 预计时间按步行速度估算"
        case .bicycling: return "高德骑行路线 · 预计时间按骑行速度估算"
        }
    }

    static var stored: NavigationTravelMode {
        get {
            NavigationTravelMode(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "")
                ?? .driving
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storageKey) }
    }
}
