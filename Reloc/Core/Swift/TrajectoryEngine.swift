import CoreLocation
import Foundation
import MapKit

// MARK: - Control Mode & Route Models

public enum LocationControlMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case fixed
    /// 前往模式：點地圖選目的地，從目前位置移動過去（貼路或直線），中止或到達後停在原地。
    case goTo
    /// 多點前往：在地圖上依序點多個圖釘（或叫出收藏路線），照順序一路走過去。
    case multiGoTo
    case route
    case joystick

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fixed: return L10n.tr("mode.fixed")
        case .goTo: return L10n.tr("mode.goto")
        case .multiGoTo: return L10n.tr("mode.multigoto")
        case .route: return L10n.tr("mode.route")
        case .joystick: return L10n.tr("mode.joystick")
        }
    }

    /// 空字串代表不顯示圖示。
    public var systemImage: String {
        switch self {
        case .fixed: return "mappin.circle.fill"
        case .goTo: return "figure.walk"
        case .multiGoTo: return "signpost.right.fill"
        case .route: return "point.filled.topleft.down.curvedto.point.bottomright.up"
        case .joystick: return "gamecontroller.fill"
        }
    }
}

/// 前往模式的路徑方式。
public enum GoToPathMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case road
    case straight

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .road: return L10n.tr("goto.path.road")
        case .straight: return L10n.tr("goto.path.straight")
        }
    }
}

/// 前往模式目前的狀態。
public enum GoToPhase: Equatable, Sendable {
    /// 停在原地，等待下一個目的地。
    case idle
    /// 正在計算貼路路線。
    case planning
    /// 正在移動中。
    case moving
}

public enum RouteStopGoalKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case none
    case distance
    case laps

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return L10n.tr("route.goal.none")
        case .distance: return L10n.tr("route.goal.distance")
        case .laps: return L10n.tr("route.goal.laps")
        }
    }

    public var systemImage: String {
        switch self {
        case .none: return "infinity"
        case .distance: return "ruler"
        case .laps: return "repeat"
        }
    }
}

public enum RouteCreationMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case road
    case freehand

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .road: return L10n.tr("route.creation.road")
        case .freehand: return L10n.tr("route.creation.freehand")
        }
    }

    public var systemImage: String {
        switch self {
        case .road: return "point.filled.topleft.down.curvedto.point.bottomright.up"
        case .freehand: return "scribble.variable"
        }
    }
}

public enum RouteTransportPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case walking
    case running
    case cycling
    case driving

    public var id: String { rawValue }

    /// 畫面上可以選的交通方式：步行和跑步合併成「步行」（速度 2–30 km/h 自己調），跑步保留給舊資料用。
    public static var selectableCases: [RouteTransportPreset] {
        [.walking, .cycling, .driving]
    }

    public var title: String {
        switch self {
        case .walking: return L10n.tr("route.preset.walking")
        case .running: return L10n.tr("route.preset.running")
        case .cycling: return L10n.tr("route.preset.cycling")
        case .driving: return L10n.tr("route.preset.driving")
        }
    }

    public var systemImage: String {
        switch self {
        case .walking: return "figure.walk"
        case .running: return "figure.run"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        }
    }

    /// Default cruising speed in meters per second.
    public var defaultSpeedMps: Double {
        switch self {
        case .walking: return 1.4      // ~5.0 km/h
        case .running: return 3.0      // ~10.8 km/h (~5'33"/km)
        case .cycling: return 5.5      // ~19.8 km/h
        case .driving: return 13.9     // ~50.0 km/h
        }
    }

    public var usesPaceControl: Bool {
        self == .walking || self == .running
    }

    /// Supported pace slider bounds in seconds/km (walking & running).
    public var paceRangeSecondsPerKm: ClosedRange<Double> {
        switch self {
        case .walking: return 120.0...1800.0   // 2'00"/km .. 30'00"/km（2–30 km/h，跟跑步合併）
        case .running: return 120.0...720.0    // 2'00"/km .. 12'00"/km
        case .cycling: return 50.0...660.0
        case .driving: return 22.0...500.0
        }
    }

    public var speedRangeMps: ClosedRange<Double> {
        switch self {
        case .walking: return 0.5...8.5
        case .running: return 1.4...8.5
        case .cycling: return 1.5...20.0
        case .driving: return 2.0...45.0
        }
    }

    public var speedRangeKmh: ClosedRange<Double> {
        switch self {
        case .walking: return 2.0...30.0
        case .running: return 5.0...30.0
        case .cycling: return 5.0...72.0
        case .driving: return 10.0...160.0
        }
    }

    public var speedStepKmh: Double {
        switch self {
        case .walking, .running: return 0.5
        case .cycling: return 1.0
        case .driving: return 2.0
        }
    }

    public var quickPacePresetsSeconds: [Int] {
        switch self {
        case .walking: return [240, 300, 360, 480, 600, 720, 900]
        case .running: return [240, 270, 300, 330, 360, 390, 420, 480]
        case .cycling, .driving: return []
        }
    }

    public var quickSpeedPresetsKmh: [Double] {
        switch self {
        case .walking, .running: return []
        case .cycling: return [12, 16, 20, 25, 30, 36]
        case .driving: return [30, 50, 60, 80, 100, 120]
        }
    }

    public var speedStepMps: Double {
        switch self {
        case .walking, .running: return 0.1
        case .cycling: return 0.5
        case .driving: return 1.0
        }
    }

    /// Realistic pace variation fraction (±%).
    public var paceVarianceFraction: Double {
        switch self {
        case .walking: return 0.08
        case .running: return 0.06
        case .cycling: return 0.07
        case .driving: return 0.05
        }
    }

    /// Minimum speed multiplier on sharp corners (≥ 90° turn).
    public var sharpTurnSpeedFactor: Double {
        switch self {
        case .walking: return 0.60
        case .running: return 0.55
        case .cycling: return 0.45
        case .driving: return 0.35
        }
    }

    /// Physically plausible acceleration/deceleration bound (m/s²).
    public var maxAccelerationMps2: Double {
        switch self {
        case .walking: return 1.0
        case .running: return 1.5
        case .cycling: return 2.2
        case .driving: return 3.5
        }
    }

    /// Subtle lateral GPS meander amplitude (meters) perpendicular to heading.
    public var lateralDriftMeters: Double {
        switch self {
        case .walking: return 0.45
        case .running: return 0.55
        case .cycling: return 0.45
        case .driving: return 0.30
        }
    }

    /// Primary `MKDirectionsTransportType` (iOS 16+ compatible).
    public var directionsTransportType: MKDirectionsTransportType {
        switch self {
        case .walking, .running, .cycling:
            return .walking
        case .driving:
            return .automobile
        }
    }

    /// Whether changing between two presets requires re-querying road geometry.
    public func hasSameRoadTopology(as other: RouteTransportPreset) -> Bool {
        self.directionsTransportType == other.directionsTransportType
    }
}

public enum RouteLoopMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case once
    case roundTrip
    case loop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .once: return L10n.tr("route.loop.once")
        case .roundTrip: return L10n.tr("route.loop.round_trip")
        case .loop: return L10n.tr("route.loop.closed")
        }
    }

    public var systemImage: String {
        switch self {
        case .once: return "flag.checkered"
        case .roundTrip: return "arrow.left.arrow.right"
        case .loop: return "repeat"
        }
    }
}

public struct RoutePoint: Codable, Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double

    public init(latitude: Double, longitude: Double, altitude: Double = 10.0) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public struct RouteWaypoint: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double

    public init(
        id: UUID = UUID(),
        name: String,
        latitude: Double,
        longitude: Double,
        altitude: Double = 10.0
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public var routePoint: RoutePoint {
        RoutePoint(latitude: latitude, longitude: longitude, altitude: altitude)
    }
}

public struct SavedRoute: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var waypoints: [RouteWaypoint]
    public var points: [RoutePoint]
    public var preset: RouteTransportPreset
    public var speedMetersPerSecond: Double
    public var loopMode: RouteLoopMode
    public var totalDistanceMeters: Double
    public var isFreehand: Bool
    public var targetDistanceMeters: Double?
    public var targetLaps: Int?
    public var createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case id, name, waypoints, points, preset, speedMetersPerSecond, loopMode, totalDistanceMeters, isFreehand, targetDistanceMeters, targetLaps, createdAt
    }

    public init(
        id: UUID = UUID(),
        name: String,
        waypoints: [RouteWaypoint],
        points: [RoutePoint],
        preset: RouteTransportPreset,
        speedMetersPerSecond: Double,
        loopMode: RouteLoopMode,
        totalDistanceMeters: Double,
        isFreehand: Bool = false,
        targetDistanceMeters: Double? = nil,
        targetLaps: Int? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.waypoints = waypoints
        self.points = points
        self.preset = preset
        self.speedMetersPerSecond = speedMetersPerSecond
        self.loopMode = loopMode
        self.totalDistanceMeters = totalDistanceMeters
        self.isFreehand = isFreehand
        self.targetDistanceMeters = targetDistanceMeters
        self.targetLaps = targetLaps
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.waypoints = try c.decode([RouteWaypoint].self, forKey: .waypoints)
        self.points = try c.decode([RoutePoint].self, forKey: .points)
        self.preset = try c.decode(RouteTransportPreset.self, forKey: .preset)
        self.speedMetersPerSecond = try c.decode(Double.self, forKey: .speedMetersPerSecond)
        self.loopMode = try c.decode(RouteLoopMode.self, forKey: .loopMode)
        self.totalDistanceMeters = try c.decode(Double.self, forKey: .totalDistanceMeters)
        self.isFreehand = try c.decodeIfPresent(Bool.self, forKey: .isFreehand) ?? false
        self.targetDistanceMeters = try c.decodeIfPresent(Double.self, forKey: .targetDistanceMeters)
        self.targetLaps = try c.decodeIfPresent(Int.self, forKey: .targetLaps)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
    }
}

public struct TrajectoryProgress: Equatable, Sendable {
    public var currentLocation: TargetLocation
    public var traveledMeters: Double
    public var cumulativeTraveledMeters: Double
    public var totalDistanceMeters: Double
    public var targetTotalDistanceMeters: Double?
    public var targetLaps: Int?
    public var progress: Double
    public var currentSpeedMps: Double
    public var bearingDegrees: Double
    public var lapCount: Int
    public var isPaused: Bool
    public var isBriefStopping: Bool
    public var isWaitingForStartLock: Bool
    public var isCompleted: Bool
    public var isReversing: Bool
    /// 路段編號：前往模式每次換新目的地或中止都會加一，用來忽略舊路段遲到的進度回報。
    public var legIndex: Int

