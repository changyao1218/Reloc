import CoreLocation
import Foundation

/// 冷卻時間表：距離（公里）→ 冷卻時間（分鐘）。
/// 表上標「<」的值一律取上限，寧可多等一點。
public enum CooldownTable {
    public struct Row: Identifiable, Sendable {
        public let km: Double
        public let minutes: Double
        public var id: Double { km }
    }

    public static let rows: [Row] = [
        Row(km: 1, minutes: 1),
        Row(km: 2, minutes: 1),
        Row(km: 3, minutes: 2),
        Row(km: 5, minutes: 2),
        Row(km: 7, minutes: 5),
        Row(km: 9, minutes: 7),
        Row(km: 10, minutes: 7),
        Row(km: 12, minutes: 8),
        Row(km: 18, minutes: 10),
        Row(km: 26, minutes: 15),
        Row(km: 42, minutes: 19),
        Row(km: 65, minutes: 22),
        Row(km: 76, minutes: 25),
        Row(km: 81, minutes: 25),
        Row(km: 100, minutes: 35),
        Row(km: 220, minutes: 40),
        Row(km: 250, minutes: 45),
        Row(km: 350, minutes: 51),
        Row(km: 375, minutes: 54),
        Row(km: 460, minutes: 62),
        Row(km: 500, minutes: 65),
        Row(km: 565, minutes: 69),
        Row(km: 700, minutes: 78),
        Row(km: 800, minutes: 84),
        Row(km: 900, minutes: 92),
        Row(km: 1000, minutes: 99),
        Row(km: 1100, minutes: 107),
        Row(km: 1200, minutes: 114),
        Row(km: 1300, minutes: 117),
        Row(km: 1350, minutes: 120),
    ]

    /// 依距離查表：取「距離 ≥ 輸入值」的第一列（向上取，保守）。超過 1350 km 一律 120 分鐘。
    public static func minutes(forKm km: Double) -> Double {
        guard km.isFinite, km > 0.05 else { return 0 }
        for row in rows where km <= row.km {
            return row.minutes
        }
        return 120
    }

    public static func seconds(forKm km: Double) -> TimeInterval {
        minutes(forKm: km) * 60
    }
}

/// 記錄「上一次動作」的位置與時間，算出移動到新位置前還要等多久。（只在主執行緒的 UI 使用）
public final class CooldownTimer: ObservableObject {
    public static let shared = CooldownTimer()

    public struct ActionRecord: Codable, Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public var date: Date
    }

    @Published public private(set) var lastAction: ActionRecord?

    private let defaultsKey = "reloc.cooldown.lastAction"

    private init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let rec = try? JSONDecoder().decode(ActionRecord.self, from: data) {
            lastAction = rec
        }
    }

    /// 在指定位置記下一次動作（時間 = 現在）。
    public func recordAction(latitude: Double, longitude: Double, at date: Date = Date()) {
        let rec = ActionRecord(latitude: latitude, longitude: longitude, date: date)
        lastAction = rec
        if let data = try? JSONEncoder().encode(rec) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    public func clear() {
        lastAction = nil
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// 上一次動作位置到目標的距離（公里）。
    public func distanceKm(toLatitude lat: Double, longitude lon: Double) -> Double? {
        guard let rec = lastAction else { return nil }
        let a = CLLocation(latitude: rec.latitude, longitude: rec.longitude)
        let b = CLLocation(latitude: lat, longitude: lon)
        return a.distance(from: b) / 1000.0
    }

    /// 移動到目標可以開始動作的時間點；沒有紀錄時回傳 nil。
    public func readyDate(toLatitude lat: Double, longitude lon: Double) -> Date? {
        guard let rec = lastAction, let km = distanceKm(toLatitude: lat, longitude: lon) else { return nil }
        return rec.date.addingTimeInterval(CooldownTable.seconds(forKm: km))
    }

    /// 還要等幾秒（≤ 0 代表已可行動）。
    public func remainingSeconds(toLatitude lat: Double, longitude lon: Double, now: Date = Date()) -> TimeInterval? {
        readyDate(toLatitude: lat, longitude: lon).map { $0.timeIntervalSince(now) }
    }

    public static func format(seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
}