    public init(
        currentLocation: TargetLocation,
        traveledMeters: Double = 0,
        cumulativeTraveledMeters: Double = 0,
        totalDistanceMeters: Double = 0,
        targetTotalDistanceMeters: Double? = nil,
        targetLaps: Int? = nil,
        progress: Double = 0,
        currentSpeedMps: Double = 0,
        bearingDegrees: Double = 0,
        lapCount: Int = 1,
        isPaused: Bool = false,
        isBriefStopping: Bool = false,
        isWaitingForStartLock: Bool = true,
        isCompleted: Bool = false,
        isReversing: Bool = false,
        legIndex: Int = 0
    ) {
        self.currentLocation = currentLocation
        self.traveledMeters = traveledMeters
        self.cumulativeTraveledMeters = cumulativeTraveledMeters
        self.totalDistanceMeters = totalDistanceMeters
        self.targetTotalDistanceMeters = targetTotalDistanceMeters
        self.targetLaps = targetLaps
        self.progress = progress
        self.currentSpeedMps = currentSpeedMps
        self.bearingDegrees = bearingDegrees
        self.lapCount = lapCount
        self.isPaused = isPaused
        self.isBriefStopping = isBriefStopping
        self.isWaitingForStartLock = isWaitingForStartLock
        self.isCompleted = isCompleted
        self.isReversing = isReversing
        self.legIndex = legIndex
    }
}

public struct TrajectoryStep: Sendable {
    public let location: TargetLocation
    public let progress: TrajectoryProgress
    public let didTeleportLap: Bool
}

public struct RoutePlanningResult: Sendable {
    public let points: [RoutePoint]
    public let totalDistanceMeters: Double
    public let usedRoadRouting: Bool
    public let usedStraightFallback: Bool
    public let isClosedCircuit: Bool
}

// MARK: - Geodesic & Formatting Helpers

public enum RouteGeometry {
    private static let earthRadiusMeters = 6_371_000.0
    public static let mpsToKnots = 1.9438444924406

    public static func distanceMeters(from a: RoutePoint, to b: RoutePoint) -> Double {
        distanceMeters(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
    }

    public static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let rLat1 = lat1 * .pi / 180.0
        let rLat2 = lat2 * .pi / 180.0
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let sinHalfLat = sin(dLat * 0.5)
        let sinHalfLon = sin(dLon * 0.5)
        let h = sinHalfLat * sinHalfLat + cos(rLat1) * cos(rLat2) * sinHalfLon * sinHalfLon
        return 2.0 * earthRadiusMeters * asin(min(1.0, sqrt(max(0.0, h))))
    }

    /// Initial forward true bearing in degrees [0, 360).
    public static func bearingDegrees(from a: RoutePoint, to b: RoutePoint) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    /// Minimal angular deflection between two bearings in degrees [0, 180].
    public static func turnAngleDegrees(from b1: Double, to b2: Double) -> Double {
        let diff = abs(b2 - b1).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    /// Offsets a WGS-84 coordinate by `meters` along `bearingDegrees`.
    public static func offset(
        latitude: Double,
        longitude: Double,
        meters: Double,
        bearingDegrees: Double
    ) -> (latitude: Double, longitude: Double) {
        guard abs(meters) > 1e-6 else { return (latitude, longitude) }
        let rad = bearingDegrees * .pi / 180.0
        let dNorth = meters * cos(rad)
        let dEast = meters * sin(rad)
        let dLat = dNorth / 111_320.0
        let cosLat = max(0.01, cos(latitude * .pi / 180.0))
        let dLon = dEast / (111_320.0 * cosLat)
        var wrappedLon = longitude + dLon
        if wrappedLon > 180.0 || wrappedLon < -180.0 {
            wrappedLon = ((wrappedLon + 180.0).truncatingRemainder(dividingBy: 360.0) + 360.0)
                .truncatingRemainder(dividingBy: 360.0) - 180.0
        }
        return (
            min(90.0, max(-90.0, latitude + dLat)),
            wrappedLon
        )
    }

    public static func totalDistance(of points: [RoutePoint]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0..<(points.count - 1) {
            total += distanceMeters(from: points[i], to: points[i + 1])
        }
        return total
    }

    /// Samples an interpolated point along `points` at normalized progress `t` in `[0, 1]`.
    public static func samplePoint(along points: [RoutePoint], atProgress t: Double) -> RoutePoint? {
        guard let first = points.first else { return nil }
        guard points.count >= 2 else { return first }
        let clamped = min(1.0, max(0.0, t))
        if clamped <= 0.0 { return first }
        if clamped >= 1.0 { return points.last }

        let total = totalDistance(of: points)
        guard total > 1e-6 else { return first }
        let targetDist = total * clamped
        var accum = 0.0
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let seg = distanceMeters(from: a, to: b)
            if accum + seg >= targetDist {
                let frac = seg > 1e-6 ? min(1.0, max(0.0, (targetDist - accum) / seg)) : 0.0
                return RoutePoint(
                    latitude: a.latitude + (b.latitude - a.latitude) * frac,
                    longitude: a.longitude + (b.longitude - a.longitude) * frac,
                    altitude: a.altitude + (b.altitude - a.altitude) * frac
                )
            }
            accum += seg
        }
        return points.last
    }

    public static func sampleBearing(along points: [RoutePoint], atProgress t: Double) -> Double? {
        guard points.count >= 2 else { return nil }
        let clamped = min(1.0, max(0.0, t))
        let total = totalDistance(of: points)
        guard total > 1e-6 else { return nil }
        let targetDist = total * clamped
        var accum = 0.0
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let seg = distanceMeters(from: a, to: b)
            if seg > 1e-6 && (accum + seg >= targetDist || i == points.count - 2) {
                return bearingDegrees(from: a, to: b)
            }
            accum += seg
        }
        return bearingDegrees(from: points[points.count - 2], to: points[points.count - 1])
    }

    /// Formats a true compass bearing `[0, 360)` as cardinal + degrees, e.g. `"NE 045°"`.
    public static func formatHeading(_ degrees: Double) -> String {
        guard degrees.isFinite else { return "N 000°" }
        let norm = ((degrees.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let rounded = Int(norm.rounded()) % 360
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let idx = Int(((Double(rounded) + 22.5) / 45.0).truncatingRemainder(dividingBy: 8.0))
        return String(format: "%@ %03d°", dirs[max(0, min(7, idx))], rounded)
    }

    public static func formatDistance(_ meters: Double) -> String {
        if meters < 1000 {
            return String(format: "%.0f m", max(0, meters))
        }
        return String(format: "%.2f km", meters / 1000.0)
    }

    public static func formatSpeedKmh(_ mps: Double) -> String {
        String(format: "%.1f km/h", max(0, mps) * 3.6)
    }

    public static func formatPaceSeconds(_ secondsPerKm: Int) -> String {
        let clamped = max(1, secondsPerKm)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d'%02d\"/km", mins, secs)
    }

    public static func formatPacePerKm(_ mps: Double) -> String? {
        guard mps >= 0.25 else { return nil }
        let secondsPerKm = Int((1000.0 / mps).rounded())
        return formatPaceSeconds(secondsPerKm)
    }

    public static func formatETA(seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "--" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%dh %02dm", hours, mins)
        } else if mins > 0 {
            return String(format: "%dm %02ds", mins, secs)
        } else {
            return String(format: "%ds", secs)
        }
    }
}

// MARK: - Road Route Planner (MKDirections + GCJ-02 <-> WGS-84 + Elevation Profile)

public enum RoadRoutePlanner {
    /// Plans a canonical WGS-84 road-aligned route across 2+ waypoints using Apple `MKDirections`.
    /// Automatically handles Mainland China GCJ-02 <-> WGS-84 conversion, falls back cleanly when
    /// road routing is unavailable for a segment, and enriches vertices with terrain elevation.
    public static func planRoute(
        waypoints: [RouteWaypoint],
        preset: RouteTransportPreset,
        loopMode: RouteLoopMode,
        gcj02CorrectionEnabled: Bool
    ) async -> RoutePlanningResult {
        guard waypoints.count >= 2 else {
            let pts = waypoints.map(\.routePoint)
            return RoutePlanningResult(
                points: pts,
                totalDistanceMeters: 0,
                usedRoadRouting: false,
                usedStraightFallback: false,
                isClosedCircuit: false
            )
        }

        // For closed loop with 3+ waypoints whose end isn't already next to start, route back to start
        // so the path forms a continuous road circuit with zero teleport jump.
        var routingStops = waypoints
        var isClosedCircuit = false
        if loopMode == .loop,
           waypoints.count >= 3,
           let first = waypoints.first,
           let last = waypoints.last,
           RouteGeometry.distanceMeters(from: first.routePoint, to: last.routePoint) > 25.0 {
            routingStops.append(first)
            isClosedCircuit = true
        } else if loopMode == .loop,
                  let first = waypoints.first,
                  let last = waypoints.last,
                  RouteGeometry.distanceMeters(from: first.routePoint, to: last.routePoint) <= 25.0 {
            isClosedCircuit = true
        }

        var stitched: [RoutePoint] = []
        var anyRoadRouted = false
        var anyFallback = false

        for idx in 0..<(routingStops.count - 1) {
            if Task.isCancelled { break }
            let start = routingStops[idx]
            let end = routingStops[idx + 1]

            let leg = await routeSingleLeg(
                from: start,
                to: end,
                preset: preset,
                gcj02CorrectionEnabled: gcj02CorrectionEnabled
            )
            if leg.usedRoad {
                anyRoadRouted = true
            } else {
                anyFallback = true
            }

            for pt in leg.points {
                if let prev = stitched.last,
                   RouteGeometry.distanceMeters(from: prev, to: pt) < 0.5 {
                    continue
                }
                stitched.append(pt)
            }
        }

        if stitched.count < 2 {
            stitched = routingStops.map(\.routePoint)
            anyFallback = true
        }

        // Enrich vertices with smooth terrain elevation profile (non-blocking best effort).
        if !Task.isCancelled {
            stitched = await enrichElevationProfile(for: stitched)
        }

        let total = RouteGeometry.totalDistance(of: stitched)
        return RoutePlanningResult(
            points: stitched,
            totalDistanceMeters: total,
            usedRoadRouting: anyRoadRouted,
            usedStraightFallback: anyFallback,
            isClosedCircuit: isClosedCircuit
        )
    }

    private static func toDirectionsCoord(_ wgs: CLLocationCoordinate2D, gcj02Enabled: Bool) -> CLLocationCoordinate2D {
        if gcj02Enabled && !CoordinateTransform.isOutsideChina(lat: wgs.latitude, lon: wgs.longitude) {
            return CoordinateTransform.wgs84ToGCJ02(lat: wgs.latitude, lon: wgs.longitude)
        }
        return wgs
    }

    private static func fromDirectionsCoord(_ dirCoord: CLLocationCoordinate2D, gcj02Enabled: Bool) -> CLLocationCoordinate2D {
        if gcj02Enabled {
            // Delegate border validation to gcj02ToWGS84 in canonical WGS-84 space so border
            // roads near HK/Macau whose GCJ-02 shift crosses an exclusion boundary invert cleanly.
            return CoordinateTransform.gcj02ToWGS84(lat: dirCoord.latitude, lon: dirCoord.longitude)
        }
        return dirCoord
    }

    private static func routeSingleLeg(
        from start: RouteWaypoint,
        to end: RouteWaypoint,
        preset: RouteTransportPreset,
        gcj02CorrectionEnabled: Bool
    ) async -> (points: [RoutePoint], usedRoad: Bool) {
        let straightDist = RouteGeometry.distanceMeters(from: start.routePoint, to: end.routePoint)
        if straightDist < 5.0 {
            return ([start.routePoint, end.routePoint], false)
        }

        // Try preferred transport type first; for cycling/walking on very long distances (> 40 km),
        // fall back to `.automobile` if `.walking` fails.
        var transportAttempts: [MKDirectionsTransportType] = [preset.directionsTransportType]
        if preset == .cycling && !transportAttempts.contains(.automobile) {
            transportAttempts.append(.automobile)
        } else if (preset == .walking || preset == .running) && straightDist > 30_000 {
            transportAttempts.append(.automobile)
        } else if preset == .driving {
            transportAttempts.append(.walking)
        }

        let srcCoord = toDirectionsCoord(start.coordinate, gcj02Enabled: gcj02CorrectionEnabled)
        let dstCoord = toDirectionsCoord(end.coordinate, gcj02Enabled: gcj02CorrectionEnabled)

        for transportType in transportAttempts {
            if Task.isCancelled { break }
            if let coords = await calculateDirections(from: srcCoord, to: dstCoord, transportType: transportType),
               coords.count >= 2 {
                let startAlt = start.altitude
                let endAlt = end.altitude
                let denom = Double(max(1, coords.count - 1))
                let pts = coords.enumerated().map { idx, coord -> RoutePoint in
                    let wgs = fromDirectionsCoord(coord, gcj02Enabled: gcj02CorrectionEnabled)
                    let t = Double(idx) / denom
                    let alt = startAlt + (endAlt - startAlt) * t
                    return RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: alt)
                }
                return (pts, true)
            }
        }

        // Graceful fallback: subdivide straight segment into smooth sub-points.
        let steps = max(2, min(40, Int(ceil(straightDist / 25.0))))
        var fallback: [RoutePoint] = []
        fallback.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            fallback.append(RoutePoint(
                latitude: start.latitude + (end.latitude - start.latitude) * t,
                longitude: start.longitude + (end.longitude - start.longitude) * t,
                altitude: start.altitude + (end.altitude - start.altitude) * t
            ))
        }
        return (fallback, false)
    }

    private static func calculateDirections(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D,
        transportType: MKDirectionsTransportType
    ) async -> [CLLocationCoordinate2D]? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = transportType
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                directions.calculate { response, _ in
                    guard let route = response?.routes.first else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let count = route.polyline.pointCount
                    guard count >= 2 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: count)
                    route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
                    continuation.resume(returning: coords)
                }
            }
        } onCancel: {
            directions.cancel()
        }
    }

    /// Samples up to 16 evenly spaced points along the route using Open-Meteo's batch elevation API
    /// in a single request and linearly interpolates altitudes across all polyline vertices.
    public static func enrichElevationProfile(for points: [RoutePoint]) async -> [RoutePoint] {
        guard points.count >= 2 else { return points }
        let sampleCount = min(16, points.count)
        var sampleIndices: [Int] = []
        sampleIndices.reserveCapacity(sampleCount)
        if sampleCount == points.count {
            sampleIndices = Array(0..<points.count)
        } else {
            for i in 0..<sampleCount {
                let idx = Int((Double(i) * Double(points.count - 1) / Double(sampleCount - 1)).rounded())
                if sampleIndices.last != idx {
                    sampleIndices.append(idx)
                }
            }
        }

        let lats = sampleIndices.map { String(format: "%.5f", points[$0].latitude) }.joined(separator: ",")
        let lons = sampleIndices.map { String(format: "%.5f", points[$0].longitude) }.joined(separator: ",")
        guard let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(lats)&longitude=\(lons)") else {
            return points
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = json["elevation"] as? [NSNumber],
                  values.count == sampleIndices.count else {
                return points
            }

            let sampleAlts = values.map { min(50_000.0, max(-500.0, $0.doubleValue)) }
            guard sampleAlts.allSatisfy(\.isFinite) else { return points }

            var updated = points
            for seg in 0..<(sampleIndices.count - 1) {
                let i0 = sampleIndices[seg]
                let i1 = sampleIndices[seg + 1]
                let a0 = sampleAlts[seg]
                let a1 = sampleAlts[seg + 1]
                let span = Double(max(1, i1 - i0))
                for idx in i0...i1 {
                    let t = Double(idx - i0) / span
                    updated[idx].altitude = ((a0 + (a1 - a0) * t) * 10.0).rounded() / 10.0
                }
            }
            return updated
        } catch {
            return points
        }
    }
}

// MARK: - Freehand Route Processor (Smoothing, Auto-Loop Detection & Circuit Closure)

public struct FreehandRouteResult: Sendable {
    public let basePoints: [RoutePoint]
    public let points: [RoutePoint]
    public let totalDistanceMeters: Double
    public let isClosedLoop: Bool
    public let detectedClosedLoop: Bool
}

public enum FreehandRouteProcessor {
    /// Cleans, simplifies (geodesic Douglas-Peucker), trims loop-closure overshoots, smooths
    /// (cyclic Chaikin for closed loops, open Chaikin otherwise), and uniformly resamples a
    /// user-drawn WGS-84 stroke so hand-drawn tracks (e.g., stadium running ovals or park loops)
    /// run with C1-smooth curves, steady bearings, and zero seam kinks across lap boundaries.
    public static func processStroke(
        rawCoordinates: [CLLocationCoordinate2D],
        defaultAltitude: Double,
        preferredLoopMode: RouteLoopMode
    ) -> FreehandRouteResult? {
        guard rawCoordinates.count >= 2 else { return nil }

        // 1. Deduplicate micro-jitter samples while keeping endpoints.
        var deduped: [RoutePoint] = []
        deduped.reserveCapacity(rawCoordinates.count)
        for coord in rawCoordinates {
            guard coord.latitude.isFinite, coord.longitude.isFinite else { continue }
            let pt = RoutePoint(latitude: coord.latitude, longitude: coord.longitude, altitude: defaultAltitude)
            if let prev = deduped.last, RouteGeometry.distanceMeters(from: prev, to: pt) < 1.0 {
                continue
            }
            deduped.append(pt)
        }
        if let lastRaw = rawCoordinates.last,
           let lastKept = deduped.last,
           lastRaw.latitude.isFinite, lastRaw.longitude.isFinite {
            let endPt = RoutePoint(latitude: lastRaw.latitude, longitude: lastRaw.longitude, altitude: defaultAltitude)
            if RouteGeometry.distanceMeters(from: lastKept, to: endPt) >= 0.5 {
                deduped.append(endPt)
            }
        }
        guard deduped.count >= 2 else { return nil }

        let rawDist = RouteGeometry.totalDistance(of: deduped)
        // Reject accidental tiny finger brushes (< 10m).
        guard rawDist >= 10.0 else { return nil }

        // 2. Smart closed-loop detection + overshoot tail trimming:
        // When circling a track by hand, fingers often overshoot slightly past the start dot
        // before lifting. Trimming at the closest approach in the final 25% prevents a 180° fishhook.
        let closeThreshold = min(120.0, max(35.0, rawDist * 0.14))
        var detectedLoop = false
        var working = deduped
        if working.count >= 6 && rawDist >= 60.0 {
            let first = working[0]
            let tailStart = max(3, Int(Double(working.count) * 0.72))
            var bestIdx = working.count - 1
            var bestGap = RouteGeometry.distanceMeters(from: first, to: working[bestIdx])
            for idx in tailStart..<(working.count - 1) {
                let g = RouteGeometry.distanceMeters(from: first, to: working[idx])
                if g < bestGap {
                    bestGap = g
                    bestIdx = idx
                }
            }
            if bestGap <= closeThreshold {
                detectedLoop = true
                if bestIdx < working.count - 1 {
                    let trimmed = Array(working[0...bestIdx])
                    if trimmed.count >= 4 && RouteGeometry.totalDistance(of: trimmed) >= 50.0 {
                        working = trimmed
                    }
                }
            }
        }

        // 3. Adaptive geodesic Douglas-Peucker simplification removes raw finger micro-tremor
        // zigzags while faithfully preserving real curves and track geometry.
        let simplifiedDist = RouteGeometry.totalDistance(of: working)
        let dpEpsilon = min(5.0, max(2.2, simplifiedDist * 0.006))
        let simplified = douglasPeucker(working, epsilonMeters: dpEpsilon)
        let baseCleaned = simplified.count >= 2 ? simplified : working

        let shouldClose = detectedLoop || preferredLoopMode == .loop
        let finalPoints = buildPolyline(fromBase: baseCleaned, closed: shouldClose)
        let finalDist = RouteGeometry.totalDistance(of: finalPoints)
        guard finalPoints.count >= 2, finalDist >= 10.0 else { return nil }

        return FreehandRouteResult(
            basePoints: baseCleaned,
            points: finalPoints,
            totalDistanceMeters: finalDist,
            isClosedLoop: shouldClose,
            detectedClosedLoop: detectedLoop
        )
    }

    /// Appends a new user-drawn stroke onto the tail of an existing freehand route,
    /// preserving earlier segments while smoothly bridging the junction and checking
    /// whether the extended tail now closes back onto the route's original start point.
    public static func appendStroke(
        to existingBase: [RoutePoint],
        rawCoordinates: [CLLocationCoordinate2D],
        defaultAltitude: Double,
        preferredLoopMode: RouteLoopMode
    ) -> FreehandRouteResult? {
        guard existingBase.count >= 2 else {
            return processStroke(
                rawCoordinates: rawCoordinates,
                defaultAltitude: defaultAltitude,
                preferredLoopMode: preferredLoopMode
            )
        }
        guard rawCoordinates.count >= 2 else { return nil }

        // Strip any accidental closing duplicate vertex from the existing base ring.
        var base = existingBase
        if base.count >= 3,
           let first = base.first,
           let last = base.last,
           RouteGeometry.distanceMeters(from: first, to: last) < 2.5 {
            base.removeLast()
        }
        guard let anchorTail = base.last else { return nil }

        // 1. Deduplicate the new stroke.
        let fallbackAlt = anchorTail.altitude.isFinite ? anchorTail.altitude : defaultAltitude
        var dedupedNew: [RoutePoint] = []
        dedupedNew.reserveCapacity(rawCoordinates.count)
        for coord in rawCoordinates {
            guard coord.latitude.isFinite, coord.longitude.isFinite else { continue }
            let pt = RoutePoint(latitude: coord.latitude, longitude: coord.longitude, altitude: fallbackAlt)
            if let prev = dedupedNew.last, RouteGeometry.distanceMeters(from: prev, to: pt) < 1.0 {
                continue
            }
            dedupedNew.append(pt)
        }
        if let lastRaw = rawCoordinates.last,
           let lastKept = dedupedNew.last,
           lastRaw.latitude.isFinite, lastRaw.longitude.isFinite {
            let endPt = RoutePoint(latitude: lastRaw.latitude, longitude: lastRaw.longitude, altitude: fallbackAlt)
            if RouteGeometry.distanceMeters(from: lastKept, to: endPt) >= 0.5 {
                dedupedNew.append(endPt)
            }
        }
        guard dedupedNew.count >= 2 else { return nil }

        // Drop leading vertices that duplicate the existing tail.
        while dedupedNew.count > 1,
              let firstNew = dedupedNew.first,
              RouteGeometry.distanceMeters(from: anchorTail, to: firstNew) < 2.0 {
            dedupedNew.removeFirst()
        }
        guard let firstNew = dedupedNew.first else { return nil }

        let newSegmentDist = RouteGeometry.distanceMeters(from: anchorTail, to: firstNew)
            + RouteGeometry.totalDistance(of: dedupedNew)
        guard newSegmentDist >= 6.0 else { return nil }

        // 2. Simplify only the newly drawn segment so prior segments stay faithful.
        let dpEpsilon = min(5.0, max(2.2, newSegmentDist * 0.006))
        let simplifiedNew = dedupedNew.count >= 3
            ? douglasPeucker(dedupedNew, epsilonMeters: dpEpsilon)
            : dedupedNew
        let cleanedNew = simplifiedNew.isEmpty ? dedupedNew : simplifiedNew

        // 3. Bridge smoothly if the user started a bit ahead of the previous tail.
        var combined = base
        let joinGap = RouteGeometry.distanceMeters(from: anchorTail, to: cleanedNew[0])
        if joinGap > 18.0 {
            let steps = max(2, min(12, Int(ceil(joinGap / 14.0))))
            for i in 1..<steps {
                let t = Double(i) / Double(steps)
                combined.append(RoutePoint(
                    latitude: anchorTail.latitude + (cleanedNew[0].latitude - anchorTail.latitude) * t,
                    longitude: anchorTail.longitude + (cleanedNew[0].longitude - anchorTail.longitude) * t,
                    altitude: anchorTail.altitude + (cleanedNew[0].altitude - anchorTail.altitude) * t
                ))
            }
        }
        let appendedStartIdx = combined.count
        combined.append(contentsOf: cleanedNew)

        // 4. Smart closed-loop detection checking whether the newly extended tail returns to start.
        let combinedDist = RouteGeometry.totalDistance(of: combined)
        let closeThreshold = min(120.0, max(35.0, combinedDist * 0.14))
        var detectedLoop = false
        if combined.count >= 6 && combinedDist >= 60.0 {
            let first = combined[0]
            let tailStart = max(3, max(appendedStartIdx, Int(Double(combined.count) * 0.72)))
            var bestIdx = combined.count - 1
            var bestGap = RouteGeometry.distanceMeters(from: first, to: combined[bestIdx])
            if tailStart < combined.count - 1 {
                for idx in tailStart..<(combined.count - 1) {
                    let g = RouteGeometry.distanceMeters(from: first, to: combined[idx])
                    if g < bestGap {
                        bestGap = g
                        bestIdx = idx
                    }
                }
            }
            if bestGap <= closeThreshold {
                detectedLoop = true
                if bestIdx < combined.count - 1 {
                    let trimmed = Array(combined[0...bestIdx])
                    if trimmed.count >= 4 && RouteGeometry.totalDistance(of: trimmed) >= 50.0 {
                        combined = trimmed
                    }
                }
            }
        }

        let shouldClose = detectedLoop || preferredLoopMode == .loop
        let finalPoints = buildPolyline(fromBase: combined, closed: shouldClose)
        let finalDist = RouteGeometry.totalDistance(of: finalPoints)
        guard finalPoints.count >= 2, finalDist >= 10.0 else { return nil }

        return FreehandRouteResult(
            basePoints: combined,
            points: finalPoints,
            totalDistanceMeters: finalDist,
            isClosedLoop: shouldClose,
            detectedClosedLoop: detectedLoop
        )
    }

    /// Rebuilds the active polyline from simplified base points when switching between open and
    /// closed loop modes, using cyclic Chaikin smoothing on closed loops for a seamless lap join.
    public static func buildPolyline(fromBase basePoints: [RoutePoint], closed: Bool) -> [RoutePoint] {
        guard basePoints.count >= 2 else { return basePoints }

        if !closed {
            let smoothed = smoothOpenPolyline(basePoints, passes: 2)
            let resampled = resampleUniform(smoothed, closed: false)
            return gaussianSmooth(resampled, closed: false, passes: 2)
        }

        // Build an open ring (without duplicating vertex 0 at the end) for cyclic Chaikin smoothing.
        var ring = basePoints
        if ring.count >= 3, RouteGeometry.distanceMeters(from: ring[0], to: ring[ring.count - 1]) < 2.5 {
            ring.removeLast()
        }
        guard ring.count >= 3 else {
            // Degenerate 2-point stroke: close back cleanly.
            var simple = basePoints
            if RouteGeometry.distanceMeters(from: simple[0], to: simple[simple.count - 1]) > 0.5 {
                simple.append(simple[0])
            }
            return resampleUniform(simple, closed: true)
        }

        // If the closing gap between last and first is large, add gentle intermediate control points
        // so cyclic Chaikin rounds both ends of the bridge smoothly without pulling the loop inward.
        let closingGap = RouteGeometry.distanceMeters(from: ring[ring.count - 1], to: ring[0])
        if closingGap > 18.0 {
            let last = ring[ring.count - 1]
            let first = ring[0]
            let steps = max(2, min(12, Int(ceil(closingGap / 14.0))))
            for i in 1..<steps {
                let t = Double(i) / Double(steps)
                ring.append(RoutePoint(
                    latitude: last.latitude + (first.latitude - last.latitude) * t,
                    longitude: last.longitude + (first.longitude - last.longitude) * t,
                    altitude: last.altitude + (first.altitude - last.altitude) * t
                ))
            }
        }

        let smoothedRing = smoothClosedRing(ring, passes: 2)
        var closedPoly = smoothedRing
        if let first = smoothedRing.first {
            closedPoly.append(first)
        }
        let resampled = resampleUniform(closedPoly, closed: true)
        return gaussianSmooth(resampled, closed: true, passes: 2)
    }

    /// Light 3-tap `[0.25, 0.50, 0.25]` curvature low-pass filter applied on uniformly resampled points
    /// so hand-drawn tracks have silky-smooth heading transitions without shrinkage.
    private static func gaussianSmooth(_ points: [RoutePoint], closed: Bool, passes: Int) -> [RoutePoint] {
        guard passes > 0 else { return points }
        if closed {
            guard points.count >= 5 else { return points }
            var ring = Array(points.dropLast()) // strip duplicate closing endpoint
            let n = ring.count
            for _ in 0..<passes {
                var next = ring
                for i in 0..<n {
                    let prev = ring[(i - 1 + n) % n]
                    let curr = ring[i]
                    let nxt = ring[(i + 1) % n]
                    next[i] = RoutePoint(
                        latitude: 0.25 * prev.latitude + 0.50 * curr.latitude + 0.25 * nxt.latitude,
                        longitude: 0.25 * prev.longitude + 0.50 * curr.longitude + 0.25 * nxt.longitude,
                        altitude: 0.25 * prev.altitude + 0.50 * curr.altitude + 0.25 * nxt.altitude
                    )
                }
                ring = next
            }
            ring.append(ring[0])
            return ring
        } else {
            guard points.count >= 4 else { return points }
            var current = points
            let n = current.count
            for _ in 0..<passes {
                var next = current
                for i in 1..<(n - 1) {
                    let prev = current[i - 1]
                    let curr = current[i]
                    let nxt = current[i + 1]
                    next[i] = RoutePoint(
                        latitude: 0.25 * prev.latitude + 0.50 * curr.latitude + 0.25 * nxt.latitude,
                        longitude: 0.25 * prev.longitude + 0.50 * curr.longitude + 0.25 * nxt.longitude,
                        altitude: 0.25 * prev.altitude + 0.50 * curr.altitude + 0.25 * nxt.altitude
                    )
                }
                current = next
            }
            return current
        }
    }

    /// Geodesic Douglas-Peucker simplification (local equirectangular projection in meters).
    private static func douglasPeucker(_ points: [RoutePoint], epsilonMeters: Double) -> [RoutePoint] {
        guard points.count >= 3, epsilonMeters > 0 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (startIdx, endIdx) = stack.popLast() {
            guard endIdx - startIdx >= 2 else { continue }
            let a = points[startIdx]
            let b = points[endIdx]
            var maxDist = -1.0
            var splitIdx = -1
            for i in (startIdx + 1)..<endIdx {
                let d = perpendicularDistanceMeters(point: points[i], segmentStart: a, segmentEnd: b)
                if d > maxDist {
                    maxDist = d
                    splitIdx = i
                }
            }
            if maxDist > epsilonMeters, splitIdx > startIdx {
                keep[splitIdx] = true
                stack.append((startIdx, splitIdx))
                stack.append((splitIdx, endIdx))
            }
        }

        var result: [RoutePoint] = []
        result.reserveCapacity(points.count)
        for i in points.indices where keep[i] {
            result.append(points[i])
        }
        return result
    }

    private static func perpendicularDistanceMeters(
        point p: RoutePoint,
        segmentStart a: RoutePoint,
        segmentEnd b: RoutePoint
    ) -> Double {
        let refLatRad = ((a.latitude + b.latitude) * 0.5) * .pi / 180.0
        let metersPerLat = 111_320.0
        let metersPerLon = max(1.0, 111_320.0 * cos(refLatRad))

        let ax = 0.0
        let ay = 0.0
        let bx = (b.longitude - a.longitude) * metersPerLon
        let by = (b.latitude - a.latitude) * metersPerLat
        let px = (p.longitude - a.longitude) * metersPerLon
        let py = (p.latitude - a.latitude) * metersPerLat

        let dx = bx - ax
        let dy = by - ay
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-6 {
            return hypot(px, py)
        }
        let t = min(1.0, max(0.0, (px * dx + py * dy) / lenSq))
        let projX = ax + t * dx
        let projY = ay + t * dy
        return hypot(px - projX, py - projY)
    }

    private static func smoothOpenPolyline(_ points: [RoutePoint], passes: Int) -> [RoutePoint] {
        guard points.count >= 3, passes > 0 else { return points }
        var current = points
        for _ in 0..<passes {
            var next: [RoutePoint] = []
            next.reserveCapacity(current.count * 2)
            next.append(current[0])
            for i in 0..<(current.count - 1) {
                let a = current[i]
                let b = current[i + 1]
                let q = RoutePoint(
                    latitude: 0.75 * a.latitude + 0.25 * b.latitude,
                    longitude: 0.75 * a.longitude + 0.25 * b.longitude,
                    altitude: 0.75 * a.altitude + 0.25 * b.altitude
                )
                let r = RoutePoint(
                    latitude: 0.25 * a.latitude + 0.75 * b.latitude,
                    longitude: 0.25 * a.longitude + 0.75 * b.longitude,
                    altitude: 0.25 * a.altitude + 0.75 * b.altitude
                )
                if let prev = next.last, RouteGeometry.distanceMeters(from: prev, to: q) >= 0.8 {
                    next.append(q)
                }
                if let prev = next.last, RouteGeometry.distanceMeters(from: prev, to: r) >= 0.8 {
                    next.append(r)
                }
            }
            if let last = current.last {
                if let prev = next.last, RouteGeometry.distanceMeters(from: prev, to: last) < 0.5 {
                    next[next.count - 1] = last
                } else {
                    next.append(last)
                }
            }
            current = next
        }
        return current
    }

    /// Cyclic Chaikin corner-cutting over a closed ring (no duplicate closing endpoint).
    /// Smooths the `(last -> first)` seam identically to every interior corner.
    private static func smoothClosedRing(_ ring: [RoutePoint], passes: Int) -> [RoutePoint] {
        guard ring.count >= 3, passes > 0 else { return ring }
        var current = ring
        for _ in 0..<passes {
            let count = current.count
            var next: [RoutePoint] = []
            next.reserveCapacity(count * 2)
            for i in 0..<count {
                let a = current[i]
                let b = current[(i + 1) % count]
                let q = RoutePoint(
                    latitude: 0.75 * a.latitude + 0.25 * b.latitude,
                    longitude: 0.75 * a.longitude + 0.25 * b.longitude,
                    altitude: 0.75 * a.altitude + 0.25 * b.altitude
                )
                let r = RoutePoint(
                    latitude: 0.25 * a.latitude + 0.75 * b.latitude,
                    longitude: 0.25 * a.longitude + 0.75 * b.longitude,
                    altitude: 0.25 * a.altitude + 0.75 * b.altitude
                )
                if let prev = next.last {
                    if RouteGeometry.distanceMeters(from: prev, to: q) >= 0.8 {
                        next.append(q)
                    }
                } else {
                    next.append(q)
                }
                if let prev = next.last, RouteGeometry.distanceMeters(from: prev, to: r) >= 0.8 {
                    next.append(r)
                }
            }
            if next.count >= 3,
               RouteGeometry.distanceMeters(from: next[0], to: next[next.count - 1]) < 0.8 {
                next.removeLast()
            }
            if next.count >= 3 {
                current = next
            }
        }
        return current
    }

    /// Uniform arc-length resampling (~4–8m spacing, capped to ~700 vertices) so bearings and
    /// curvature evolve smoothly at 1 Hz without hyper-dense micro-segments.
    private static func resampleUniform(_ points: [RoutePoint], closed: Bool) -> [RoutePoint] {
        guard points.count >= 3 else { return points }
        let total = RouteGeometry.totalDistance(of: points)
        guard total >= 8.0 else { return points }

        let baseSpacing = min(10.0, max(4.0, total / 180.0))
        let spacing = max(baseSpacing, total / 700.0)
        let segmentCount = max(4, Int((total / spacing).rounded()))
        let actualStep = total / Double(segmentCount)

        var resampled: [RoutePoint] = []
        resampled.reserveCapacity(segmentCount + 1)
        resampled.append(points[0])

        var segIdx = 0
        var segStartDist = 0.0
        var segLen = RouteGeometry.distanceMeters(from: points[0], to: points[1])

        for step in 1..<segmentCount {
            let targetDist = Double(step) * actualStep
            while segIdx < points.count - 2 && segStartDist + segLen < targetDist {
                segStartDist += segLen
                segIdx += 1
                segLen = RouteGeometry.distanceMeters(from: points[segIdx], to: points[segIdx + 1])
            }
            let frac = segLen > 1e-6 ? min(1.0, max(0.0, (targetDist - segStartDist) / segLen)) : 0.0
            let a = points[segIdx]
            let b = points[segIdx + 1]
            resampled.append(RoutePoint(
                latitude: a.latitude + (b.latitude - a.latitude) * frac,
                longitude: a.longitude + (b.longitude - a.longitude) * frac,
                altitude: a.altitude + (b.altitude - a.altitude) * frac
            ))
        }

        if closed {
            resampled.append(points[0])
        } else if let last = points.last {
            resampled.append(last)
        }
        return resampled
    }
}

// MARK: - Realistic Kinematic Trajectory Driver (Background-Safe, Monotonic Clock)

/// Thread-safe kinematic simulator evaluated directly on `AccessoryLocationSession`'s background
/// NMEA tick loop using monotonic time. Produces smooth speed waves, look-ahead turn deceleration,
/// physically bounded acceleration, and subtle perpendicular GPS meander with zero main-thread timers.
public final class TrajectoryDriver: @unchecked Sendable {
    private let lock = NSLock()

    // 路徑幾何資料：前往模式會在模擬進行中換成新路徑，所以用 var（只在 lock 內修改）。
    private var points: [RoutePoint]
    private var segmentLengths: [Double]
    private var cumulativeDistances: [Double]
    private var segmentBearings: [Double]
    private var vertexTurnAngles: [Double]
    public private(set) var totalDistanceMeters: Double
    private var isClosedCircuit: Bool
    /// 前往模式的路段編號，每次 retarget / haltInPlace 加一。
    private var legIndex: Int = 0

    private var preset: RouteTransportPreset
    private var baseSpeedMps: Double
    private var loopMode: RouteLoopMode
    private var realisticMotionEnabled: Bool
    private var targetTotalDistanceMeters: Double?
    private var targetLaps: Int?
    private var briefStopsEnabled: Bool
    private var briefStopRemainingSeconds: TimeInterval = 0.0
    private var nextBriefStopAtCumulativeMeters: Double?
    private var isPaused: Bool = false
    private var isWaitingForStartLock: Bool
    private var isCompleted: Bool = false
    private var isReversing: Bool = false
    private var lapCount: Int = 1

    private var distanceAlongPath: Double = 0.0
    private var cumulativeTraveledMeters: Double = 0.0
    private var currentSpeedMps: Double = 0.0
    private var lastAdvanceTime: TimeInterval?
    private var elapsedMovingTime: TimeInterval = 0.0
    private var paceRandomWalk: Double = 0.0
    private var lateralOffsetMeters: Double = 0.0
    private var altitudeNoiseMeters: Double = 0.0
    private var lastEmittedLocation: TargetLocation

    public init?(
        points: [RoutePoint],
        preset: RouteTransportPreset,
        speedMetersPerSecond: Double,
        loopMode: RouteLoopMode,
        realisticMotionEnabled: Bool = true,
        waitForStartLock: Bool = true,
        initialProgress: Double = 0.0,
        targetTotalDistanceMeters: Double? = nil,
        targetLaps: Int? = nil,
        briefStopsEnabled: Bool = false
    ) {
        // Deduplicate tiny zero-length segments while preserving endpoints.
        var cleaned: [RoutePoint] = []
        cleaned.reserveCapacity(points.count)
        for pt in points {
            if let prev = cleaned.last, RouteGeometry.distanceMeters(from: prev, to: pt) < 0.25 {
                continue
            }
            cleaned.append(pt)
        }
        guard cleaned.count >= 2 else { return nil }

        let segCount = cleaned.count - 1
        var lengths = [Double](repeating: 0, count: segCount)
        var cumulative = [Double](repeating: 0, count: cleaned.count)
        var bearings = [Double](repeating: 0, count: segCount)

        var running = 0.0
        for i in 0..<segCount {
            let len = RouteGeometry.distanceMeters(from: cleaned[i], to: cleaned[i + 1])
            lengths[i] = len
            running += len
            cumulative[i + 1] = running
            bearings[i] = RouteGeometry.bearingDegrees(from: cleaned[i], to: cleaned[i + 1])
        }
        guard running > 0.5 else { return nil }

        var turns = [Double](repeating: 0, count: cleaned.count)
        if cleaned.count >= 3 {
            for i in 1..<(cleaned.count - 1) {
                turns[i] = RouteGeometry.turnAngleDegrees(from: bearings[i - 1], to: bearings[i])
            }
        }

        let startEndGap = RouteGeometry.distanceMeters(from: cleaned.first!, to: cleaned.last!)
        let closedCircuit = startEndGap <= 30.0
        if closedCircuit, bearings.count >= 2 {
            let wrapTurn = RouteGeometry.turnAngleDegrees(from: bearings[bearings.count - 1], to: bearings[0])
            turns[0] = wrapTurn
            turns[cleaned.count - 1] = wrapTurn
        }
        self.points = cleaned
        self.segmentLengths = lengths
        self.cumulativeDistances = cumulative
        self.segmentBearings = bearings
        self.vertexTurnAngles = turns
        self.totalDistanceMeters = running
        self.isClosedCircuit = closedCircuit

        self.preset = preset
        self.baseSpeedMps = max(0.3, speedMetersPerSecond)
        self.loopMode = loopMode
        self.realisticMotionEnabled = realisticMotionEnabled
        self.targetTotalDistanceMeters = targetTotalDistanceMeters.flatMap { $0 >= 10.0 ? $0 : nil }
        self.targetLaps = targetLaps.flatMap { $0 >= 1 ? $0 : nil }
        self.briefStopsEnabled = briefStopsEnabled
        self.isWaitingForStartLock = waitForStartLock

        let clampedStart = min(0.95, max(0.0, initialProgress))
        let startDist = clampedStart * running
        self.distanceAlongPath = startDist

        if briefStopsEnabled {
            self.nextBriefStopAtCumulativeMeters = Self.nextBriefStopInterval(for: preset)
        }

        // Compute exact initial location at `startDist`.
        var lo = 0
        var hi = lengths.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cumulative[mid] <= startDist {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        let segIdx = min(lengths.count - 1, max(0, lo))
        let segLen = lengths[segIdx]
        let frac = segLen > 1e-6 ? min(1.0, max(0.0, (startDist - cumulative[segIdx]) / segLen)) : 0.0
        let a = cleaned[segIdx]
        let b = cleaned[segIdx + 1]
        self.lastEmittedLocation = TargetLocation(
            latitude: a.latitude + (b.latitude - a.latitude) * frac,
            longitude: a.longitude + (b.longitude - a.longitude) * frac,
            altitude: a.altitude + (b.altitude - a.altitude) * frac,
            speedKnots: 0.0,
            courseDegrees: 0.0
        )
    }

    private static func nextBriefStopInterval(for preset: RouteTransportPreset) -> Double {
        switch preset {
        case .walking: return Double.random(in: 220...420)
        case .running: return Double.random(in: 500...950)
        case .cycling: return Double.random(in: 650...1300)
        case .driving: return Double.random(in: 700...1600)
        }
    }

    private static func briefStopDuration(for preset: RouteTransportPreset) -> TimeInterval {
        switch preset {
        case .walking: return Double.random(in: 4.0...9.0)
        case .running: return Double.random(in: 3.0...7.0)
        case .cycling: return Double.random(in: 5.0...12.0)
        case .driving: return Double.random(in: 7.0...16.0)
        }
    }

    public func currentTargetLocation() -> TargetLocation {
        lock.lock()
        defer { lock.unlock() }
        return lastEmittedLocation
    }

    public func initialProgress() -> TrajectoryProgress {
        lock.lock()
        defer { lock.unlock() }
        let sample = sampleAtDistanceLocked(distanceAlongPath, reversing: isReversing)
        return makeProgressLocked(location: lastEmittedLocation, bearing: sample.bearing)
    }

    public func isWaitingForLock() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isWaitingForStartLock
    }

    @discardableResult
    public func releaseStartLock(atMonotonicTime now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isWaitingForStartLock {
            isWaitingForStartLock = false
            lastAdvanceTime = now
            return true
        }
        return false
    }

    /// Holds trajectory progression in place if system CoreLocation stops accepting external NMEA
    /// (e.g. `CLNmeaScreener` rejection or dead-reckoning stall) until lock is genuinely re-confirmed.
    @discardableResult
    public func holdForRelock() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCompleted else { return false }
        let changed = !isWaitingForStartLock
        isWaitingForStartLock = true
        currentSpeedMps = 0.0
        return changed
    }

    public func setPaused(_ paused: Bool, atMonotonicTime now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        isPaused = paused
        if !paused {
            lastAdvanceTime = now
        } else {
            currentSpeedMps = 0.0
        }
        lock.unlock()
    }

    public func setTargetSpeed(_ mps: Double) {
        lock.lock()
        baseSpeedMps = max(0.3, min(50.0, mps))
        lock.unlock()
    }

    public func setPreset(_ newPreset: RouteTransportPreset) {
        lock.lock()
        preset = newPreset
        lock.unlock()
    }

    public func setLoopMode(_ newMode: RouteLoopMode) {
        lock.lock()
        loopMode = newMode
        if newMode != .once && isCompleted {
            let hitDistGoal = targetTotalDistanceMeters.map { cumulativeTraveledMeters >= $0 } ?? false
            let hitLapGoal = targetLaps.map { lapCount >= $0 } ?? false
            if !hitDistGoal && !hitLapGoal {
                isCompleted = false
                lastAdvanceTime = ProcessInfo.processInfo.systemUptime
            }
        }
        lock.unlock()
    }

    public func setRealisticMotionEnabled(_ enabled: Bool) {
        lock.lock()
        realisticMotionEnabled = enabled
        if !enabled {
            lateralOffsetMeters = 0.0
            altitudeNoiseMeters = 0.0
            paceRandomWalk = 0.0
        }
        lock.unlock()
    }

    public func setBriefStopsEnabled(_ enabled: Bool) {
        lock.lock()
        briefStopsEnabled = enabled
        if !enabled {
            briefStopRemainingSeconds = 0.0
            nextBriefStopAtCumulativeMeters = nil
        } else if nextBriefStopAtCumulativeMeters == nil {
            nextBriefStopAtCumulativeMeters = cumulativeTraveledMeters + Self.nextBriefStopInterval(for: preset)
        }
        lock.unlock()
    }

    // MARK: - 前往模式（Go To）

    /// 建立一個「停在某點」的引擎，給前往模式當作起點使用。
    /// 內部用一條 1 公尺的短路徑，並直接標記為已完成，所以會一直停在 `location`。
    public static func makeHolding(
        at location: RoutePoint,
        preset: RouteTransportPreset,
        speedMetersPerSecond: Double,
        realisticMotionEnabled: Bool,
        briefStopsEnabled: Bool
    ) -> TrajectoryDriver? {
        let nudge = RouteGeometry.offset(
            latitude: location.latitude,
            longitude: location.longitude,
            meters: 1.0,
            bearingDegrees: 0.0
        )
        let second = RoutePoint(latitude: nudge.latitude, longitude: nudge.longitude, altitude: location.altitude)
        guard let driver = TrajectoryDriver(
            points: [location, second],
            preset: preset,
            speedMetersPerSecond: speedMetersPerSecond,
            loopMode: .once,
            realisticMotionEnabled: realisticMotionEnabled,
            waitForStartLock: true,
            initialProgress: 0.0,
            targetTotalDistanceMeters: nil,
            targetLaps: nil,
            briefStopsEnabled: briefStopsEnabled
        ) else { return nil }
        driver.markHoldingAtStart()
        return driver
    }

    private func markHoldingAtStart() {
        lock.lock()
        distanceAlongPath = 0.0
        currentSpeedMps = 0.0
        isCompleted = true
        lock.unlock()
    }

    /// 目前的路段編號。
    public func currentLegIndex() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return legIndex
    }

    /// 前往模式：換成一條新路徑，從靜止開始走。
    /// 預設只走一次、走到終點就停下；多點前往可以指定迴圈方式（來回、繞圈）和停止目標（里程、圈數）。
    /// 成功時回傳新的路段編號；路徑太短或無效時回傳 nil，原本的狀態不變。
    @discardableResult
    public func retarget(
        points newPoints: [RoutePoint],
        loopMode newLoopMode: RouteLoopMode = .once,
        targetTotalDistanceMeters newTargetDistance: Double? = nil,
        targetLaps newTargetLaps: Int? = nil,
        atMonotonicTime now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Int? {
        guard let geometry = Self.buildGeometry(from: newPoints) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        points = geometry.points
        segmentLengths = geometry.lengths
        cumulativeDistances = geometry.cumulative
        segmentBearings = geometry.bearings
        totalDistanceMeters = geometry.total

        // 頭尾相距 30 公尺內視為閉合路線（跟 init 一樣），繞圈時不用瞬移回起點。
        var turns = geometry.turns
        let closed = newLoopMode == .loop
            && geometry.points.count >= 3
            && RouteGeometry.distanceMeters(from: geometry.points[0], to: geometry.points[geometry.points.count - 1]) <= 30.0
        if closed, geometry.bearings.count >= 2 {
            let wrapTurn = RouteGeometry.turnAngleDegrees(
                from: geometry.bearings[geometry.bearings.count - 1],
                to: geometry.bearings[0]
            )
            turns[0] = wrapTurn
            turns[turns.count - 1] = wrapTurn
        }
        vertexTurnAngles = turns
        isClosedCircuit = closed

        loopMode = newLoopMode
        targetTotalDistanceMeters = newTargetDistance.flatMap { $0 >= 10.0 ? $0 : nil }
        targetLaps = newLoopMode == .once ? nil : newTargetLaps.flatMap { $0 >= 1 ? $0 : nil }
        distanceAlongPath = 0.0
        cumulativeTraveledMeters = 0.0
        currentSpeedMps = 0.0
        isCompleted = false
        isReversing = false
        isPaused = false
        lapCount = 1
        lateralOffsetMeters = 0.0
        briefStopRemainingSeconds = 0.0
        nextBriefStopAtCumulativeMeters = briefStopsEnabled ? Self.nextBriefStopInterval(for: preset) : nil
        lastAdvanceTime = now
        legIndex += 1
        return legIndex
    }

    /// 前往模式：立刻停在目前所在的位置（不回到真實位置）。回傳停下的位置。
    @discardableResult
    public func haltInPlace() -> TargetLocation {
        lock.lock()
        defer { lock.unlock() }
        currentSpeedMps = 0.0
        briefStopRemainingSeconds = 0.0
        isCompleted = true
        isPaused = false
        legIndex += 1
        let sample = sampleAtDistanceLocked(distanceAlongPath, reversing: isReversing)
        lastEmittedLocation = TargetLocation(
            latitude: sample.latitude,
            longitude: sample.longitude,
            altitude: sample.altitude,
            speedKnots: 0.0,
            courseDegrees: 0.0
        )
        return lastEmittedLocation
    }

    private struct PathGeometry {
        let points: [RoutePoint]
        let lengths: [Double]
        let cumulative: [Double]
        let bearings: [Double]
        let turns: [Double]
        let total: Double
    }

    /// 與 init 相同的路徑整理方式（去除重複點、計算各段長度、方位與轉彎角度），給 retarget 使用。
    private static func buildGeometry(from rawPoints: [RoutePoint]) -> PathGeometry? {
        var cleaned: [RoutePoint] = []
        cleaned.reserveCapacity(rawPoints.count)
        for pt in rawPoints {
            if let prev = cleaned.last, RouteGeometry.distanceMeters(from: prev, to: pt) < 0.25 {
                continue
            }
            cleaned.append(pt)
        }
        guard cleaned.count >= 2 else { return nil }

        let segCount = cleaned.count - 1
        var lengths = [Double](repeating: 0, count: segCount)
        var cumulative = [Double](repeating: 0, count: cleaned.count)
        var bearings = [Double](repeating: 0, count: segCount)
        var running = 0.0
        for i in 0..<segCount {
            let len = RouteGeometry.distanceMeters(from: cleaned[i], to: cleaned[i + 1])
            lengths[i] = len
            running += len
            cumulative[i + 1] = running
            bearings[i] = RouteGeometry.bearingDegrees(from: cleaned[i], to: cleaned[i + 1])
        }
        guard running > 0.5 else { return nil }

        var turns = [Double](repeating: 0, count: cleaned.count)
        if cleaned.count >= 3 {
            for i in 1..<(cleaned.count - 1) {
                turns[i] = RouteGeometry.turnAngleDegrees(from: bearings[i - 1], to: bearings[i])
            }
        }
        return PathGeometry(
            points: cleaned,
            lengths: lengths,
            cumulative: cumulative,
            bearings: bearings,
            turns: turns,
            total: running
        )
    }

    /// Advances the trajectory smoothly to `now` (monotonic uptime seconds) and returns the next NMEA target.
    public func advance(toMonotonicTime now: TimeInterval, stationaryJitter: Bool) -> TrajectoryStep {
        lock.lock()
        defer { lock.unlock() }

        let dt: TimeInterval
        if let prev = lastAdvanceTime {
            dt = min(5.0, max(0.0, now - prev))
        } else {
            dt = 0.0
        }
        lastAdvanceTime = now

        var didTeleportLap = false

        if isWaitingForStartLock || isPaused || isCompleted {
            currentSpeedMps = 0.0
            let sample = sampleAtDistanceLocked(distanceAlongPath, reversing: isReversing)
            var loc = TargetLocation(
                latitude: sample.latitude,
                longitude: sample.longitude,
                altitude: sample.altitude,
                speedKnots: 0.0,
                courseDegrees: 0.0
            )
            if stationaryJitter {
                loc = CoordinateTransform.applyMicroJitter(to: loc)
            }
            lastEmittedLocation = loc
            let progress = makeProgressLocked(location: loc, bearing: sample.bearing)
            return TrajectoryStep(location: loc, progress: progress, didTeleportLap: false)
        }

        // Handle simulated brief stop (e.g. traffic light / crosswalk / water break).
        if briefStopRemainingSeconds > 0 {
            briefStopRemainingSeconds = max(0.0, briefStopRemainingSeconds - dt)
            currentSpeedMps = 0.0
            let sample = sampleAtDistanceLocked(distanceAlongPath, reversing: isReversing)
            var loc = TargetLocation(
                latitude: sample.latitude,
                longitude: sample.longitude,
                altitude: sample.altitude,
                speedKnots: 0.0,
                courseDegrees: 0.0
            )
            if stationaryJitter {
                loc = CoordinateTransform.applyMicroJitter(to: loc)
            }
            lastEmittedLocation = loc
            let progress = makeProgressLocked(location: loc, bearing: sample.bearing)
            return TrajectoryStep(location: loc, progress: progress, didTeleportLap: false)
        }

        // Compute realistic instantaneous target speed (pace wave + turn deceleration + endpoint braking).
        let targetSpeed = computeDesiredSpeedLocked(dt: dt)
        if dt > 0 {
            let maxDelta = preset.maxAccelerationMps2 * dt
            if targetSpeed > currentSpeedMps {
                currentSpeedMps = min(targetSpeed, currentSpeedMps + maxDelta)
            } else {
                currentSpeedMps = max(targetSpeed, currentSpeedMps - maxDelta * 1.4)
            }
            // Keep gentle minimum forward motion while actively moving so we never stall on a hairpin.
            currentSpeedMps = max(min(baseSpeedMps, 0.35), currentSpeedMps)
            elapsedMovingTime += dt
        } else if currentSpeedMps <= 0 {
            currentSpeedMps = realisticMotionEnabled ? min(baseSpeedMps, max(0.4, baseSpeedMps * 0.35)) : baseSpeedMps
        }

        var stepMeters = currentSpeedMps * dt
        var reachedGoalDistance = false
        if let goalDist = targetTotalDistanceMeters {
            let remainingGoal = goalDist - cumulativeTraveledMeters
            if remainingGoal <= 0.0 {
                stepMeters = 0.0
                reachedGoalDistance = true
            } else if stepMeters >= remainingGoal {
                stepMeters = remainingGoal
                reachedGoalDistance = true
            }
        }

        if stepMeters > 0 {
            var remainingStep = stepMeters
            var actualMovedMeters = 0.0
            var iterations = 0
            while remainingStep > 1e-9 && !isCompleted && iterations < 64 {
                iterations += 1
                if !isReversing {
                    let distToEnd = max(0.0, totalDistanceMeters - distanceAlongPath)
                    if remainingStep < distToEnd {
                        distanceAlongPath += remainingStep
                        actualMovedMeters += remainingStep
                        remainingStep = 0.0
                    } else {
                        actualMovedMeters += distToEnd
                        remainingStep -= distToEnd
                        switch loopMode {
                        case .once:
                            distanceAlongPath = totalDistanceMeters
                            currentSpeedMps = 0.0
                            isCompleted = true
                            remainingStep = 0.0
                        case .roundTrip:
                            distanceAlongPath = totalDistanceMeters
                            isReversing = true
                            currentSpeedMps *= 0.45
                        case .loop:
                            if let maxLaps = targetLaps, lapCount >= maxLaps {
                                distanceAlongPath = totalDistanceMeters
                                currentSpeedMps = 0.0
                                isCompleted = true
                                remainingStep = 0.0
                            } else {
                                distanceAlongPath = 0.0
                                lapCount += 1
                                if !isClosedCircuit {
                                    didTeleportLap = true
                                    currentSpeedMps *= 0.5
                                }
                            }
                        }
                    }
                } else {
                    let distToStart = max(0.0, distanceAlongPath)
                    if remainingStep < distToStart {
                        distanceAlongPath -= remainingStep
                        actualMovedMeters += remainingStep
                        remainingStep = 0.0
                    } else {
                        actualMovedMeters += distToStart
                        remainingStep -= distToStart
                        if loopMode == .once {
                            distanceAlongPath = 0.0
                            isReversing = false
                            currentSpeedMps = 0.0
                            isCompleted = true
                            remainingStep = 0.0
                        } else if let maxLaps = targetLaps, lapCount >= maxLaps {
                            distanceAlongPath = 0.0
                            isReversing = false
                            currentSpeedMps = 0.0
                            isCompleted = true
                            remainingStep = 0.0
                        } else {
                            distanceAlongPath = 0.0
                            isReversing = false
                            lapCount += 1
                            currentSpeedMps *= 0.45
                        }
                    }
                }
            }
            cumulativeTraveledMeters += actualMovedMeters
        }

        let movementSpeedMps = currentSpeedMps
        if reachedGoalDistance {
            currentSpeedMps = 0.0
            isCompleted = true
        } else if briefStopsEnabled && !isCompleted,
                  let nextStop = nextBriefStopAtCumulativeMeters,
                  cumulativeTraveledMeters >= nextStop {
            briefStopRemainingSeconds = Self.briefStopDuration(for: preset)
            nextBriefStopAtCumulativeMeters = cumulativeTraveledMeters + Self.nextBriefStopInterval(for: preset)
            currentSpeedMps = 0.0
        }

        let previousEmitted = lastEmittedLocation
        let sample = sampleAtDistanceLocked(distanceAlongPath, reversing: isReversing)
        var lat = sample.latitude
        var lon = sample.longitude
        var alt = sample.altitude

        if realisticMotionEnabled && !isCompleted {
            // Smooth perpendicular lateral GPS meander, gently damped in tight corners so curved
            // hand-drawn loops stay centered and never wobble outward against the turn tangent.
            let cornerCalm = upcomingTurnSpeedFactorLocked(lookAheadMeters: 12.0)
            let maxDrift = preset.lateralDriftMeters * cornerCalm
            let stepDrift = Double.random(in: -0.14...0.14) * max(0.4, min(1.5, dt)) * cornerCalm
            lateralOffsetMeters = max(-maxDrift, min(maxDrift, lateralOffsetMeters * 0.86 + stepDrift))
            let perpBearing = (sample.bearing + 90.0).truncatingRemainder(dividingBy: 360.0)
            let drifted = RouteGeometry.offset(
                latitude: lat,
                longitude: lon,
                meters: lateralOffsetMeters,
                bearingDegrees: perpBearing
            )
            lat = drifted.latitude
            lon = drifted.longitude

            let altStep = Double.random(in: -0.10...0.10)
            altitudeNoiseMeters = max(-0.35, min(0.35, altitudeNoiseMeters * 0.85 + altStep))
            alt = min(50_000.0, max(-500.0, alt + altitudeNoiseMeters))
        }

        // Derive emitted $GPRMC course & speed from actual geodesic displacement (prev -> cur)
        // whenever moving smoothly so $GPGGA position and $GPRMC velocity vector stay 100%
        // kinematically consistent for iOS locationd / CLNmeaScreener Kalman filtering.
        let prevPt = RoutePoint(
            latitude: previousEmitted.latitude,
            longitude: previousEmitted.longitude,
            altitude: previousEmitted.altitude
        )
        let curPt = RoutePoint(latitude: lat, longitude: lon, altitude: alt)
        let actualStepDist = RouteGeometry.distanceMeters(from: prevPt, to: curPt)
        let useDisplacementKinematics = !isCompleted && !didTeleportLap && dt > 0.05 && actualStepDist >= 0.25

        let emittedSpeedMps: Double
        let emittedCourse: Double
        if isCompleted {
            emittedSpeedMps = 0.0
            emittedCourse = 0.0
        } else if useDisplacementKinematics {
            emittedCourse = RouteGeometry.bearingDegrees(from: prevPt, to: curPt)
            let chordSpeedMps = actualStepDist / dt
            let refSpeed = max(currentSpeedMps, movementSpeedMps)
            let lowerBound = max(0.2, refSpeed * 0.75)
            let upperBound = max(lowerBound, min(baseSpeedMps * 1.35, refSpeed * 1.25))
            emittedSpeedMps = min(upperBound, max(lowerBound, chordSpeedMps))
        } else {
            emittedSpeedMps = currentSpeedMps
            emittedCourse = (currentSpeedMps * RouteGeometry.mpsToKnots < 0.05) ? 0.0 : sample.bearing
        }

        let emittedSpeedKnots = emittedSpeedMps * RouteGeometry.mpsToKnots
        let loc = TargetLocation(
            latitude: lat,
            longitude: lon,
            altitude: alt,
            speedKnots: emittedSpeedKnots,
            courseDegrees: emittedCourse
        )
        lastEmittedLocation = loc
        let displayBearing = useDisplacementKinematics ? emittedCourse : sample.bearing
        let progress = makeProgressLocked(location: loc, bearing: displayBearing)
        return TrajectoryStep(location: loc, progress: progress, didTeleportLap: didTeleportLap)
    }

    private func computeDesiredSpeedLocked(dt: TimeInterval) -> Double {
        guard realisticMotionEnabled else { return baseSpeedMps }

        // 1. Organic pace variation: smooth dual-harmonic wave + low-pass bounded random walk.
        let variance = preset.paceVarianceFraction
        if dt > 0 {
            let walkStep = Double.random(in: -0.025...0.025) * min(2.0, max(0.2, dt))
            paceRandomWalk = max(-variance * 0.6, min(variance * 0.6, paceRandomWalk * 0.92 + walkStep))
        }
        let harmonic = (sin(elapsedMovingTime * 0.21) * 0.6 + sin(elapsedMovingTime * 0.073 + 1.3) * 0.4) * variance * 0.55
        var factor = 1.0 + harmonic + paceRandomWalk

        // 2. Look-ahead turn deceleration.
        let lookAhead = min(45.0, max(8.0, baseSpeedMps * 3.0))
        let turnFactor = upcomingTurnSpeedFactorLocked(lookAheadMeters: lookAhead)
        factor *= turnFactor

        // 3. Smooth braking when approaching stop/turnaround or target total distance.
        var remainingToStop = isReversing ? distanceAlongPath : (totalDistanceMeters - distanceAlongPath)
        var shouldBrakeAtEnd = (loopMode == .once || loopMode == .roundTrip || !isClosedCircuit)
        if let maxLaps = targetLaps, lapCount >= maxLaps {
            shouldBrakeAtEnd = true
        }
        if let goalDist = targetTotalDistanceMeters {
            let remainingGoal = max(0.0, goalDist - cumulativeTraveledMeters)
            if !shouldBrakeAtEnd || remainingGoal < remainingToStop {
                remainingToStop = remainingGoal
                shouldBrakeAtEnd = true
            }
        }
        let brakeZone = min(30.0, max(6.0, baseSpeedMps * 2.5))
        if shouldBrakeAtEnd, remainingToStop < brakeZone {
            let ratio = max(0.0, min(1.0, remainingToStop / brakeZone))
            let brakeFactor = 0.35 + 0.65 * sqrt(ratio)
            factor = min(factor, brakeFactor)
        }

        return max(0.35, baseSpeedMps * factor)
    }

    private func upcomingTurnSpeedFactorLocked(lookAheadMeters: Double) -> Double {
        let floorFactor = preset.sharpTurnSpeedFactor
        var minFactor = 1.0

        if !isReversing {
            let windowEnd = distanceAlongPath + lookAheadMeters
            for idx in 1..<(points.count - 1) {
                let d = cumulativeDistances[idx]
                if d < distanceAlongPath - 3.0 { continue }
                if d > windowEnd { break }
                let angle = vertexTurnAngles[idx]
                if angle <= 18.0 { continue }
                let proximity = 1.0 - max(0.0, d - distanceAlongPath) / lookAheadMeters
                let severity = min(1.0, (angle - 18.0) / 77.0) // 18° -> 0, 95°+ -> 1
                let turnMult = 1.0 - (1.0 - floorFactor) * severity * (0.45 + 0.55 * proximity)
                minFactor = min(minFactor, turnMult)
            }
            if loopMode == .loop && isClosedCircuit && windowEnd > totalDistanceMeters {
                let wrapOverflow = windowEnd - totalDistanceMeters
                for idx in 0..<(points.count - 1) {
                    let dWrapped = cumulativeDistances[idx]
                    if dWrapped > wrapOverflow { break }
                    let angle = vertexTurnAngles[idx]
                    if angle <= 18.0 { continue }
                    let distAhead = (totalDistanceMeters - distanceAlongPath) + dWrapped
                    let proximity = 1.0 - max(0.0, distAhead) / lookAheadMeters
                    let severity = min(1.0, (angle - 18.0) / 77.0)
                    let turnMult = 1.0 - (1.0 - floorFactor) * severity * (0.45 + 0.55 * proximity)
                    minFactor = min(minFactor, turnMult)
                }
            }
        } else {
            let windowStart = distanceAlongPath - lookAheadMeters
            for idx in stride(from: points.count - 2, through: 1, by: -1) {
                let d = cumulativeDistances[idx]
                if d > distanceAlongPath + 3.0 { continue }
                if d < windowStart { break }
                let angle = vertexTurnAngles[idx]
                if angle <= 18.0 { continue }
                let proximity = 1.0 - max(0.0, distanceAlongPath - d) / lookAheadMeters
                let severity = min(1.0, (angle - 18.0) / 77.0)
                let turnMult = 1.0 - (1.0 - floorFactor) * severity * (0.45 + 0.55 * proximity)
                minFactor = min(minFactor, turnMult)
            }
        }
        return minFactor
    }

    private func sampleAtDistanceLocked(
        _ distance: Double,
        reversing: Bool
    ) -> (latitude: Double, longitude: Double, altitude: Double, bearing: Double) {
        let clamped = min(totalDistanceMeters, max(0.0, distance))

        // Binary search cumulativeDistances for active segment.
        var lo = 0
        var hi = segmentLengths.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cumulativeDistances[mid] <= clamped {
                lo = mid
            } else {
                hi = mid - 1
            }
        }

        let segIdx = min(segmentLengths.count - 1, max(0, lo))
        let segLen = segmentLengths[segIdx]
        let localDist = clamped - cumulativeDistances[segIdx]
        let t = segLen > 1e-6 ? min(1.0, max(0.0, localDist / segLen)) : 0.0

        let a = points[segIdx]
        let b = points[segIdx + 1]
        let lat = a.latitude + (b.latitude - a.latitude) * t
        let lon = a.longitude + (b.longitude - a.longitude) * t
        let alt = a.altitude + (b.altitude - a.altitude) * t
        let forwardBearing = segmentBearings[segIdx]
        let bearing = reversing ? (forwardBearing + 180.0).truncatingRemainder(dividingBy: 360.0) : forwardBearing
        return (lat, lon, alt, bearing)
    }

    private func makeProgressLocked(location: TargetLocation, bearing: Double) -> TrajectoryProgress {
        let ratio: Double
        if let goalDist = targetTotalDistanceMeters, goalDist > 0 {
            ratio = min(1.0, max(0.0, cumulativeTraveledMeters / goalDist))
        } else if let maxLaps = targetLaps, maxLaps > 0, loopMode != .once {
            let lapFrac: Double
            if loopMode == .roundTrip {
                let legProgress = totalDistanceMeters > 0 ? min(1.0, max(0.0, distanceAlongPath / totalDistanceMeters)) : 0.0
                lapFrac = isReversing ? (0.5 + 0.5 * (1.0 - legProgress)) : (0.5 * legProgress)
            } else {
                lapFrac = totalDistanceMeters > 0 ? min(1.0, max(0.0, distanceAlongPath / totalDistanceMeters)) : 0.0
            }
            let overall = isCompleted ? 1.0 : ((Double(max(0, lapCount - 1)) + lapFrac) / Double(maxLaps))
            ratio = min(1.0, max(0.0, overall))
        } else {
            ratio = totalDistanceMeters > 0 ? min(1.0, max(0.0, distanceAlongPath / totalDistanceMeters)) : 0.0
        }
        return TrajectoryProgress(
            currentLocation: location,
            traveledMeters: distanceAlongPath,
            cumulativeTraveledMeters: cumulativeTraveledMeters,
            totalDistanceMeters: totalDistanceMeters,
            targetTotalDistanceMeters: targetTotalDistanceMeters,
            targetLaps: targetLaps,
            progress: ratio,
            currentSpeedMps: currentSpeedMps,
            bearingDegrees: bearing,
            lapCount: lapCount,
            isPaused: isPaused,
            isBriefStopping: briefStopRemainingSeconds > 0,
            isWaitingForStartLock: isWaitingForStartLock,
            isCompleted: isCompleted,
            isReversing: isReversing,
            legIndex: legIndex
        )
    }
}
