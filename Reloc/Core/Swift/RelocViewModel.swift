import Combine
import CoreLocation
import Foundation
import MapKit
import Network
import SwiftUI
import UIKit

public enum InjectionPhase: Equatable, Sendable {
    case idle
    case connecting
    case waitingSubscription
    case injectingPendingLock
    case activeConfirmed
}

@MainActor
public final class RelocViewModel: ObservableObject {
    public static let shared = RelocViewModel()

    public let store = CredentialStore()
    public let coreLocation = LiveCoreLocationMonitor()
    private let keepAlive = BackgroundKeepAlive()
    private let geocoder = CLGeocoder()
    private var cancellables = Set<AnyCancellable>()

    @Published public var selectedTab: Int = 0

    @Published public var intervalSeconds: Double {
        didSet { store.intervalSeconds = intervalSeconds }
    }
    @Published public var durationSeconds: Double {
        didSet { store.durationSeconds = durationSeconds }
    }
    @Published public var gcj02CorrectionEnabled: Bool {
        didSet {
            store.gcj02CorrectionEnabled = gcj02CorrectionEnabled
            rebuildCachedRouteMapCoordinates()
        }
    }
    @Published public var microJitterEnabled: Bool {
        didSet {
            store.microJitterEnabled = microJitterEnabled
            session?.setMicroJitterEnabled(microJitterEnabled)
        }
    }
    @Published public var backgroundLocationIndicatorEnabled: Bool {
        didSet {
            store.backgroundLocationIndicatorEnabled = backgroundLocationIndicatorEnabled
            keepAlive.setBackgroundIndicatorEnabled(backgroundLocationIndicatorEnabled)
        }
    }
    @Published public var appearanceMode: AppAppearanceMode {
        didSet { store.appearanceMode = appearanceMode }
    }
    @Published public var appLanguage: AppLanguage {
        didSet {
            store.appLanguage = appLanguage
            Self.applyLayoutDirection(isRTL: appLanguage.isRTL)
            if !isCurrentInspectedFavorite {
                reverseGeocode(wgsLocation: inspectedLocation)
            }
        }
    }

    public static func applyLayoutDirection(isRTL: Bool) {
        let semantic: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight
        UIView.appearance().semanticContentAttribute = semantic
        UINavigationBar.appearance().semanticContentAttribute = semantic
        UITabBar.appearance().semanticContentAttribute = semantic
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.semanticContentAttribute = semantic
                window.rootViewController?.view.semanticContentAttribute = semantic
            }
        }
    }
    @Published public var mapStyle: MapDisplayStyle {
        didSet { store.mapStyle = mapStyle }
    }
    @Published public var mapSource: MapSource {
        didSet {
            store.mapSource = mapSource
            rebuildCachedRouteMapCoordinates()
        }
    }
    @Published public var refreshCountdownPreset: RefreshCountdownPreset {
        didSet { store.refreshCountdownPreset = refreshCountdownPreset }
    }

    // MARK: - Target & Selected Location (WGS-84)
    /// The location currently being sent to the iPhone (or ready to send).
    @Published public var targetLocation: TargetLocation {
        didSet {
            store.lastTargetLocation = targetLocation
            pushLocationToSession()
        }
    }
    /// Candidate pin dropped on the map while a session is already active (allows browsing before tapping Update).
    @Published public var pendingLocation: TargetLocation?
    @Published public var selectedPlaceName: String = L10n.tr("map.selected_place")
    @Published public var selectedPlaceAddress: String = ""

    // MARK: - Favorites, Recents (30), Saved Routes, & Recovery
    @Published public var favorites: [FavoriteLocation] = []
    @Published public var recents: [RecentLocation] = []
    @Published public var savedRoutes: [SavedRoute] = []
    @Published public var interruptedSession: InterruptedSessionRecord?

    // MARK: - Trajectory / Route Simulation State
    @Published public var controlMode: LocationControlMode = .fixed {
        didSet {
            if controlMode != .route {
                isFreehandDrawing = false
            }
        }
    }
    @Published public var routeCreationMode: RouteCreationMode = .road {
        didSet {
            if routeCreationMode == .road {
                isFreehandDrawing = false
            } else if routeCreationMode == .freehand && !isRouteSessionActive && plannedRoutePoints.count < 2 {
                isFreehandDrawing = true
            }
        }
    }
    @Published public var isFreehandDrawing = false {
        didSet {
            if !isFreehandDrawing {
                isFreehandAppending = false
            }
        }
    }
    @Published public var isFreehandAppending = false
    /// 從工具面板打開的手繪：畫好存成收藏，不會切到軌跡模式。
    @Published public private(set) var isStandaloneFreehandEditing = false
    @Published public var activeSavedRouteID: UUID? = nil
    @Published public var routeWaypoints: [RouteWaypoint] = [] {
        didSet { rebuildCachedRouteMapCoordinates() }
    }
    @Published public var plannedRoutePoints: [RoutePoint] = [] {
        didSet { rebuildCachedRouteMapCoordinates() }
    }
    @Published public var plannedRouteDistanceMeters: Double = 0
    @Published public var isPlanningRoute = false
    @Published public var routePlanningNotice: String?
    @Published public var importedRouteTitle: String?
    @Published public var pendingCameraFocus: CLLocationCoordinate2D?
    private var freehandBasePoints: [RoutePoint] = []
    private var freehandUndoStack: [[RoutePoint]] = []
    private var isCurrentRouteImportedGPX = false
    private var importedGPXWaypoints: [RouteWaypoint] = []
    private var cachedRouteMapPolyline: [CLLocationCoordinate2D] = []
    private var cachedRouteMapWaypoints: [CLLocationCoordinate2D] = []
    /// 前往模式這一段要走的路徑（WGS-84），以及換算成地圖座標後的快取。
    private var goToPathPoints: [RoutePoint] = []
    private var cachedGoToMapPolyline: [CLLocationCoordinate2D] = []
    private var cachedGoToMapWaypoints: [CLLocationCoordinate2D] = []
    public var isCurrentRouteFreehand: Bool {
        routeCreationMode == .freehand || !freehandBasePoints.isEmpty
    }
    public var canUndoFreehandRoute: Bool {
        !freehandBasePoints.isEmpty || !freehandUndoStack.isEmpty
    }
    public var canContinueFreehandRoute: Bool {
        !isRouteSessionActive && !freehandBasePoints.isEmpty
    }
    public var freehandContinuationHeadMapCoordinate: CLLocationCoordinate2D? {
        guard isFreehandDrawing, isFreehandAppending, let first = freehandBasePoints.first else {
            return nil
        }
        return toMapCoordinate(first.coordinate)
    }
    public var freehandContinuationTailMapCoordinate: CLLocationCoordinate2D? {
        guard isFreehandDrawing, isFreehandAppending, freehandBasePoints.count >= 2 else {
            return nil
        }
        if freehandBasePoints.count >= 3,
           let first = freehandBasePoints.first,
           let last = freehandBasePoints.last,
           RouteGeometry.distanceMeters(from: first, to: last) < 2.5 {
            return toMapCoordinate(freehandBasePoints[freehandBasePoints.count - 2].coordinate)
        }
        return freehandBasePoints.last.map { toMapCoordinate($0.coordinate) }
    }
    @Published public var routePreset: RouteTransportPreset {
        didSet {
            store.routePreset = routePreset
            if oldValue != routePreset {
                if !suppressRouteReplan {
                    routeSpeedMps = routePreset.defaultSpeedMps
                }
                session?.setTrajectoryPreset(routePreset)
                if !suppressRouteReplan && !isRouteSessionActive && freehandBasePoints.isEmpty && routeWaypoints.count >= 2 && !oldValue.hasSameRoadTopology(as: routePreset) {
                    replanCurrentRoute()
                }
            }
        }
    }
    @Published public var routeSpeedMps: Double {
        didSet {
            scheduleSpeedPersistence()
            session?.setTrajectorySpeed(routeSpeedMps)
        }
    }
    @Published public var routeLoopMode: RouteLoopMode {
        didSet {
            store.routeLoopMode = routeLoopMode
            if isRouteSessionActive {
                session?.setTrajectoryLoopMode(routeLoopMode)
            }
            if !suppressRouteReplan && !isRouteSessionActive {
                if !freehandBasePoints.isEmpty {
                    rebuildFreehandRouteForLoopMode()
                } else if routeWaypoints.count >= 3 && (oldValue == .loop || routeLoopMode == .loop) {
                    replanCurrentRoute()
                }
            }
        }
    }
    @Published public var routeRealisticMotionEnabled: Bool {
        didSet {
            store.routeRealisticMotionEnabled = routeRealisticMotionEnabled
            session?.setTrajectoryRealisticMotion(routeRealisticMotionEnabled)
        }
    }
    @Published public var routeStopGoalKind: RouteStopGoalKind {
        didSet { store.routeStopGoalKind = routeStopGoalKind }
    }
    @Published public var routeTargetDistanceKm: Double {
        didSet { store.routeTargetDistanceKm = routeTargetDistanceKm }
    }
    @Published public var routeTargetLaps: Int {
        didSet { store.routeTargetLaps = routeTargetLaps }
    }
    @Published public var routeBriefStopsEnabled: Bool {
        didSet {
            store.routeBriefStopsEnabled = routeBriefStopsEnabled
            session?.setTrajectoryBriefStops(routeBriefStopsEnabled)
        }
    }
    @Published public var routeStartProgress: Double = 0.0
    @Published public var trajectoryProgress: TrajectoryProgress?
    @Published public var isRouteSessionActive = false

    // MARK: - 前往模式（Go To）State
    /// 前往模式的模擬是否正在進行（從「設為起點」到「結束模擬」之間都是 true）。
    @Published public var isGoToSessionActive = false
    /// 前往模式目前的狀態：停留中 / 規劃路線中 / 移動中。
    @Published public private(set) var goToPhase: GoToPhase = .idle
    /// 前往模式的路徑方式（貼路 / 直線），會記住上次的選擇。
    @Published public var goToPathMode: GoToPathMode = RelocViewModel.loadSavedGoToPathMode() {
        didSet { UserDefaults.standard.set(goToPathMode.rawValue, forKey: Self.goToPathModeKey) }
    }
    nonisolated private static let goToPathModeKey = "reloc.goto.pathMode"
    nonisolated private static func loadSavedGoToPathMode() -> GoToPathMode {
        let raw = UserDefaults.standard.string(forKey: goToPathModeKey) ?? ""
        return GoToPathMode(rawValue: raw) ?? .road
    }
    /// 這一段要前往的目的地（移動中顯示用）。
    @Published public private(set) var goToDestination: TargetLocation?
    /// 貼路規劃失敗、改走直線等提示。
    @Published public private(set) var goToNotice: String?
    /// 目前這一段的路段編號，用來忽略舊路段遲到的進度回報。
    @Published public private(set) var goToActiveLegIndex: Int = 0
    private var goToDriver: TrajectoryDriver?
    private var goToPlanningTask: Task<Void, Never>?

    // MARK: - 單點 / 多點前往：迴圈、多點圖釘、收藏路線
    /// 多點前往最多可以放幾個圖釘。
    public static let multiGoToMaxPins = 20
    /// 多點前往在地圖上依序點下的圖釘（出發後不能改，要中止重排）。
    @Published public private(set) var multiGoToPins: [RouteWaypoint] = [] {
        didSet { rebuildMultiGoToMapCache() }
    }
    /// 多點前往選用的收藏路線（手繪或 GPX）；選了收藏路線就不用圖釘。
    @Published public private(set) var multiGoToSavedRouteID: UUID? = nil {
        didSet { rebuildMultiGoToMapCache() }
    }
    /// 單點前往的迴圈方式：走一次 / 來回。
    @Published public var singleGoToLoopMode: RouteLoopMode = RelocViewModel.loadGoToLoopMode(key: RelocViewModel.singleGoToLoopKey, allowLoop: false) {
        didSet { UserDefaults.standard.set(singleGoToLoopMode.rawValue, forKey: Self.singleGoToLoopKey) }
    }
    /// 多點前往的迴圈方式：走一次 / 繞圈 / 來回。
    @Published public var multiGoToLoopMode: RouteLoopMode = RelocViewModel.loadGoToLoopMode(key: RelocViewModel.multiGoToLoopKey, allowLoop: true) {
        didSet {
            UserDefaults.standard.set(multiGoToLoopMode.rawValue, forKey: Self.multiGoToLoopKey)
            rebuildMultiGoToMapCache()
        }
    }
    /// 目前（或剛剛）這一段是不是多點前往出發的。
    @Published public private(set) var isMultiGoToLegActive = false
    /// 這一段用的迴圈方式（出發時記下來，顯示用）。
    @Published public private(set) var goToActiveLoopMode: RouteLoopMode = .once
    nonisolated private static let singleGoToLoopKey = "reloc.goto.single.loopMode"
    nonisolated private static let multiGoToLoopKey = "reloc.goto.multi.loopMode"
    nonisolated private static func loadGoToLoopMode(key: String, allowLoop: Bool) -> RouteLoopMode {
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        let mode = RouteLoopMode(rawValue: raw) ?? .once
        if mode == .loop && !allowLoop { return .once }
        return mode
    }
    private var cachedMultiGoToMapPins: [CLLocationCoordinate2D] = []
    private var cachedMultiGoToPreviewPolyline: [CLLocationCoordinate2D] = []

    /// 由移動引擎（TrajectoryDriver）驅動的模擬：軌跡模式或前往模式。
    public var isTrajectoryDrivenSession: Bool {
        isRouteSessionActive || isGoToSessionActive
    }

    // MARK: - Joystick (Free-Roam) Simulation State
    @Published public var joystickSpeedMps: Double {
        didSet {
            scheduleSpeedPersistence()
            session?.setJoystickSpeed(joystickSpeedMps)
        }
    }
    @Published public var joystickCruiseLocked = false
    @Published public var isJoystickSessionActive = false
    @Published public var joystickProgress: JoystickProgress?

    // MARK: - Altitude Resolution
    @Published public var isResolvingAltitude = false

    // MARK: - Session & Diagnostics
    @Published public var snapshot = SessionSnapshot()
    @Published public var injectionPhase: InjectionPhase = .idle
    @Published public var isAccessoryLocationConfirmed = false
    @Published public var needsLocationServiceRefresh = false
    @Published public var isLocationRefreshGuideActive = false
    @Published public var isRestoringRealLocation = false
    @Published public var needsRestoreLocationRefresh = false
    @Published public var realLocationRestoredNotice = false
    @Published public private(set) var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published public private(set) var isLocationReducedAccuracy = false
    @Published public var events: [ProtocolEvent] = []
    @Published public var alertMessage: String?

    private var mfiSigner: RLMFiSigner?
    private var session: AccessoryLocationSession?
    private var lastKnownRealLocation: TargetLocation?
    private var lastPersistedRealLocation: TargetLocation?
    private let networkPathMonitor = NWPathMonitor()
    private let networkPathQueue = DispatchQueue(label: "com.reloc.netpath", qos: .utility)
    private var lastNetworkSatisfied: Bool?
    private var isAppInForeground = true
    private var pendingBackgroundSnapshot: SessionSnapshot?
    private var pendingBackgroundTrajectoryProgress: TrajectoryProgress?
    private var pendingBackgroundJoystickProgress: JoystickProgress?
    private var routePlanningTask: Task<Void, Never>?
    private var routePlanningGeneration: Int = 0
    private var suppressRouteReplan = false
    private var speedPersistTask: Task<Void, Never>?
    private var incomingURLTask: Task<Void, Never>?
    private var subscriptionPulseTask: Task<Void, Never>?
    private var lockWatchdogTask: Task<Void, Never>?
    private var postRefreshRecoveryTask: Task<Void, Never>?
    private var unexpectedStopRecoveryTask: Task<Void, Never>?
    private var refreshCountdownTask: Task<Void, Never>?
    private var locationStopDebounceTask: Task<Void, Never>?
    private var locationRefreshSawDisabled = false
    private var locationRefreshRetryCount = 0
    private var consecutiveLockLossCount = 0
    private var lastAccessoryVerticalAccuracy: Double?
    private var consecutiveVertAccIncreases = 0
    private var lastAccessoryReportedCoordinate: CLLocationCoordinate2D?
    private var lastAutoReconnectAt: TimeInterval = 0
    private let autoReconnectCooldownSeconds: TimeInterval = 90.0
    private var loggedReducedAccuracyForSession = false
    private var restoreTask: Task<Void, Never>?
    private var restoreNoticeTask: Task<Void, Never>?
    private var isRestoreRefreshGuideActive = false
    private var lastRestoreAuthStatus: CLAuthorizationStatus = .notDetermined
    private var geocodeTask: Task<Void, Never>?
    private var geocodeGeneration: Int = 0
    private var elevationTask: Task<Void, Never>?
    private var elevationGeneration: Int = 0

    public var isAlwaysLocationAuthorized: Bool {
        locationAuthorizationStatus == .authorizedAlways
    }

    /// Distance in meters between the device's last known real location and the inspected/active target.
    public var distanceFromRealLocationMeters: Double? {
        let real: TargetLocation?
        if let cached = lastKnownRealLocation {
            real = cached
        } else if let latest = coreLocation.latest, latest.isProducedByAccessory == false {
            real = TargetLocation(latitude: latest.latitude, longitude: latest.longitude, altitude: latest.altitude)
        } else {
            real = nil
        }
        guard let real else { return nil }
        let target: TargetLocation
        if snapshot.isRunning {
            target = session?.currentComparisonLocation() ?? targetLocation
        } else if controlMode == .route, let startPt = RouteGeometry.samplePoint(along: plannedRoutePoints, atProgress: routeStartProgress) {
            target = TargetLocation(latitude: startPt.latitude, longitude: startPt.longitude, altitude: startPt.altitude)
        } else {
            target = inspectedLocation
        }
        return RouteGeometry.distanceMeters(
            lat1: real.latitude,
            lon1: real.longitude,
            lat2: target.latitude,
            lon2: target.longitude
        )
    }

    /// True when the inspected pre-start target is > 15 km from the device's known real location.
    public var isInspectedLocationDistant: Bool {
        (distanceFromRealLocationMeters ?? 0) > 15_000.0
    }

    /// True when the active target is > 15 km from the device's last known real location,
    /// where iOS `CLNmeaScreener` will reject accessory NMEA whenever Wi-Fi/Cell scanning runs.
    public var isDistantFromRealLocation: Bool {
        guard let real = lastKnownRealLocation else { return false }
        let expected = session?.currentComparisonLocation() ?? targetLocation
        let dist = RouteGeometry.distanceMeters(
            lat1: real.latitude,
            lon1: real.longitude,
            lat2: expected.latitude,
            lon2: expected.longitude
        )
        return dist > 15_000.0
    }

    /// Effective PiP refresh countdown seconds (honoring Auto distant escalation or user override).
    public var effectiveRefreshCountdownSeconds: Int {
        refreshCountdownPreset.effectiveSeconds(isDistant: isDistantFromRealLocation || isInspectedLocationDistant)
    }

    public var effectiveRouteTargetDistanceMeters: Double? {
        routeStopGoalKind == .distance ? max(200.0, routeTargetDistanceKm * 1000.0) : nil
    }

    public var effectiveRouteTargetLaps: Int? {
        routeStopGoalKind == .laps && routeLoopMode != .once ? max(1, routeTargetLaps) : nil
    }

    public init() {
        self.intervalSeconds = store.intervalSeconds
        self.durationSeconds = store.durationSeconds
        self.gcj02CorrectionEnabled = store.gcj02CorrectionEnabled
        self.microJitterEnabled = store.microJitterEnabled
        self.backgroundLocationIndicatorEnabled = store.backgroundLocationIndicatorEnabled
        self.appearanceMode = store.appearanceMode
        self.appLanguage = store.appLanguage
        self.mapStyle = store.mapStyle
        self.mapSource = store.mapSource
        self.refreshCountdownPreset = store.refreshCountdownPreset
        self.targetLocation = store.lastTargetLocation
        // 跑步已經合併進步行：舊設定是跑步的就當步行（速度照舊）。
        let storedPreset = store.routePreset
        let initialPreset: RouteTransportPreset = storedPreset == .running ? .walking : storedPreset
        self.routePreset = initialPreset
        self.routeSpeedMps = store.routeSpeedMps
        self.routeLoopMode = store.routeLoopMode
        self.routeRealisticMotionEnabled = store.routeRealisticMotionEnabled
        self.routeStopGoalKind = store.routeStopGoalKind
        self.routeTargetDistanceKm = store.routeTargetDistanceKm
        self.routeTargetLaps = store.routeTargetLaps
        self.routeBriefStopsEnabled = store.routeBriefStopsEnabled
        self.joystickSpeedMps = store.joystickSpeedMps
        self.favorites = store.loadFavorites()
        self.recents = store.loadRecents()
        self.savedRoutes = store.loadSavedRoutes()
        self.interruptedSession = store.loadInterruptedSession()
        self.locationAuthorizationStatus = coreLocation.authorizationStatus
        self.isLocationReducedAccuracy = coreLocation.isReducedAccuracy
        self.isAppInForeground = UIApplication.shared.applicationState != .background

        self.mfiSigner = store.loadBundledMFiSigner()
        self.lastKnownRealLocation = store.loadCachedRealLocation()
        self.lastPersistedRealLocation = self.lastKnownRealLocation
        self.keepAlive.setBackgroundIndicatorEnabled(self.backgroundLocationIndicatorEnabled)

        LocationRefreshPresenter.shared.onGuideClosed = { [weak self] in
            self?.handleRefreshGuideClosed()
        }

        // Detect offline / Airplane Mode transitions so unconfirmed distant sessions immediately
        // boost NMEA acquisition and nudge CoreLocation without requiring manual retry.
        networkPathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasSatisfied = self.lastNetworkSatisfied
                self.lastNetworkSatisfied = satisfied
                if wasSatisfied == true && !satisfied,
                   self.snapshot.isRunning,
                   !self.isAccessoryLocationConfirmed,
                   !self.isLocationRefreshGuideActive {
                    self.appendEvent(ProtocolEvent(
                        name: "network_offline_lock_boost",
                        detail: "{\"event\":\"network_offline_lock_boost\"}"
                    ))
                    self.session?.triggerFastBurst(seconds: 15.0)
                    if self.snapshot.activeSentences.isEmpty {
                        self.keepAlive.refreshAfterLocationToggle()
                    } else {
                        self.keepAlive.nudgeLocationSubscription()
                    }
                }
            }
        }
        networkPathMonitor.start(queue: networkPathQueue)

        self.keepAlive.onDiagnostic = { [weak self] event, details in
            guard let self else { return }
            var payload = details
            payload["event"] = event
            let detailText: String
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                detailText = str
            } else {
                detailText = "{\"event\":\"\(event)\"}"
            }
            self.appendEvent(ProtocolEvent(name: event, detail: detailText))
        }

        self.keepAlive.onLocationUpdate = { [weak self] loc in
            guard let self else { return }
            self.coreLocation.ingestExternalLocation(loc, publishToUI: self.isAppInForeground)
        }

        self.keepAlive.onAuthorizationChange = { [weak self] status, accuracy in
            guard let self else { return }
            self.coreLocation.syncAuthorization(status: status, accuracy: accuracy)
        }

        self.coreLocation.onTelemetryUpdate = { [weak self] telemetry in
            self?.evaluateCoreLocationConfirmation(telemetry)
        }

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isAppInForeground = false
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAppEnteredForeground()
            }
            .store(in: &cancellables)

        self.coreLocation.$authorizationStatus
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                if self.locationAuthorizationStatus != status {
                    self.locationAuthorizationStatus = status
                }
                self.isLocationReducedAccuracy = self.coreLocation.isReducedAccuracy
                self.handleCoreLocationAuthChangeForRestore(status)
            }
            .store(in: &cancellables)

        self.coreLocation.$accuracyAuthorization
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.isLocationReducedAccuracy = self.coreLocation.isReducedAccuracy
            }
            .store(in: &cancellables)

        reverseGeocode(wgsLocation: targetLocation)
    }

    deinit {
        networkPathMonitor.cancel()
    }

    private func appendEvent(_ event: ProtocolEvent) {
        events.append(event)
        if events.count > 500 {
            events.removeFirst(events.count - 500)
        }
    }

    private func scheduleSpeedPersistence() {
        speedPersistTask?.cancel()
        let routeSpeed = routeSpeedMps
        let joySpeed = joystickSpeedMps
        speedPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.store.routeSpeedMps = routeSpeed
            self.store.joystickSpeedMps = joySpeed
        }
    }

    private func handleAppEnteredForeground() {
        isAppInForeground = true
        if let pending = pendingBackgroundSnapshot {
            pendingBackgroundSnapshot = nil
            snapshot = pending
            updateInjectionPhase()
        }
        if let pendingProg = pendingBackgroundTrajectoryProgress {
            pendingBackgroundTrajectoryProgress = nil
            trajectoryProgress = pendingProg
        }
        if let pendingJoy = pendingBackgroundJoystickProgress {
            pendingBackgroundJoystickProgress = nil
            joystickProgress = pendingJoy
        }
        coreLocation.flushLatestToUI()
        if snapshot.isRunning {
            session?.wakeForImmediateReconnect()
            if isLocationRefreshGuideActive && !LocationRefreshPresenter.shared.isActive {
                handleRefreshGuideClosed()
            }
        } else if isRestoreRefreshGuideActive && !LocationRefreshPresenter.shared.isActive {
            handleRefreshGuideClosed()
        }
    }

    // MARK: - Coordinate Mapping Helpers

    /// True only when displaying Apple's native MapKit with Mainland China GCJ-02 correction enabled.
    /// Pure WGS-84 tile sources (CARTO / OSM / Esri) never apply GCJ-02 display shift.
    public var usesGCJ02MapCoordinates: Bool {
        !mapSource.isPureWGS84 && gcj02CorrectionEnabled
    }

    public func toMapCoordinate(_ wgs: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if usesGCJ02MapCoordinates {
            return CoordinateTransform.wgs84ToGCJ02(lat: wgs.latitude, lon: wgs.longitude)
        }
        return wgs
    }

    public func fromMapCoordinate(_ mapCoord: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if usesGCJ02MapCoordinates {
            return CoordinateTransform.gcj02ToWGS84(lat: mapCoord.latitude, lon: mapCoord.longitude)
        }
        return mapCoord
    }

    /// Converts a search result coordinate into canonical WGS-84.
    /// Apple's `MKLocalSearch` returns GCJ-02 for Mainland China POIs regardless of custom tile overlays,
    /// while Hong Kong, Macau, Taiwan, Japan, Korea, all overseas POIs, and OSM Nominatim results are pure WGS-84.
    public func selectSearchResultCoordinate(
        _ searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String? = nil,
        isPureWGS84: Bool = false,
        name: String? = nil,
        address: String? = nil
    ) {
        let wgs = resolveSearchCoordinateToWGS84(
            searchCoord,
            isoCountryCode: isoCountryCode,
            isPureWGS84: isPureWGS84
        )
        selectWGSLocation(
            TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: name,
            address: address,
            resolveAltitude: true
        )
    }

    private func resolveSearchCoordinateToWGS84(
        _ searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String?,
        isPureWGS84: Bool
    ) -> CLLocationCoordinate2D {
        guard !isPureWGS84 && gcj02CorrectionEnabled else { return searchCoord }
        if let code = isoCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !code.isEmpty,
           code != "CN" {
            return searchCoord
        }
        // Let gcj02ToWGS84 validate Mainland China membership in canonical WGS-84 space so
        // border POIs near Shenzhen/HK or Zhuhai/Macau whose GCJ-02 shift crosses a polygon edge invert cleanly.
        return CoordinateTransform.gcj02ToWGS84(lat: searchCoord.latitude, lon: searchCoord.longitude)
    }

    private func rebuildCachedRouteMapCoordinates() {
        cachedRouteMapPolyline = plannedRoutePoints.map { toMapCoordinate($0.coordinate) }
        cachedRouteMapWaypoints = routeWaypoints.map { toMapCoordinate($0.coordinate) }
        rebuildGoToMapPath()
        rebuildMultiGoToMapCache()
    }

    public var activeMapCoordinate: CLLocationCoordinate2D {
        if isTrajectoryDrivenSession, let loc = trajectoryProgress?.currentLocation {
            return toMapCoordinate(CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude))
        }
        if isJoystickSessionActive, let loc = joystickProgress?.currentLocation {
            return toMapCoordinate(CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude))
        }
        if controlMode == .route {
            if let preview = routeStartPreviewCoordinate {
                return preview
            }
            if let first = routeWaypoints.first {
                return toMapCoordinate(first.coordinate)
            }
        }
        return toMapCoordinate(CLLocationCoordinate2D(latitude: targetLocation.latitude, longitude: targetLocation.longitude))
    }

    /// Forward movement heading (0° = North, clockwise) for rotating the internal map arrow
    /// during trajectory simulation, joystick motion, or route start preview.
    public var activeHeadingDegrees: Double? {
        if isRouteSessionActive, let prog = trajectoryProgress {
            return prog.bearingDegrees
        }
        if isGoToSessionActive, goToPhase == .moving, let prog = trajectoryProgress {
            return prog.bearingDegrees
        }
        if isJoystickSessionActive, let prog = joystickProgress {
            return prog.headingDegrees
        }
        if controlMode == .route, routeStartPreviewCoordinate != nil, plannedRoutePoints.count >= 2 {
            return RouteGeometry.sampleBearing(along: plannedRoutePoints, atProgress: routeStartProgress)
        }
        return nil
    }

    /// Preview pin coordinate along the planned polyline when starting from mid-route (`routeStartProgress > 0`).
    public var routeStartPreviewCoordinate: CLLocationCoordinate2D? {
        guard controlMode == .route,
              !isRouteSessionActive,
              plannedRoutePoints.count >= 2,
              routeStartProgress > 0.005,
              let pt = RouteGeometry.samplePoint(along: plannedRoutePoints, atProgress: routeStartProgress) else {
            return nil
        }
        return toMapCoordinate(pt.coordinate)
    }

    public var routeMapPolylineCoordinates: [CLLocationCoordinate2D] {
        // 工具面板的手繪：畫出正在畫的路線。
        if isStandaloneFreehandEditing {
            return cachedRouteMapPolyline
        }
        // 前往模式：移動中畫出這一段的路徑。
        if isGoToSessionActive && goToPhase == .moving {
            return cachedGoToMapPolyline
        }
        // 多點前往還沒出發：預覽圖釘連線或收藏路線。
        if controlMode == .multiGoTo && !isRouteSessionActive && !isJoystickSessionActive {
            if multiGoToSavedRoute == nil, isGoToSessionActive, !cachedMultiGoToPreviewPolyline.isEmpty {
                return [activeMapCoordinate] + cachedMultiGoToPreviewPolyline
            }
            return cachedMultiGoToPreviewPolyline.count >= 2 ? cachedMultiGoToPreviewPolyline : []
        }
        if isGoToSessionActive {
            return []
        }
        guard controlMode == .route || isRouteSessionActive else { return [] }
        return cachedRouteMapPolyline
    }

    public var routeMapWaypointCoordinates: [CLLocationCoordinate2D] {
        if isStandaloneFreehandEditing {
            return cachedRouteMapWaypoints
        }
        // 多點前往：圖釘一直顯示（出發後也是），收藏路線顯示起點、終點。
        if controlMode == .multiGoTo && !isRouteSessionActive && !isJoystickSessionActive
            && (!isGoToSessionActive || goToPhase == .idle || isMultiGoToLegActive) {
            return cachedMultiGoToMapPins
        }
        // 前往模式：移動中標出這一段的起點與目的地。
        if isGoToSessionActive {
            return goToPhase == .moving ? cachedGoToMapWaypoints : []
        }
        guard controlMode == .route || isRouteSessionActive else { return [] }
        return cachedRouteMapWaypoints
    }

    /// 地圖上的路線圖釘要不要全部標數字（多點前往的圖釘）。
    public var routeMapWaypointsNumbered: Bool {
        controlMode == .multiGoTo && multiGoToSavedRoute == nil && !isStandaloneFreehandEditing
            && !isRouteSessionActive && !isJoystickSessionActive
    }

    public var canDragRouteWaypoints: Bool {
        controlMode == .route && !isRouteSessionActive && !isFreehandDrawing && freehandBasePoints.isEmpty && !routeWaypoints.isEmpty
    }

    public var canStartRouteSession: Bool {
        mfiSigner != nil
            && !snapshot.isRunning
            && !isPlanningRoute
            && plannedRoutePoints.count >= 2
            && plannedRouteDistanceMeters >= 1.0
    }

    public var currentLiveCoordinateSummary: TargetLocation {
        if isTrajectoryDrivenSession, let loc = trajectoryProgress?.currentLocation {
            return loc
        }
        if isJoystickSessionActive, let loc = joystickProgress?.currentLocation {
            return loc
        }
        return targetLocation
    }

    // MARK: - Trajectory Route Planning & Saved Routes

    public func addRouteWaypoint(fromMapCoordinate mapCoord: CLLocationCoordinate2D, name: String? = nil) {
        guard !isRouteSessionActive else { return }
        let wgs = fromMapCoordinate(mapCoord)
        let defaultName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (defaultName?.isEmpty == false)
            ? defaultName!
            : String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        addRouteWaypointWGS(
            RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: resolvedName
        )
    }

    public func addRouteWaypoint(
        fromSearchCoordinate searchCoord: CLLocationCoordinate2D,
        isoCountryCode: String? = nil,
        isPureWGS84: Bool = false,
        name: String? = nil
    ) {
        guard !isRouteSessionActive else { return }
        let wgs = resolveSearchCoordinateToWGS84(
            searchCoord,
            isoCountryCode: isoCountryCode,
            isPureWGS84: isPureWGS84
        )
        let defaultName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (defaultName?.isEmpty == false)
            ? defaultName!
            : String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        addRouteWaypointWGS(
            RoutePoint(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: resolvedName
        )
    }

    /// Moves an existing road-route waypoint after dragging its pin on the map and replans the route.
    public func moveRouteWaypoint(at index: Int, toMapCoordinate mapCoord: CLLocationCoordinate2D) {
        guard !isRouteSessionActive,
              freehandBasePoints.isEmpty,
              routeWaypoints.indices.contains(index) else { return }
        let wgs = fromMapCoordinate(mapCoord)
        var updated = routeWaypoints[index]
        updated.latitude = wgs.latitude
        updated.longitude = wgs.longitude
        updated.name = String(format: "%.5f, %.5f", wgs.latitude, wgs.longitude)
        routeWaypoints[index] = updated
        routeStartProgress = 0.0
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            plannedRoutePoints = [updated.routePoint]
            plannedRouteDistanceMeters = 0
        }
    }

    public func addRouteWaypointWGS(_ point: RoutePoint, name: String) {
        guard !isRouteSessionActive else { return }
        if !freehandBasePoints.isEmpty {
            freehandBasePoints = []
            freehandUndoStack = []
            isCurrentRouteImportedGPX = false
            importedGPXWaypoints = []
            importedRouteTitle = nil
            routeWaypoints = []
            plannedRoutePoints = []
            plannedRouteDistanceMeters = 0
        }
        activeSavedRouteID = nil
        routeCreationMode = .road
        let wp = RouteWaypoint(
            name: name,
            latitude: point.latitude,
            longitude: point.longitude,
            altitude: point.altitude
        )
        routeWaypoints.append(wp)
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            plannedRoutePoints = [point]
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
        }
    }

    private func pushFreehandUndoSnapshot(_ points: [RoutePoint]) {
        guard !points.isEmpty else { return }
        freehandUndoStack.append(points)
        if freehandUndoStack.count > 20 {
            freehandUndoStack.removeFirst(freehandUndoStack.count - 20)
        }
    }

    public func beginFreehandDrawing(append: Bool = false) {
        guard !isRouteSessionActive else { return }
        if !isStandaloneFreehandEditing {
            controlMode = .route
        }
        routeCreationMode = .freehand
        isFreehandAppending = append && !freehandBasePoints.isEmpty
        isFreehandDrawing = true
    }

    public func resetFreehandStrokeForRedraw() {
        guard !isRouteSessionActive else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        pushFreehandUndoSnapshot(freehandBasePoints)
        freehandBasePoints = []
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeWaypoints = []
        plannedRoutePoints = []
        plannedRouteDistanceMeters = 0
        routeStartProgress = 0.0
        routePlanningNotice = nil
        isFreehandAppending = false
        isFreehandDrawing = true
    }

    public func cancelFreehandDrawing() {
        isFreehandDrawing = false
    }

    /// Commits a user-drawn map-coordinate stroke as a smooth freehand trajectory,
    /// either starting a new path or appending onto the previous stroke's tail.
    public func commitFreehandStroke(mapCoordinates: [CLLocationCoordinate2D]) {
        guard !isRouteSessionActive else { return }
        let wgsCoords = mapCoordinates.map { fromMapCoordinate($0) }
        let shouldAppend = isFreehandAppending && !freehandBasePoints.isEmpty
        let result: FreehandRouteResult?
        if shouldAppend {
            result = FreehandRouteProcessor.appendStroke(
                to: freehandBasePoints,
                rawCoordinates: wgsCoords,
                defaultAltitude: inspectedLocation.altitude,
                preferredLoopMode: routeLoopMode
            )
        } else {
            result = FreehandRouteProcessor.processStroke(
                rawCoordinates: wgsCoords,
                defaultAltitude: inspectedLocation.altitude,
                preferredLoopMode: routeLoopMode
            )
        }
        guard let result else { return }

        routePlanningTask?.cancel()
        routePlanningGeneration += 1
        let gen = routePlanningGeneration

        pushFreehandUndoSnapshot(freehandBasePoints)
        freehandBasePoints = result.basePoints
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeCreationMode = .freehand
        routePlanningNotice = nil
        routeStartProgress = 0.0

        if result.detectedClosedLoop {
            if routeLoopMode != .loop {
                suppressRouteReplan = true
                routeLoopMode = .loop
                suppressRouteReplan = false
            }
            isFreehandDrawing = false
            isFreehandAppending = false
        } else {
            // Stay in drawing mode ready to continue from the tail after 2-finger panning/zooming.
            isFreehandDrawing = true
            isFreehandAppending = true
        }

        applyFreehandPoints(result.points, closed: result.isClosedLoop)

        // Enrich freehand vertices with smooth real terrain elevation in the background.
        let snapshotBase = freehandBasePoints
        routePlanningTask = Task { @MainActor [weak self] in
            let enrichedBase = await RoadRoutePlanner.enrichElevationProfile(for: snapshotBase)
            guard !Task.isCancelled,
                  let self,
                  !self.isRouteSessionActive,
                  !self.isCurrentRouteImportedGPX,
                  self.routePlanningGeneration == gen,
                  !self.freehandBasePoints.isEmpty else {
                return
            }
            self.freehandBasePoints = enrichedBase
            let closed = self.routeLoopMode == .loop
            let rebuilt = FreehandRouteProcessor.buildPolyline(fromBase: enrichedBase, closed: closed)
            self.applyFreehandPoints(rebuilt, closed: closed)
        }
    }

    private func buildExactPolyline(from base: [RoutePoint], closed: Bool) -> [RoutePoint] {
        guard base.count >= 2 else { return base }
        if closed,
           let first = base.first,
           let last = base.last,
           RouteGeometry.distanceMeters(from: first, to: last) > 1.0 {
            return base + [first]
        }
        return base
    }

    private func rebuildFreehandRouteForLoopMode() {
        guard !freehandBasePoints.isEmpty else { return }
        let closed = routeLoopMode == .loop
        if isCurrentRouteImportedGPX {
            let rebuilt = buildExactPolyline(from: freehandBasePoints, closed: closed)
            applyFreehandPoints(rebuilt, closed: closed, customWaypoints: importedGPXWaypoints)
        } else {
            let rebuilt = FreehandRouteProcessor.buildPolyline(fromBase: freehandBasePoints, closed: closed)
            applyFreehandPoints(rebuilt, closed: closed)
        }
    }

    private func applyFreehandPoints(
        _ points: [RoutePoint],
        closed: Bool,
        customWaypoints: [RouteWaypoint]? = nil
    ) {
        plannedRoutePoints = points
        plannedRouteDistanceMeters = RouteGeometry.totalDistance(of: points)
        if let customWaypoints, !customWaypoints.isEmpty {
            routeWaypoints = customWaypoints
            return
        }
        guard let first = points.first, let last = points.last else {
            routeWaypoints = []
            return
        }
        let startWP = RouteWaypoint(
            name: L10n.tr("route.pin.start"),
            latitude: first.latitude,
            longitude: first.longitude,
            altitude: first.altitude
        )
        if closed || RouteGeometry.distanceMeters(from: first, to: last) <= 20.0 {
            routeWaypoints = [startWP]
        } else {
            let endWP = RouteWaypoint(
                name: L10n.tr("route.pin.end"),
                latitude: last.latitude,
                longitude: last.longitude,
                altitude: last.altitude
            )
            routeWaypoints = [startWP, endWP]
        }
    }

    public func undoLastRouteWaypoint() {
        guard !isRouteSessionActive else { return }
        if !freehandBasePoints.isEmpty || !freehandUndoStack.isEmpty {
            routePlanningTask?.cancel()
            routePlanningTask = nil
            isPlanningRoute = false
            activeSavedRouteID = nil
            if let prev = freehandUndoStack.popLast(), !prev.isEmpty {
                freehandBasePoints = prev
                isCurrentRouteImportedGPX = false
                importedGPXWaypoints = []
                if isFreehandDrawing {
                    isFreehandAppending = true
                }
                rebuildFreehandRouteForLoopMode()
            } else {
                clearRoute()
            }
            return
        }
        guard !routeWaypoints.isEmpty else { return }
        activeSavedRouteID = nil
        routeWaypoints.removeLast()
        if routeWaypoints.count >= 2 {
            replanCurrentRoute()
        } else {
            routePlanningTask?.cancel()
            routePlanningTask = nil
            isPlanningRoute = false
            plannedRoutePoints = routeWaypoints.map(\.routePoint)
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
        }
    }

    public func reverseRouteWaypoints() {
        guard !isRouteSessionActive else { return }
        routeStartProgress = 0.0
        if !freehandBasePoints.isEmpty {
            freehandBasePoints.reverse()
            rebuildFreehandRouteForLoopMode()
            return
        }
        guard routeWaypoints.count >= 2 else { return }
        routeWaypoints.reverse()
        replanCurrentRoute()
    }

    public func clearRoute() {
        guard !isRouteSessionActive else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        freehandBasePoints = []
        freehandUndoStack = []
        isFreehandAppending = false
        isCurrentRouteImportedGPX = false
        importedGPXWaypoints = []
        importedRouteTitle = nil
        activeSavedRouteID = nil
        routeWaypoints = []
        plannedRoutePoints = []
        plannedRouteDistanceMeters = 0
        routeStartProgress = 0.0
        routePlanningNotice = nil
        if routeCreationMode == .freehand {
            isFreehandDrawing = true
        }
    }

    public func replanCurrentRoute() {
        routePlanningTask?.cancel()
        routePlanningGeneration += 1
        let gen = routePlanningGeneration
        let waypoints = routeWaypoints
        let preset = routePreset
        let loopMode = routeLoopMode
        let gcj02 = gcj02CorrectionEnabled

        guard waypoints.count >= 2 else {
            isPlanningRoute = false
            plannedRoutePoints = waypoints.map(\.routePoint)
            plannedRouteDistanceMeters = 0
            routePlanningNotice = nil
            return
        }

        isPlanningRoute = true
        routePlanningNotice = nil
        routePlanningTask = Task { @MainActor [weak self] in
            let result = await RoadRoutePlanner.planRoute(
                waypoints: waypoints,
                preset: preset,
                loopMode: loopMode,
                gcj02CorrectionEnabled: gcj02
            )
            guard !Task.isCancelled, let self, self.routePlanningGeneration == gen else { return }
            self.isPlanningRoute = false
            self.plannedRoutePoints = result.points
            self.plannedRouteDistanceMeters = result.totalDistanceMeters
            if result.usedStraightFallback && !result.usedRoadRouting {
                self.routePlanningNotice = L10n.tr("route.notice.straight_fallback")
            } else if result.usedStraightFallback {
                self.routePlanningNotice = L10n.tr("route.notice.partial_fallback")
            } else {
                self.routePlanningNotice = nil
            }
        }
    }

    public func saveCurrentRoute(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, plannedRoutePoints.count >= 2 else { return }
        let route = SavedRoute(
            name: trimmed,
            waypoints: routeWaypoints,
            points: plannedRoutePoints,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            loopMode: routeLoopMode,
            totalDistanceMeters: plannedRouteDistanceMeters,
            isFreehand: !freehandBasePoints.isEmpty,
            targetDistanceMeters: effectiveRouteTargetDistanceMeters,
            targetLaps: effectiveRouteTargetLaps
        )
        savedRoutes.insert(route, at: 0)
        activeSavedRouteID = route.id
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func renameSavedRoute(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = savedRoutes.firstIndex(where: { $0.id == id }) else { return }
        savedRoutes[idx].name = trimmed
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteSavedRoute(id: UUID) {
        savedRoutes.removeAll { $0.id == id }
        if activeSavedRouteID == id {
            activeSavedRouteID = nil
        }
        if multiGoToSavedRouteID == id {
            multiGoToSavedRouteID = nil
        }
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func loadSavedRoute(_ route: SavedRoute) {
        guard !snapshot.isRunning else { return }
        routePlanningTask?.cancel()
        routePlanningTask = nil
        isPlanningRoute = false
        suppressRouteReplan = true
        defer { suppressRouteReplan = false }
        controlMode = .route
        isFreehandDrawing = false
        isFreehandAppending = false
        routeCreationMode = route.isFreehand ? .freehand : .road
        freehandBasePoints = route.isFreehand ? route.points : []
        isCurrentRouteImportedGPX = route.isFreehand
        importedGPXWaypoints = route.isFreehand ? route.waypoints : []
        freehandUndoStack = []
        importedRouteTitle = route.isFreehand ? route.name : nil
        activeSavedRouteID = route.id
        routeWaypoints = route.waypoints
        plannedRoutePoints = route.points
        plannedRouteDistanceMeters = route.totalDistanceMeters
        routePreset = route.preset
        routeSpeedMps = route.speedMetersPerSecond
        routeLoopMode = route.loopMode
        routeStartProgress = 0.0
        if let distGoal = route.targetDistanceMeters, distGoal >= 200.0 {
            routeStopGoalKind = .distance
            routeTargetDistanceKm = (distGoal / 100.0).rounded() / 10.0
        } else if let lapGoal = route.targetLaps, lapGoal >= 1 {
            routeStopGoalKind = .laps
            routeTargetLaps = lapGoal
        } else {
            routeStopGoalKind = .none
        }
        routePlanningNotice = nil
    }

    // MARK: - GPX Import & Export

    /// Imports a `.gpx` file (track, route, or waypoint) into Reloc without overwriting coordinates via road routing.
    @discardableResult
    public func importGPXFile(from url: URL) -> Bool {
        defer { cleanupImportedCopyIfOwned(url) }
        guard !isTrajectoryDrivenSession && !isJoystickSessionActive else {
            alertMessage = L10n.tr("gpx.error.stop_session_first")
            return false
        }
        do {
            let result = try GPXCodec.parse(fileURL: url, defaultAltitude: inspectedLocation.altitude)
            if result.isSinglePoint, let pt = result.points.first {
                selectedTab = 0
                controlMode = .fixed
                isFreehandDrawing = false
                selectWGSLocation(
                    TargetLocation(latitude: pt.latitude, longitude: pt.longitude, altitude: pt.altitude),
                    name: result.name,
                    resolveAltitude: !result.hasElevation
                )
                pendingCameraFocus = pendingMapCoordinate ?? activeMapCoordinate
                return true
            }

            guard !snapshot.isRunning else {
                alertMessage = L10n.tr("gpx.error.stop_session_first")
                return false
            }

            routePlanningTask?.cancel()
            routePlanningGeneration += 1
            let gen = routePlanningGeneration

            pushFreehandUndoSnapshot(freehandBasePoints)
            selectedTab = 0
            controlMode = .route
            isFreehandDrawing = false
            isFreehandAppending = false
            activeSavedRouteID = nil
            routeCreationMode = .freehand
            isCurrentRouteImportedGPX = true
            importedGPXWaypoints = result.waypoints
            freehandBasePoints = result.points
            importedRouteTitle = result.name
            routePlanningNotice = nil
            routeStartProgress = 0.0

            let shouldLoop = result.isClosedLoop
            suppressRouteReplan = true
            routeLoopMode = shouldLoop ? .loop : (routeLoopMode == .loop ? .once : routeLoopMode)
            suppressRouteReplan = false

            let activeClosed = routeLoopMode == .loop
            let finalPoints = buildExactPolyline(from: result.points, closed: activeClosed)
            applyFreehandPoints(finalPoints, closed: activeClosed, customWaypoints: result.waypoints)
            if let first = finalPoints.first {
                pendingCameraFocus = toMapCoordinate(first.coordinate)
            }

            if !result.hasElevation {
                let snapshotBase = freehandBasePoints
                let snapshotWaypoints = result.waypoints
                routePlanningTask = Task { @MainActor [weak self] in
                    let enrichedBase = await RoadRoutePlanner.enrichElevationProfile(for: snapshotBase)
                    guard !Task.isCancelled,
                          let self,
                          !self.isRouteSessionActive,
                          !self.snapshot.isRunning,
                          self.routePlanningGeneration == gen,
                          !self.freehandBasePoints.isEmpty else {
                        return
                    }
                    self.freehandBasePoints = enrichedBase
                    let closed = self.routeLoopMode == .loop
                    let rebuilt = self.buildExactPolyline(from: enrichedBase, closed: closed)
                    self.applyFreehandPoints(rebuilt, closed: closed, customWaypoints: snapshotWaypoints)
                }
            }
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    /// Exports the currently planned route (road, freehand, or imported GPX) to a temporary `.gpx` file URL.
    public func exportCurrentRouteToGPX(suggestedName: String) -> URL? {
        guard plannedRoutePoints.count >= 2 else { return nil }
        let data = GPXCodec.exportRoute(
            name: suggestedName,
            points: plannedRoutePoints,
            waypoints: routeWaypoints,
            speedMetersPerSecond: routeSpeedMps
        )
        do {
            return try GPXCodec.writeTemporaryFile(name: suggestedName, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports a saved route to a temporary `.gpx` file URL.
    public func exportSavedRouteToGPX(_ route: SavedRoute) -> URL? {
        guard route.points.count >= 2 else { return nil }
        let data = GPXCodec.exportRoute(
            name: route.name,
            points: route.points,
            waypoints: route.waypoints,
            speedMetersPerSecond: route.speedMetersPerSecond,
            startDate: route.createdAt
        )
        do {
            return try GPXCodec.writeTemporaryFile(name: route.name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports the currently inspected fixed pin as a GPX 1.1 waypoint file.
    public func exportCurrentPinToGPX() -> URL? {
        let loc = inspectedLocation
        let name = selectedPlaceName.isEmpty ? "Reloc_Pin" : selectedPlaceName
        let data = GPXCodec.exportWaypoint(name: name, location: loc)
        do {
            return try GPXCodec.writeTemporaryFile(name: name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Exports a specific favorite place as a GPX 1.1 waypoint file.
    public func exportFavoriteToGPX(_ favorite: FavoriteLocation) -> URL? {
        let loc = TargetLocation(latitude: favorite.latitude, longitude: favorite.longitude, altitude: favorite.altitude)
        let data = GPXCodec.exportWaypoint(name: favorite.name, location: loc)
        do {
            return try GPXCodec.writeTemporaryFile(name: favorite.name, data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: - Favorites & Routes Backup (JSON Import / Export)

    /// Exports all saved places and saved routes as a versioned Reloc JSON backup file.
    public func exportBackupArchive() -> URL? {
        guard !favorites.isEmpty || !savedRoutes.isEmpty else {
            alertMessage = L10n.tr("backup.error.nothing_to_export")
            return nil
        }
        do {
            let data = try RelocBackupCodec.encode(favorites: favorites, savedRoutes: savedRoutes)
            return try RelocBackupCodec.writeTemporaryBackupFile(data: data)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Imports a Reloc JSON backup archive, merging favorites and routes non-destructively without duplicates.
    @discardableResult
    public func importBackupArchive(from url: URL) -> RelocBackupImportSummary? {
        defer { cleanupImportedCopyIfOwned(url) }
        do {
            let archive = try RelocBackupCodec.decode(fileURL: url)
            var addedFavorites = 0
            var updatedFavorites = 0
            var mergedFavorites = favorites

            for incoming in archive.favorites {
                if let idx = mergedFavorites.firstIndex(where: { existing in
                    existing.id == incoming.id || (
                        existing.name == incoming.name
                        && RouteGeometry.distanceMeters(
                            lat1: existing.latitude, lon1: existing.longitude,
                            lat2: incoming.latitude, lon2: incoming.longitude
                        ) < 10.0
                    )
                }) {
                    if mergedFavorites[idx] != incoming {
                        mergedFavorites[idx] = incoming
                        updatedFavorites += 1
                    }
                } else {
                    mergedFavorites.append(incoming)
                    addedFavorites += 1
                }
            }

            var addedRoutes = 0
            var updatedRoutes = 0
            var mergedRoutes = savedRoutes

            for incoming in archive.savedRoutes {
                if let idx = mergedRoutes.firstIndex(where: { existing in
                    if existing.id == incoming.id { return true }
                    guard existing.name == incoming.name,
                          let eFirst = existing.points.first, let eLast = existing.points.last,
                          let iFirst = incoming.points.first, let iLast = incoming.points.last else {
                        return false
                    }
                    return abs(existing.totalDistanceMeters - incoming.totalDistanceMeters) < 5.0
                        && RouteGeometry.distanceMeters(from: eFirst, to: iFirst) < 10.0
                        && RouteGeometry.distanceMeters(from: eLast, to: iLast) < 10.0
                }) {
                    if mergedRoutes[idx] != incoming {
                        mergedRoutes[idx] = incoming
                        updatedRoutes += 1
                    }
                } else {
                    mergedRoutes.append(incoming)
                    addedRoutes += 1
                }
            }

            favorites = mergedFavorites
            savedRoutes = mergedRoutes
            store.saveFavorites(favorites)
            store.saveSavedRoutes(savedRoutes)
            RelocAppShortcuts.updateAppShortcutParameters()

            let summary = RelocBackupImportSummary(
                addedFavorites: addedFavorites,
                updatedFavorites: updatedFavorites,
                addedRoutes: addedRoutes,
                updatedRoutes: updatedRoutes
            )
            let updatedTotal = updatedFavorites + updatedRoutes
            if updatedTotal > 0 {
                alertMessage = L10n.format("backup.import.success_with_updates", addedFavorites, addedRoutes, updatedTotal)
            } else {
                alertMessage = L10n.format("backup.import.success", addedFavorites, addedRoutes)
            }
            return summary
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    /// Auto-dispatches an imported file URL to JSON backup restore or GPX import based on extension and content sniffing.
    @discardableResult
    public func importDataFile(from url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            return importBackupArchive(from: url) != nil
        }
        // GPX 一律存成收藏路線（軌跡模式已經拿掉）。
        if ext == "gpx" {
            return importGPXToSavedRoutes(from: url)
        }
        if looksLikeJSONFile(url) {
            return importBackupArchive(from: url) != nil
        }
        return importGPXToSavedRoutes(from: url)
    }

    /// Imports any pending files that iOS copied into `Documents/Inbox` (e.g. via Share Sheet / "Open in Reloc")
    /// including cold launches before SwiftUI attaches `.onOpenURL`.
    public func processPendingInboxFiles() {
        let fm = FileManager.default
        guard let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inboxDir = docsDir.appendingPathComponent("Inbox", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(
            at: inboxDir,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), !items.isEmpty else {
            return
        }
        let files = items
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
        for fileURL in files {
            importIncomingFile(from: fileURL)
        }
    }

    private func importIncomingFile(from url: URL) {
        if isOwnedInboxOrStagingFile(url) && !FileManager.default.fileExists(atPath: url.path) {
            return
        }
        if importDataFile(from: url) {
            RelocTheme.hapticSuccess()
        }
    }

    private func isOwnedInboxOrStagingFile(_ url: URL) -> Bool {
        let stdPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        let stagingPrefix = fm.temporaryDirectory
            .appendingPathComponent("RelocImport", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        if stdPath.hasPrefix(stagingPrefix + "/") {
            return true
        }
        if let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let inboxPrefix = docsDir
                .appendingPathComponent("Inbox", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            if stdPath.hasPrefix(inboxPrefix + "/") {
                return true
            }
        }
        return false
    }

    private func cleanupImportedCopyIfOwned(_ url: URL) {
        guard isOwnedInboxOrStagingFile(url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func looksLikeJSONFile(_ url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 64)) ?? Data()
        var idx = prefix.startIndex
        // Skip optional UTF-8 BOM (EF BB BF)
        if prefix.count >= 3,
           prefix[idx] == 0xEF,
           prefix[prefix.index(idx, offsetBy: 1)] == 0xBB,
           prefix[prefix.index(idx, offsetBy: 2)] == 0xBF {
            idx = prefix.index(idx, offsetBy: 3)
        }
        while idx < prefix.endIndex {
            let b = prefix[idx]
            if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                idx = prefix.index(after: idx)
                continue
            }
            return b == UInt8(ascii: "{") || b == UInt8(ascii: "[")
        }
        return false
    }

    public func toggleTrajectoryPause() {
        guard isRouteSessionActive, let current = trajectoryProgress else { return }
        let nextPaused = !current.isPaused
        session?.setTrajectoryPaused(nextPaused)
        var updated = current
        updated.isPaused = nextPaused
        if nextPaused {
            updated.currentSpeedMps = 0
        }
        trajectoryProgress = updated
    }

    public var pendingMapCoordinate: CLLocationCoordinate2D? {
        guard let pending = pendingLocation else { return nil }
        return toMapCoordinate(CLLocationCoordinate2D(latitude: pending.latitude, longitude: pending.longitude))
    }

    /// Coordinate currently highlighted in the bottom card (pending selection if browsing, else active target).
    public var inspectedLocation: TargetLocation {
        pendingLocation ?? targetLocation
    }

    public var isCurrentInspectedFavorite: Bool {
        let loc = inspectedLocation
        return favorites.contains {
            abs($0.latitude - loc.latitude) < 1e-4 && abs($0.longitude - loc.longitude) < 1e-4
        }
    }

    public func selectLocationFromMap(_ mapCoord: CLLocationCoordinate2D, name: String? = nil, address: String? = nil) {
        let wgs = fromMapCoordinate(mapCoord)
        selectWGSLocation(
            TargetLocation(latitude: wgs.latitude, longitude: wgs.longitude, altitude: inspectedLocation.altitude),
            name: name,
            address: address,
            resolveAltitude: true
        )
    }

    public func selectWGSLocation(
        _ wgsLoc: TargetLocation,
        name: String? = nil,
        address: String? = nil,
        resolveAltitude: Bool = false
    ) {
        // 前往模式移動中（或規劃路線中）不接受新的地點，要等到達或按「中止」。
        if isGoToSessionActive && goToPhase != .idle {
            return
        }
        if snapshot.isRunning {
            // Keep active reported location unchanged until user taps "更新到此位置".
            pendingLocation = wgsLoc
        } else {
            pendingLocation = nil
            targetLocation = wgsLoc
        }

        if let name, !name.isEmpty {
            selectedPlaceName = name
            selectedPlaceAddress = address ?? String(format: "%.5f, %.5f", wgsLoc.latitude, wgsLoc.longitude)
        } else {
            selectedPlaceName = String(format: "%.5f, %.5f", wgsLoc.latitude, wgsLoc.longitude)
            selectedPlaceAddress = L10n.tr("map.geocoding")
            reverseGeocode(wgsLocation: wgsLoc)
        }

        if resolveAltitude {
            resolveElevation(for: wgsLoc)
        } else {
            cancelElevationResolution()
        }
    }

    public func clearPendingSelection() {
        pendingLocation = nil
        cancelElevationResolution()
        reverseGeocode(wgsLocation: targetLocation)
    }

    public func applyPendingLocationUpdate() {
        guard let pending = pendingLocation else { return }
        // 冷卻：從目前位置瞬移過去，離開的這一刻開始計時。
        if snapshot.isRunning {
            recordCooldownDeparture(from: currentLiveCoordinateSummary, to: pending)
        }
        let wasConfirmed = isAccessoryLocationConfirmed
        targetLocation = pending
        pendingLocation = nil
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        lastAutoReconnectAt = 0
        session?.notifyLocationUpdated(resetKalman: wasConfirmed, burstSeconds: 10.0)
        recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
        persistRecoveryRecord()
        if snapshot.isRunning {
            updateInjectionPhase()
            scheduleLockWatchdog()
        }
    }

    // MARK: - Automatic Terrain Elevation Lookup

    private func cancelElevationResolution() {
        elevationTask?.cancel()
        elevationTask = nil
        elevationGeneration += 1
        isResolvingAltitude = false
    }

    private func resolveElevation(for wgsLocation: TargetLocation) {
        elevationTask?.cancel()
        elevationGeneration += 1
        let gen = elevationGeneration
        let lat = wgsLocation.latitude
        let lon = wgsLocation.longitude
        isResolvingAltitude = true

        elevationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.elevationGeneration == gen {
                    self.isResolvingAltitude = false
                }
            }

            var resolved = await self.fetchElevationWithOpenMeteo(latitude: lat, longitude: lon)
            if resolved == nil && !Task.isCancelled {
                resolved = await self.fetchElevationWithOpenTopoData(latitude: lat, longitude: lon)
            }
            guard !Task.isCancelled, self.elevationGeneration == gen, let altitude = resolved else { return }
            let rounded = (min(50_000.0, max(-500.0, altitude)) * 10.0).rounded() / 10.0
            self.applyResolvedAltitude(rounded, forLatitude: lat, longitude: lon)
        }
    }

    private func applyResolvedAltitude(_ altitude: Double, forLatitude lat: Double, longitude lon: Double) {
        if var pending = pendingLocation,
           abs(pending.latitude - lat) < 1e-6,
           abs(pending.longitude - lon) < 1e-6 {
            pending.altitude = altitude
            pendingLocation = pending
            return
        }
        if abs(targetLocation.latitude - lat) < 1e-6,
           abs(targetLocation.longitude - lon) < 1e-6 {
            var updated = targetLocation
            updated.altitude = altitude
            targetLocation = updated
            if isJoystickSessionActive {
                session?.updateJoystickAltitude(altitude)
            }
            if snapshot.isRunning {
                persistRecoveryRecord()
            }
        }
    }

    private func fetchElevationWithOpenMeteo(latitude: Double, longitude: Double) async -> Double? {
        let latStr = String(format: "%.6f", latitude)
        let lonStr = String(format: "%.6f", longitude)
        guard let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(latStr)&longitude=\(lonStr)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = json["elevation"] as? [NSNumber],
                  let first = values.first else {
                return nil
            }
            let alt = first.doubleValue
            return alt.isFinite ? alt : nil
        } catch {
            return nil
        }
    }

    private func fetchElevationWithOpenTopoData(latitude: Double, longitude: Double) async -> Double? {
        let latStr = String(format: "%.6f", latitude)
        let lonStr = String(format: "%.6f", longitude)
        guard let url = URL(string: "https://api.opentopodata.org/v1/aster30m?locations=\(latStr),\(lonStr)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first,
                  let elev = first["elevation"] as? NSNumber else {
                return nil
            }
            let alt = elev.doubleValue
            return alt.isFinite ? alt : nil
        } catch {
            return nil
        }
    }

    private func reverseGeocode(wgsLocation: TargetLocation) {
        geocoder.cancelGeocode()
        geocodeTask?.cancel()
        geocodeGeneration += 1
        let gen = geocodeGeneration
        let coordText = String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)

        geocodeTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Try system CLGeocoder first (strict 2.0s non-blocking timeout so China GeoServices never hangs on overseas coords).
            if let resolved = await self.reverseGeocodeWithCLGeocoder(wgsLocation: wgsLocation, timeoutSeconds: 2.0, generation: gen) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.selectedPlaceName = resolved.title
                self.selectedPlaceAddress = resolved.address
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 2. Fallback to free keyless OpenStreetMap Nominatim (pure WGS-84, street-level detail).
            if let resolved = await self.reverseGeocodeWithNominatim(wgsLocation: wgsLocation) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.selectedPlaceName = resolved.title
                self.selectedPlaceAddress = resolved.address
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 3. Fallback to free keyless BigDataCloud reverse geocoder (CDN-backed, works reliably in China & globally).
            if let resolved = await self.reverseGeocodeWithBigDataCloud(wgsLocation: wgsLocation) {
                guard !Task.isCancelled, self.geocodeGeneration == gen else { return }
                self.selectedPlaceName = resolved.title
                self.selectedPlaceAddress = resolved.address
                return
            }
            guard !Task.isCancelled, self.geocodeGeneration == gen else { return }

            // 4. Final fallback: never leave geocoding placeholder stuck on screen.
            self.selectedPlaceName = coordText
            self.selectedPlaceAddress = L10n.tr("map.wgs84_coord")
        }
    }

    private func reverseGeocodeWithCLGeocoder(
        wgsLocation: TargetLocation,
        timeoutSeconds: TimeInterval,
        generation: Int
    ) async -> (title: String, address: String)? {
        let clLoc = CLLocation(latitude: wgsLocation.latitude, longitude: wgsLocation.longitude)
        let geocoder = self.geocoder
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            func finish(_ value: (String, String)?) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: value)
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                lock.lock()
                let stillPending = !resumed
                lock.unlock()
                if stillPending {
                    if self?.geocodeGeneration == generation {
                        geocoder.cancelGeocode()
                    }
                    finish(nil)
                }
            }

            let preferredLocale: Locale? = L10n.currentLanguage == .system ? nil : L10n.currentLanguage.locale
            geocoder.reverseGeocodeLocation(clLoc, preferredLocale: preferredLocale) { placemarks, _ in
                guard let pm = placemarks?.first else {
                    finish(nil)
                    return
                }
                let title = pm.name ?? pm.locality ?? pm.administrativeArea
                    ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                let parts = [pm.country, pm.administrativeArea, pm.locality, pm.subLocality, pm.thoroughfare, pm.subThoroughfare]
                    .compactMap { $0 }
                    .reduce(into: [String]()) { acc, item in
                        if !acc.contains(item) { acc.append(item) }
                    }
                let addr = parts.isEmpty
                    ? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
                    : parts.joined(separator: " ")
                finish((title, addr))
            }
        }
    }

    private static func cleanGeocodeComponent(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // OSM Nominatim occasionally returns semicolon-delimited multi-script variants (e.g. "美国;美國").
        let primary = raw
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return primary
    }

    private func reverseGeocodeWithNominatim(
        wgsLocation: TargetLocation
    ) async -> (title: String, address: String)? {
        let latStr = String(format: "%.6f", wgsLocation.latitude)
        let lonStr = String(format: "%.6f", wgsLocation.longitude)
        let acceptLang = L10n.nominatimAcceptLanguage
        guard let url = URL(string: "https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=\(latStr)&lon=\(lonStr)&zoom=18&addressdetails=1&accept-language=\(acceptLang)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        req.setValue("Reloc/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let addrDict = json["address"] as? [String: Any] ?? [:]
            let name = Self.cleanGeocodeComponent(json["name"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["road"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["neighbourhood"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["suburb"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["city"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["town"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["county"] as? String)
                ?? Self.cleanGeocodeComponent(addrDict["state"] as? String)

            let rawDisplay = (json["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawDisplay.map { text in
                text.split(separator: ",")
                    .compactMap { Self.cleanGeocodeComponent(String($0)) }
                    .joined(separator: ", ")
            }
            let parts = [
                addrDict["country"] as? String,
                addrDict["state"] as? String,
                (addrDict["city"] as? String) ?? (addrDict["town"] as? String) ?? (addrDict["county"] as? String),
                (addrDict["suburb"] as? String) ?? (addrDict["neighbourhood"] as? String),
                addrDict["road"] as? String,
                addrDict["house_number"] as? String,
            ].compactMap { Self.cleanGeocodeComponent($0) }.reduce(into: [String]()) { acc, item in
                if !acc.contains(item) { acc.append(item) }
            }

            let resolvedTitle = name ?? displayName ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
            let resolvedAddress = !parts.isEmpty
                ? parts.joined(separator: " ")
                : (displayName ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude))
            return (resolvedTitle, resolvedAddress)
        } catch {
            return nil
        }
    }

    private func reverseGeocodeWithBigDataCloud(
        wgsLocation: TargetLocation
    ) async -> (title: String, address: String)? {
        let latStr = String(format: "%.6f", wgsLocation.latitude)
        let lonStr = String(format: "%.6f", wgsLocation.longitude)
        let lang = L10n.bigDataCloudLanguage
        guard let url = URL(string: "https://api.bigdatacloud.net/data/reverse-geocode-client?latitude=\(latStr)&longitude=\(lonStr)&localityLanguage=\(lang)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let country = json["countryName"] as? String
            let subdivision = json["principalSubdivision"] as? String
            let city = json["city"] as? String
            let locality = json["locality"] as? String

            let parts = [country, subdivision, city, locality]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .reduce(into: [String]()) { acc, item in
                    if !item.isEmpty && !acc.contains(item) { acc.append(item) }
                }
            guard !parts.isEmpty else { return nil }
            let title = locality.flatMap { $0.isEmpty ? nil : $0 }
                ?? city.flatMap { $0.isEmpty ? nil : $0 }
                ?? subdivision.flatMap { $0.isEmpty ? nil : $0 }
                ?? parts.last!
            return (title, parts.joined(separator: " "))
        } catch {
            return nil
        }
    }

    // MARK: - Live Coordinate Sync

    private func pushLocationToSession() {
        session?.locationBox.set(targetLocation)
    }

    // MARK: - Interrupted Session Recovery

    public func resumeInterruptedSession() {
        guard let record = interruptedSession, !snapshot.isRunning else { return }
        targetLocation = TargetLocation(latitude: record.latitude, longitude: record.longitude, altitude: record.altitude)
        selectedPlaceName = record.placeName
        pendingLocation = nil
        start(mode: .send)
    }

    public func dismissInterruptedSession() {
        interruptedSession = nil
        store.saveInterruptedSession(nil)
    }

    private func persistRecoveryRecord() {
        let rec = InterruptedSessionRecord(
            placeName: selectedPlaceName,
            latitude: targetLocation.latitude,
            longitude: targetLocation.longitude,
            altitude: targetLocation.altitude
        )
        store.saveInterruptedSession(rec)
    }

    // MARK: - Session Readiness

    public var canStartSession: Bool {
        mfiSigner != nil && !snapshot.isRunning
    }

    // MARK: - Location Injection Session

    public func start(mode: SessionMode, durationOverrideSeconds: TimeInterval? = nil) {
        startSessionInternal(
            mode: mode,
            trajectoryDriver: nil,
            joystickDriver: nil,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    public func startRouteSession(durationOverrideSeconds: TimeInterval? = nil) {
        guard !snapshot.isRunning, plannedRoutePoints.count >= 2 else { return }
        isFreehandDrawing = false
        guard let driver = TrajectoryDriver(
            points: plannedRoutePoints,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            loopMode: routeLoopMode,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            waitForStartLock: true,
            initialProgress: routeStartProgress,
            targetTotalDistanceMeters: effectiveRouteTargetDistanceMeters,
            targetLaps: effectiveRouteTargetLaps,
            briefStopsEnabled: routeBriefStopsEnabled
        ) else { return }

        let startLoc = driver.currentTargetLocation()
        targetLocation = startLoc
        pendingLocation = nil
        if !freehandBasePoints.isEmpty {
            selectedPlaceName = importedRouteTitle ?? "\(L10n.tr("route.creation.freehand")) · \(RouteGeometry.formatDistance(plannedRouteDistanceMeters))"
        } else if let firstName = routeWaypoints.first?.name, let lastName = routeWaypoints.last?.name {
            selectedPlaceName = "\(firstName) → \(lastName)"
        }
        isRouteSessionActive = true
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        pendingBackgroundJoystickProgress = nil
        trajectoryProgress = driver.initialProgress()
        pendingBackgroundTrajectoryProgress = nil
        startSessionInternal(
            mode: .send,
            trajectoryDriver: driver,
            joystickDriver: nil,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    public func startJoystickSession(durationOverrideSeconds: TimeInterval? = nil) {
        guard !snapshot.isRunning else { return }
        isFreehandDrawing = false
        if let pending = pendingLocation {
            targetLocation = pending
            pendingLocation = nil
        }
        let driver = JoystickDriver(
            initialLocation: targetLocation,
            maxSpeedMps: joystickSpeedMps,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            waitForStartLock: true
        )
        controlMode = .joystick
        isRouteSessionActive = false
        trajectoryProgress = nil
        pendingBackgroundTrajectoryProgress = nil
        isJoystickSessionActive = true
        joystickCruiseLocked = false
        joystickProgress = driver.initialProgress()
        pendingBackgroundJoystickProgress = nil
        recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
        persistRecoveryRecord()
        startSessionInternal(
            mode: .send,
            trajectoryDriver: nil,
            joystickDriver: driver,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    // MARK: - 前往模式（Go To）

    /// 前往模式可以按「設為起點」的條件：已選好地點、沒有其他模擬在跑。
    public var canStartGoToSession: Bool {
        mfiSigner != nil && !snapshot.isRunning
    }

    /// 前往模式可以按「前往」的條件：停留中，而且已在地圖上點了下一個目的地。
    public var canGoToPendingDestination: Bool {
        isGoToSessionActive && goToPhase == .idle && pendingLocation != nil
    }

    /// 第一次出發：把目前選的地點直接設為起點（像定格模式一樣跳過去），開始模擬並停在那裡。
    public func startGoToSession(durationOverrideSeconds: TimeInterval? = nil) {
        guard !snapshot.isRunning else { return }
        isFreehandDrawing = false
        if let pending = pendingLocation {
            targetLocation = pending
            pendingLocation = nil
        }
        let start = RoutePoint(
            latitude: targetLocation.latitude,
            longitude: targetLocation.longitude,
            altitude: targetLocation.altitude
        )
        guard let driver = TrajectoryDriver.makeHolding(
            at: start,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            briefStopsEnabled: routeBriefStopsEnabled
        ) else { return }

        controlMode = .goTo
        isRouteSessionActive = false
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        pendingBackgroundJoystickProgress = nil

        goToPlanningTask?.cancel()
        goToPlanningTask = nil
        goToDriver = driver
        goToPhase = .idle
        goToDestination = nil
        goToNotice = nil
        goToActiveLegIndex = driver.currentLegIndex()
        isGoToSessionActive = true
        trajectoryProgress = driver.initialProgress()
        pendingBackgroundTrajectoryProgress = nil

        recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
        persistRecoveryRecord()
        startSessionInternal(
            mode: .send,
            trajectoryDriver: driver,
            joystickDriver: nil,
            durationOverrideSeconds: durationOverrideSeconds
        )
    }

    /// 定位模式已經在模擬中：不中斷連線，直接接成前往模式，從目前位置開始。
    /// 成功回傳 true；沒有在跑定位模擬（或正在跑軌跡）時回傳 false。
    @discardableResult
    public func switchRunningFixedSessionToGoTo(mode targetMode: LocationControlMode = .goTo) -> Bool {
        guard snapshot.isRunning,
              !isGoToSessionActive,
              !isRouteSessionActive,
              !isJoystickSessionActive,
              let session else { return false }
        isFreehandDrawing = false
        let here = targetLocation
        let start = RoutePoint(latitude: here.latitude, longitude: here.longitude, altitude: here.altitude)
        guard let driver = TrajectoryDriver.makeHolding(
            at: start,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            realisticMotionEnabled: routeRealisticMotionEnabled,
            briefStopsEnabled: routeBriefStopsEnabled
        ) else { return false }

        goToPlanningTask?.cancel()
        goToPlanningTask = nil
        goToDriver = driver
        goToPhase = .idle
        goToDestination = nil
        goToNotice = nil
        goToActiveLegIndex = driver.currentLegIndex()
        isGoToSessionActive = true
        trajectoryProgress = driver.initialProgress()
        pendingBackgroundTrajectoryProgress = nil
        controlMode = (targetMode == .multiGoTo) ? .multiGoTo : .goTo

        session.attachTrajectoryDriver(driver)
        appendEvent(ProtocolEvent(
            name: "mode_switch",
            detail: "{\"event\":\"mode_switch\",\"from\":\"fixed\",\"to\":\"\(controlMode.rawValue)\"}"
        ))
        return true
    }

    /// 前往模式停著的時候（沒有在移動）：不中斷連線，切回定位模式，停在目前的位置。
    /// 移動中或規劃路線中回傳 false，要先中止。
    @discardableResult
    public func switchIdleGoToSessionToFixed() -> Bool {
        guard snapshot.isRunning,
              isGoToSessionActive,
              goToPhase == .idle,
              let session else { return false }
        var here = goToDriver?.currentTargetLocation() ?? targetLocation
        here.speedKnots = 0.0
        here.courseDegrees = 0.0
        session.detachTrajectoryDriver()
        resetGoToState()
        trajectoryProgress = nil
        pendingBackgroundTrajectoryProgress = nil
        targetLocation = here
        persistRecoveryRecord()
        controlMode = .fixed
        appendEvent(ProtocolEvent(
            name: "mode_switch",
            detail: "{\"event\":\"mode_switch\",\"from\":\"goTo\",\"to\":\"fixed\"}"
        ))
        return true
    }

    /// 停留中按「前往」：從目前停留的位置，往地圖上選的目的地移動（貼路或直線）。
    public func goToPendingDestination() {
        guard isGoToSessionActive,
              goToPhase == .idle,
              let driver = goToDriver,
              let destination = pendingLocation else { return }

        let here = driver.currentTargetLocation()
        let fromPoint = RoutePoint(latitude: here.latitude, longitude: here.longitude, altitude: here.altitude)
        let toPoint = RoutePoint(
            latitude: destination.latitude,
            longitude: destination.longitude,
            altitude: destination.altitude
        )
        pendingLocation = nil
        cancelElevationResolution()

        // 目的地就在腳邊（1 公尺內），不用移動。
        guard RouteGeometry.distanceMeters(from: fromPoint, to: toPoint) >= 1.0 else { return }

        goToDestination = destination
        goToNotice = nil

        let loop: RouteLoopMode = singleGoToLoopMode == .loop ? .once : singleGoToLoopMode
        let goalDistance = effectiveGoToTargetDistanceMeters
        let goalLaps = effectiveGoToTargetLaps(for: loop)

        switch goToPathMode {
        case .straight:
            beginGoToLeg(points: [fromPoint, toPoint], loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: false)
        case .road:
            goToPhase = .planning
            let preset = routePreset
            let gcj02 = gcj02CorrectionEnabled
            let waypoints = [
                RouteWaypoint(name: "start", latitude: fromPoint.latitude, longitude: fromPoint.longitude, altitude: fromPoint.altitude),
                RouteWaypoint(name: "destination", latitude: toPoint.latitude, longitude: toPoint.longitude, altitude: toPoint.altitude)
            ]
            goToPlanningTask?.cancel()
            goToPlanningTask = Task { @MainActor [weak self] in
                let result = await RoadRoutePlanner.planRoute(
                    waypoints: waypoints,
                    preset: preset,
                    loopMode: .once,
                    gcj02CorrectionEnabled: gcj02
                )
                guard !Task.isCancelled,
                      let self,
                      self.isGoToSessionActive,
                      self.goToPhase == .planning else { return }
                self.goToPlanningTask = nil

                // 道路路線的頭尾不一定剛好在起點、目的地上，補上頭尾，避免出發時瞬間跳到馬路上。
                var path = result.points
                if let first = path.first, RouteGeometry.distanceMeters(from: fromPoint, to: first) > 0.5 {
                    path.insert(fromPoint, at: 0)
                }
                if let last = path.last, RouteGeometry.distanceMeters(from: last, to: toPoint) > 0.5 {
                    path.append(toPoint)
                }
                if path.count < 2 {
                    path = [fromPoint, toPoint]
                }

                if !result.usedRoadRouting {
                    self.goToNotice = L10n.tr("goto.notice.road_fallback")
                } else if result.usedStraightFallback {
                    self.goToNotice = L10n.tr("goto.notice.partial_fallback")
                }
                self.beginGoToLeg(points: path, loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: false)
            }
        }
    }

    /// 移動中或規劃路線中按「中止」：停在當下的位置，模擬繼續，等待下一個目的地。
    public func haltGoTo() {
        guard isGoToSessionActive else { return }
        switch goToPhase {
        case .idle:
            return
        case .planning:
            goToPlanningTask?.cancel()
            goToPlanningTask = nil
            goToPhase = .idle
            goToDestination = nil
        case .moving:
            guard let driver = goToDriver else {
                goToPhase = .idle
                return
            }
            let stoppedAt = driver.haltInPlace()
            goToActiveLegIndex = driver.currentLegIndex()
            trajectoryProgress = driver.initialProgress()
            pendingBackgroundTrajectoryProgress = nil
            finishGoToLeg(at: stoppedAt)
        }
    }

    @discardableResult
    private func beginGoToLeg(
        points: [RoutePoint],
        loopMode: RouteLoopMode = .once,
        targetDistance: Double? = nil,
        targetLaps: Int? = nil,
        isMulti: Bool = false
    ) -> Bool {
        guard let driver = goToDriver,
              let leg = driver.retarget(
                points: points,
                loopMode: loopMode,
                targetTotalDistanceMeters: targetDistance,
                targetLaps: targetLaps
              ) else {
            goToPhase = .idle
            goToDestination = nil
            isMultiGoToLegActive = false
            return false
        }
        isMultiGoToLegActive = isMulti
        goToActiveLoopMode = loopMode
        goToActiveLegIndex = leg
        goToPathPoints = points
        rebuildGoToMapPath()
        goToPhase = .moving
        trajectoryProgress = driver.initialProgress()
        pendingBackgroundTrajectoryProgress = nil
        // 叫醒模擬迴圈，讓新路線立刻開始走。
        session?.setTrajectoryPaused(false)
        return true
    }

    /// 這一段結束（到達或中止）：停在 `location`，回到停留狀態。
    private func finishGoToLeg(at location: TargetLocation) {
        goToPathPoints = []
        rebuildGoToMapPath()
        goToPhase = .idle
        goToDestination = nil
        targetLocation = TargetLocation(
            latitude: location.latitude,
            longitude: location.longitude,
            altitude: location.altitude
        )
        reverseGeocode(wgsLocation: targetLocation)
        persistRecoveryRecord()
    }

    /// 把前往模式的路徑換算成目前地圖使用的座標（地圖來源或 GCJ-02 設定改變時也會重算）。
    private func rebuildGoToMapPath() {
        cachedGoToMapPolyline = goToPathPoints.map { toMapCoordinate($0.coordinate) }
        if let first = goToPathPoints.first, let last = goToPathPoints.last, goToPathPoints.count >= 2 {
            cachedGoToMapWaypoints = [toMapCoordinate(first.coordinate), toMapCoordinate(last.coordinate)]
        } else {
            cachedGoToMapWaypoints = []
        }
    }

    private func resetGoToState() {
        goToPathPoints = []
        rebuildGoToMapPath()
        isGoToSessionActive = false
        goToPhase = .idle
        goToDriver = nil
        goToDestination = nil
        goToNotice = nil
        goToPlanningTask?.cancel()
        goToPlanningTask = nil
        isMultiGoToLegActive = false
    }

    // MARK: - 單點 / 多點前往：停止目標、暫停、中止

    /// 前往模式的里程目標（停止目標選「里程」時）。
    public var effectiveGoToTargetDistanceMeters: Double? {
        routeStopGoalKind == .distance ? max(200.0, routeTargetDistanceKm * 1000.0) : nil
    }

    /// 前往模式的圈數目標（只有來回或繞圈才有圈數）。
    public func effectiveGoToTargetLaps(for loop: RouteLoopMode) -> Int? {
        routeStopGoalKind == .laps && loop != .once ? max(1, routeTargetLaps) : nil
    }

    /// 前往移動中：暫停（停在原地）或繼續（照原路線走）。
    public func toggleGoToPause() {
        guard isGoToSessionActive, goToPhase == .moving, let current = trajectoryProgress else { return }
        let nextPaused = !current.isPaused
        session?.setTrajectoryPaused(nextPaused)
        var updated = current
        updated.isPaused = nextPaused
        if nextPaused {
            updated.currentSpeedMps = 0
        }
        trajectoryProgress = updated
    }

    /// 前往移動中按「中止」：停在當下位置。多點前往會連路線一起取消，圖釘全部清掉。
    public func abortGoTo() {
        guard isGoToSessionActive else { return }
        let wasMulti = isMultiGoToLegActive || controlMode == .multiGoTo
        haltGoTo()
        isMultiGoToLegActive = false
        if wasMulti {
            clearMultiGoToPlan()
        }
    }

    // MARK: - 多點前往：圖釘

    /// 多點前往選用的收藏路線。
    public var multiGoToSavedRoute: SavedRoute? {
        guard let id = multiGoToSavedRouteID else { return nil }
        return savedRoutes.first { $0.id == id }
    }

    /// 多點前往現在可以改圖釘或換路線（還沒出發，或已經停下）。
    public var canEditMultiGoToPlan: Bool {
        !isRouteSessionActive && !isJoystickSessionActive && !(isGoToSessionActive && goToPhase != .idle)
    }

    /// 點地圖加一個編號圖釘。滿 20 個或出發後不能加，回傳 false。
    @discardableResult
    public func addMultiGoToPin(fromMapCoordinate mapCoord: CLLocationCoordinate2D) -> Bool {
        // 要先「設為起點」開始模擬，才放得了圖釘（跟單點前往一樣）。
        guard canEditMultiGoToPlan, isGoToSessionActive else { return false }
        if multiGoToSavedRouteID != nil {
            // 原本選的是收藏路線：改成自己排圖釘。
            multiGoToSavedRouteID = nil
        }
        guard multiGoToPins.count < Self.multiGoToMaxPins else {
            alertMessage = "多點前往最多 \(Self.multiGoToMaxPins) 個點"
            return false
        }
        let wgs = fromMapCoordinate(mapCoord)
        let pin = RouteWaypoint(
            name: "第 \(multiGoToPins.count + 1) 點",
            latitude: wgs.latitude,
            longitude: wgs.longitude,
            altitude: inspectedLocation.altitude
        )
        multiGoToPins.append(pin)
        return true
    }

    /// 刪掉最後一個圖釘。
    public func undoLastMultiGoToPin() {
        guard canEditMultiGoToPlan else { return }
        if multiGoToSavedRouteID != nil {
            multiGoToSavedRouteID = nil
            return
        }
        guard !multiGoToPins.isEmpty else { return }
        multiGoToPins.removeLast()
    }

    /// 清掉多點前往的圖釘和選用的收藏路線。
    public func clearMultiGoToPlan() {
        multiGoToPins = []
        multiGoToSavedRouteID = nil
    }

    /// 選一條收藏路線（手繪或 GPX）給多點前往跑。出發時會先飛到路線起點。
    /// 定位模式正在模擬時，會不中斷連線直接切成多點前往。
    @discardableResult
    public func selectSavedRouteForMultiGoTo(_ route: SavedRoute) -> Bool {
        guard canEditMultiGoToPlan, route.points.count >= 2 else { return false }
        enterMultiGoToMode()
        multiGoToPins = []
        multiGoToSavedRouteID = route.id
        if route.loopMode == .loop {
            multiGoToLoopMode = .loop
        }
        if let first = route.points.first {
            pendingCameraFocus = toMapCoordinate(first.coordinate)
        }
        selectedTab = 0
        return true
    }

    /// 切到多點前往模式（模擬中的定位模式會不中斷地接過來）。
    public func enterMultiGoToMode() {
        guard controlMode != .multiGoTo else { return }
        if snapshot.isRunning,
           !isGoToSessionActive,
           !isRouteSessionActive,
           !isJoystickSessionActive,
           switchRunningFixedSessionToGoTo(mode: .multiGoTo) {
            return
        }
        guard !isRouteSessionActive, !isJoystickSessionActive else { return }
        isFreehandDrawing = false
        controlMode = .multiGoTo
    }

    /// 多點前往可以按「出發」的條件：選了收藏路線，或已設好起點且至少放了一個圖釘。
    public var canStartMultiGoTo: Bool {
        guard mfiSigner != nil, canEditMultiGoToPlan else { return false }
        if multiGoToSavedRoute != nil { return true }
        return (isGoToSessionActive || snapshot.isRunning) && !multiGoToPins.isEmpty
    }

    /// 多點前往還沒模擬時：跟單點一樣，把點地圖選的地點設為起點，直接飛過去開始模擬，停在那裡。
    public func setMultiGoToStart() {
        guard !snapshot.isRunning else { return }
        startGoToSession()
        if isGoToSessionActive {
            controlMode = .multiGoTo
        }
    }

    /// 多點前往出發：照順序走過每個圖釘（或跑收藏路線）。
    public func startMultiGoTo() {
        guard canStartMultiGoTo else { return }
        let loop = multiGoToLoopMode
        let goalDistance = effectiveGoToTargetDistanceMeters
        let goalLaps = effectiveGoToTargetLaps(for: loop)

        // 收藏路線：先飛到起點，再照路線走。
        if let route = multiGoToSavedRoute {
            var path = route.points
            if loop == .loop, let first = path.first, let last = path.last,
               RouteGeometry.distanceMeters(from: first, to: last) > 1.0 {
                path.append(first)
            }
            guard let start = path.first else { return }
            let startLoc = TargetLocation(latitude: start.latitude, longitude: start.longitude, altitude: start.altitude)
            selectedPlaceName = route.name
            selectedPlaceAddress = RouteGeometry.formatDistance(route.totalDistanceMeters)

            if !snapshot.isRunning {
                beginHoldingGoToSession(at: startLoc)
                beginGoToLeg(points: path, loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: true)
                return
            }
            guard ensureGoToSessionForMulti(), let driver = goToDriver else { return }
            let here = driver.currentTargetLocation()
            let jump = RouteGeometry.distanceMeters(
                lat1: here.latitude, lon1: here.longitude,
                lat2: start.latitude, lon2: start.longitude
            )
            guard beginGoToLeg(points: path, loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: true) else { return }
            if jump > 30.0 {
                // 冷卻：從目前位置瞬移到路線起點，離開的這一刻開始計時。
                recordCooldownDeparture(from: here, to: startLoc)
                didTeleportGoToDriver(driver)
            }
            return
        }

        // 圖釘：從目前的位置（設好的起點，或走到的地方）出發，照順序走過每個點。
        var stops = multiGoToPins
        guard !stops.isEmpty, snapshot.isRunning else { return }
        guard ensureGoToSessionForMulti(), let driver = goToDriver else { return }
        let here = driver.currentTargetLocation()
        let start = RouteWaypoint(name: "start", latitude: here.latitude, longitude: here.longitude, altitude: here.altitude)
        if RouteGeometry.distanceMeters(from: start.routePoint, to: stops[0].routePoint) >= 1.0 {
            stops.insert(start, at: 0)
        }
        guard stops.count >= 2 else { return }

        pendingLocation = nil
        cancelElevationResolution()
        goToNotice = nil
        if let last = multiGoToPins.last {
            goToDestination = TargetLocation(latitude: last.latitude, longitude: last.longitude, altitude: last.altitude)
        }

        // 繞圈：最後接回第一個點，變成一個閉合的圈（只有兩個點時就是去了再回來），
        // 這樣每一圈都是走回去，不會瞬間跳回起點。
        if loop == .loop, let first = stops.first, let last = stops.last,
           RouteGeometry.distanceMeters(from: first.routePoint, to: last.routePoint) > 25.0 {
            stops.append(first)
        }

        switch goToPathMode {
        case .straight:
            let path = stops.map(\.routePoint)
            beginGoToLeg(points: path, loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: true)
        case .road:
            goToPhase = .planning
            isMultiGoToLegActive = true
            let preset = routePreset
            let gcj02 = gcj02CorrectionEnabled
            let plannedStops = stops
            let firstPoint = plannedStops[0].routePoint
            goToPlanningTask?.cancel()
            goToPlanningTask = Task { @MainActor [weak self] in
                // 圈已經自己接好了，規劃時照順序走一次就好。
                let result = await RoadRoutePlanner.planRoute(
                    waypoints: plannedStops,
                    preset: preset,
                    loopMode: .once,
                    gcj02CorrectionEnabled: gcj02
                )
                guard !Task.isCancelled,
                      let self,
                      self.isGoToSessionActive,
                      self.goToPhase == .planning else { return }
                self.goToPlanningTask = nil

                // 道路路線的開頭不一定剛好在起點上，補上起點，避免出發時瞬間跳到馬路上。
                var path = result.points
                if let first = path.first, RouteGeometry.distanceMeters(from: firstPoint, to: first) > 0.5 {
                    path.insert(firstPoint, at: 0)
                }
                if path.count < 2 {
                    path = plannedStops.map(\.routePoint)
                }
                if !result.usedRoadRouting {
                    self.goToNotice = L10n.tr("goto.notice.road_fallback")
                } else if result.usedStraightFallback {
                    self.goToNotice = L10n.tr("goto.notice.partial_fallback")
                }
                self.beginGoToLeg(points: path, loopMode: loop, targetDistance: goalDistance, targetLaps: goalLaps, isMulti: true)
            }
        }
    }

    /// 還沒模擬時：直接在 `location` 開始前往模式的模擬（跟「設為起點」一樣），停在那裡。
    private func beginHoldingGoToSession(at location: TargetLocation) {
        let keepMode = controlMode
        pendingLocation = nil
        targetLocation = location
        startGoToSession()
        if keepMode == .multiGoTo {
            controlMode = .multiGoTo
        }
    }

    /// 模擬中準備多點出發：定位模式就不中斷地切過來。成功回傳 true。
    private func ensureGoToSessionForMulti() -> Bool {
        if isGoToSessionActive { return goToPhase == .idle }
        return switchRunningFixedSessionToGoTo(mode: .multiGoTo)
    }

    /// 模擬中位置瞬間跳很遠（飛到收藏路線起點）：跟「更新到此位置」一樣重設鎖定，
    /// 並讓引擎停在起點，等系統重新鎖定外設定位再開始走。
    private func didTeleportGoToDriver(_ driver: TrajectoryDriver) {
        driver.holdForRelock()
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        lastAutoReconnectAt = 0
        session?.notifyLocationUpdated(resetKalman: true, burstSeconds: 10.0)
        persistRecoveryRecord()
        updateInjectionPhase()
        scheduleLockWatchdog()
    }

    private func rebuildMultiGoToMapCache() {
        if let route = multiGoToSavedRoute {
            cachedMultiGoToPreviewPolyline = route.points.map { toMapCoordinate($0.coordinate) }
            var pins: [CLLocationCoordinate2D] = []
            if let first = route.points.first {
                pins.append(toMapCoordinate(first.coordinate))
            }
            if let first = route.points.first, let last = route.points.last,
               RouteGeometry.distanceMeters(from: first, to: last) > 20.0 {
                pins.append(toMapCoordinate(last.coordinate))
            }
            cachedMultiGoToMapPins = pins
        } else {
            let pins = multiGoToPins.map { toMapCoordinate($0.coordinate) }
            cachedMultiGoToMapPins = pins
            var preview = pins
            if multiGoToLoopMode == .loop, preview.count >= 2, let first = preview.first {
                preview.append(first)
            }
            cachedMultiGoToPreviewPolyline = preview
        }
    }

    // MARK: - 工具面板：手繪、匯入 GPX（存成收藏）

    /// 打開手繪：在地圖上畫路線，畫好存成收藏，之後在多點前往叫出來跑。
    public func beginStandaloneFreehand() {
        guard !isRouteSessionActive, !(isGoToSessionActive && goToPhase != .idle) else { return }
        clearRoute()
        isStandaloneFreehandEditing = true
        routeCreationMode = .freehand
        isFreehandAppending = false
        isFreehandDrawing = true
    }

    /// 手繪存成收藏，然後關掉手繪。回傳存好的路線。
    @discardableResult
    public func finishStandaloneFreehand(saveAs name: String) -> SavedRoute? {
        guard isStandaloneFreehandEditing else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, plannedRoutePoints.count >= 2 else { return nil }
        let closed = RouteGeometry.distanceMeters(
            from: plannedRoutePoints[0],
            to: plannedRoutePoints[plannedRoutePoints.count - 1]
        ) <= 30.0 && plannedRoutePoints.count >= 3
        let route = SavedRoute(
            name: trimmed,
            waypoints: routeWaypoints,
            points: plannedRoutePoints,
            preset: routePreset,
            speedMetersPerSecond: routeSpeedMps,
            loopMode: closed ? .loop : .once,
            totalDistanceMeters: plannedRouteDistanceMeters,
            isFreehand: true
        )
        savedRoutes.insert(route, at: 0)
        store.saveSavedRoutes(savedRoutes)
        RelocAppShortcuts.updateAppShortcutParameters()
        cancelStandaloneFreehand()
        return route
    }

    /// 不存，直接關掉手繪。
    public func cancelStandaloneFreehand() {
        guard isStandaloneFreehandEditing else { return }
        isFreehandDrawing = false
        isStandaloneFreehandEditing = false
        routeCreationMode = .road
        clearRoute()
    }

    /// 匯入 GPX：單一個點就直接選那個點；路線就存成收藏（不會切到軌跡模式）。
    /// 成功回傳 true。
    @discardableResult
    public func importGPXToSavedRoutes(from url: URL) -> Bool {
        defer { cleanupImportedCopyIfOwned(url) }
        do {
            let result = try GPXCodec.parse(fileURL: url, defaultAltitude: inspectedLocation.altitude)
            if result.isSinglePoint, let pt = result.points.first {
                selectedTab = 0
                if !(isGoToSessionActive && goToPhase != .idle) && !isRouteSessionActive {
                    selectWGSLocation(
                        TargetLocation(latitude: pt.latitude, longitude: pt.longitude, altitude: pt.altitude),
                        name: result.name,
                        resolveAltitude: !result.hasElevation
                    )
                    pendingCameraFocus = pendingMapCoordinate ?? activeMapCoordinate
                }
                return true
            }
            guard result.points.count >= 2 else {
                alertMessage = "這個 GPX 檔裡沒有可以用的路線"
                return false
            }
            let fallbackName = url.deletingPathExtension().lastPathComponent
            let rawName = (result.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? fallbackName : rawName
            let route = SavedRoute(
                name: name,
                waypoints: result.waypoints,
                points: result.points,
                preset: routePreset,
                speedMetersPerSecond: routeSpeedMps,
                loopMode: result.isClosedLoop ? .loop : .once,
                totalDistanceMeters: RouteGeometry.totalDistance(of: result.points),
                isFreehand: true
            )
            savedRoutes.insert(route, at: 0)
            store.saveSavedRoutes(savedRoutes)
            RelocAppShortcuts.updateAppShortcutParameters()

            // 沒有高度資料的 GPX：背景補上地形高度，補好再更新收藏。
            if !result.hasElevation {
                let routeID = route.id
                let base = result.points
                Task { @MainActor [weak self] in
                    let enriched = await RoadRoutePlanner.enrichElevationProfile(for: base)
                    guard let self,
                          enriched.count == base.count,
                          let idx = self.savedRoutes.firstIndex(where: { $0.id == routeID }) else { return }
                    self.savedRoutes[idx].points = enriched
                    self.store.saveSavedRoutes(self.savedRoutes)
                }
            }

            // 停著的時候直接選給多點前往，方便馬上跑。
            if canEditMultiGoToPlan {
                selectSavedRouteForMultiGoTo(route)
            }
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - 冷卻計時：瞬移時自動記錄

    /// 已知的真實位置（沒有就回傳 nil）。
    private var bestKnownRealLocation: TargetLocation? {
        if let cached = lastKnownRealLocation {
            return cached
        }
        if let latest = coreLocation.latest, latest.isProducedByAccessory == false {
            return TargetLocation(latitude: latest.latitude, longitude: latest.longitude, altitude: latest.altitude)
        }
        return nil
    }

    /// 冷卻倒數要算到的位置：模擬中是現在的模擬位置（走路也跟著更新），沒在模擬時是真實位置。
    public var cooldownReferenceLocation: TargetLocation {
        if snapshot.isRunning {
            return currentLiveCoordinateSummary
        }
        return bestKnownRealLocation ?? targetLocation
    }

    /// 瞬移離開 `from` 的最後一刻：自動記成「在那裡完成動作，時間是現在」。
    /// 走路（前往模式移動）不會呼叫這裡，所以走路不算冷卻。距離不到 30 公尺不算瞬移。
    private func recordCooldownDeparture(from: TargetLocation?, to: TargetLocation?) {
        guard let from else { return }
        if let to {
            let meters = RouteGeometry.distanceMeters(
                lat1: from.latitude, lon1: from.longitude,
                lat2: to.latitude, lon2: to.longitude
            )
            guard meters >= 30.0 else { return }
        }
        CooldownTimer.shared.recordAction(latitude: from.latitude, longitude: from.longitude)
    }

    public func updateJoystickInput(magnitude: Double, headingDegrees: Double?) {
        guard isJoystickSessionActive else { return }
        session?.setJoystickVector(magnitude: magnitude, headingDegrees: headingDegrees)
    }

    public func toggleJoystickCruiseLock() {
        guard isJoystickSessionActive else { return }
        joystickCruiseLocked.toggle()
        session?.setJoystickCruiseLocked(joystickCruiseLocked)
        if var prog = joystickProgress {
            prog.isCruiseLocked = joystickCruiseLocked
            joystickProgress = prog
        }
    }

    private func startSessionInternal(
        mode: SessionMode,
        trajectoryDriver: TrajectoryDriver?,
        joystickDriver: JoystickDriver?,
        durationOverrideSeconds: TimeInterval? = nil
    ) {
        guard !snapshot.isRunning else { return }
        guard let mfiSigner else {
            alertMessage = L10n.tr("error.mfi_unavailable")
            isRouteSessionActive = false
            trajectoryProgress = nil
            resetGoToState()
            isJoystickSessionActive = false
            joystickProgress = nil
            return
        }

        if trajectoryDriver == nil && joystickDriver == nil {
            isRouteSessionActive = false
            trajectoryProgress = nil
            pendingBackgroundTrajectoryProgress = nil
            isJoystickSessionActive = false
            joystickProgress = nil
            joystickCruiseLocked = false
            pendingBackgroundJoystickProgress = nil
            if let pending = pendingLocation {
                targetLocation = pending
                pendingLocation = nil
            }
            recordRecent(name: selectedPlaceName, subtitle: selectedPlaceAddress, location: targetLocation)
            persistRecoveryRecord()
        }
        // 冷卻：從真實位置瞬移到模擬起點。剛結束上一段模擬時（捷徑直接換點）已經記過離開的位置，就不再蓋掉。
        let justRecorded = CooldownTimer.shared.lastAction.map { abs($0.date.timeIntervalSinceNow) < 10.0 } ?? false
        if !justRecorded {
            recordCooldownDeparture(from: bestKnownRealLocation, to: targetLocation)
        }
        interruptedSession = nil

        let effectiveDuration = durationOverrideSeconds ?? durationSeconds
        let config = SessionConfiguration(
            mode: mode,
            intervalSeconds: intervalSeconds,
            durationSeconds: mode == .probe ? max(20.0, effectiveDuration) : effectiveDuration
        )

        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        isLocationRefreshGuideActive = false
        lastAutoReconnectAt = 0
        pendingBackgroundSnapshot = nil
        loggedReducedAccuracyForSession = false
        cancelRestoreRecovery()
        injectionPhase = .connecting
        cancelTriggerTasks()

        // Arm a temporary OS background task until iAP2 auth completes and activates pure CoreLocation
        // background keep-alive (no silent audio playback, no internal GPS wake before auth).
        keepAlive.prepareForSession()

        let sessionID = UUID()
        let newSession = AccessoryLocationSession(
            id: sessionID,
            initialLocation: targetLocation,
            microJitterEnabled: microJitterEnabled,
            trajectoryDriver: trajectoryDriver,
            joystickDriver: joystickDriver,
            onEvent: { [weak self] event in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.appendEvent(event)
                }
            },
            onSnapshot: { [weak self] snap in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let stateChanged = self.snapshot.isRunning != snap.isRunning
                        || self.snapshot.linkReady != snap.linkReady
                        || self.snapshot.identified != snap.identified
                        || self.snapshot.authenticated != snap.authenticated
                        || self.snapshot.activeSentences != snap.activeSentences
                        || self.snapshot.lastError != snap.lastError

                    if self.isAppInForeground || stateChanged || !self.isAccessoryLocationConfirmed {
                        self.pendingBackgroundSnapshot = nil
                        self.snapshot = snap
                        self.updateInjectionPhase()
                    } else {
                        self.pendingBackgroundSnapshot = snap
                    }

                    if !snap.isRunning {
                        self.session = nil
                        self.pendingBackgroundSnapshot = nil
                        self.pendingBackgroundTrajectoryProgress = nil
                        self.pendingBackgroundJoystickProgress = nil
                        self.isRouteSessionActive = false
                        self.trajectoryProgress = nil
                        self.resetGoToState()
                        self.isJoystickSessionActive = false
                        self.joystickProgress = nil
                        self.joystickCruiseLocked = false
                        self.cancelTriggerTasks()
                        self.keepAlive.stop()
                        self.coreLocation.setExternalFeedActive(false)
                        if snap.lastError == nil {
                            self.store.saveInterruptedSession(nil)
                            self.interruptedSession = nil
                        } else {
                            self.interruptedSession = self.store.loadInterruptedSession()
                        }
                        if !self.isRestoringRealLocation {
                            self.coreLocation.stop()
                        }
                        self.isAccessoryLocationConfirmed = false
                        self.needsLocationServiceRefresh = false
                        self.injectionPhase = .idle
                        if self.isLocationRefreshGuideActive {
                            self.isLocationRefreshGuideActive = false
                            LocationRefreshPresenter.shared.finishLocationRefresh(succeeded: false, message: L10n.tr("pip.finish.stopped.message"))
                        }
                    }
                }
            },
            onTrajectoryProgress: { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let importantTransition = self.trajectoryProgress?.isCompleted != progress.isCompleted
                        || self.trajectoryProgress?.isWaitingForStartLock != progress.isWaitingForStartLock
                        || self.trajectoryProgress?.lapCount != progress.lapCount
                        || self.trajectoryProgress?.isPaused != progress.isPaused
                        || self.trajectoryProgress?.isBriefStopping != progress.isBriefStopping
                    if self.isAppInForeground || importantTransition {
                        self.pendingBackgroundTrajectoryProgress = nil
                        self.trajectoryProgress = progress
                    } else {
                        self.pendingBackgroundTrajectoryProgress = progress
                    }
                    // 前往模式：這一段走到終點就自動停下，等待下一個目的地。
                    if self.isGoToSessionActive,
                       self.goToPhase == .moving,
                       progress.legIndex == self.goToActiveLegIndex,
                       progress.isCompleted {
                        self.finishGoToLeg(at: progress.currentLocation)
                    }
                }
            },
            onJoystickProgress: { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    let importantTransition = self.joystickProgress?.isWaitingForStartLock != progress.isWaitingForStartLock
                        || self.joystickProgress?.isCruiseLocked != progress.isCruiseLocked
                        || self.joystickProgress?.isMoving != progress.isMoving
                    if self.isAppInForeground || importantTransition {
                        self.pendingBackgroundJoystickProgress = nil
                        self.joystickProgress = progress
                    } else {
                        self.pendingBackgroundJoystickProgress = progress
                    }
                }
            },
            onAuthenticated: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleSessionAuthenticated()
                }
            },
            onLocationRequested: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleLocationSubscribed()
                }
            },
            onLocationStopped: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.handleLocationStoppedBySystem()
                }
            },
            onSubscriptionRestarted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.keepAlive.refreshAfterLocationToggle()
                }
            },
            onReconnecting: { [weak self] in
                Task { @MainActor in
                    guard let self, self.session?.id == sessionID else { return }
                    self.keepAlive.beginTransientBackgroundBridge(reason: "Reloc.Reconnect")
                }
            }
        )
        newSession.setFallbackRealLocation(lastKnownRealLocation)
        self.session = newSession
        snapshot.isRunning = true
        newSession.start(configuration: config, mfiSigner: mfiSigner)
    }

    public func stopAndRestore() {
        // 冷卻：結束模擬就是從模擬位置瞬移回真實位置，離開的這一刻開始計時。
        if snapshot.isRunning {
            recordCooldownDeparture(from: currentLiveCoordinateSummary, to: bestKnownRealLocation)
        }
        cancelTriggerTasks()
        let activeSession = session
        session = nil
        pendingBackgroundSnapshot = nil
        pendingBackgroundTrajectoryProgress = nil
        pendingBackgroundJoystickProgress = nil
        isRouteSessionActive = false
        trajectoryProgress = nil
        resetGoToState()
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        activeSession?.stop()
        keepAlive.stop()
        coreLocation.setExternalFeedActive(false)
        snapshot.isRunning = false
        snapshot.activeSentences = []
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        injectionPhase = .idle
        if isLocationRefreshGuideActive {
            isLocationRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
        store.saveInterruptedSession(nil)
        interruptedSession = nil
        beginRealLocationRecovery()
    }

    // MARK: - Post-Stop Real GPS Recovery

    private func cancelRestoreRecovery() {
        restoreTask?.cancel()
        restoreTask = nil
        restoreNoticeTask?.cancel()
        restoreNoticeTask = nil
        isRestoringRealLocation = false
        needsRestoreLocationRefresh = false
        realLocationRestoredNotice = false
        if isRestoreRefreshGuideActive {
            isRestoreRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
    }

    private func beginRealLocationRecovery() {
        restoreTask?.cancel()
        restoreNoticeTask?.cancel()
        restoreNoticeTask = nil
        isRestoringRealLocation = true
        needsRestoreLocationRefresh = false
        realLocationRestoredNotice = false
        lastRestoreAuthStatus = coreLocation.authorizationStatus

        restoreTask = Task { @MainActor [weak self] in
            // Wait briefly for Void NMEA (GGA quality=0 / RMC status=V) + iAP2 RST + tunnel close to flush.
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, let self, !self.snapshot.isRunning else { return }

            // Actively request fresh internal GNSS/Wi-Fi/Cell fix so `locationd` flushes the cached accessory fix.
            self.coreLocation.requestAndStart()
            self.coreLocation.pulseForAccessoryLock(requestSingleFix: true)
            self.appendEvent(ProtocolEvent(
                name: "real_location_recovery_started",
                detail: "{\"event\":\"real_location_recovery_started\"}"
            ))

            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            self.coreLocation.pulseForAccessoryLock(requestSingleFix: true)

            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            // Indoors / weak GNSS: offer 1-tap PiP Location Services flush to guarantee instant restoration.
            self.needsRestoreLocationRefresh = true

            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, self.isRestoringRealLocation, !self.snapshot.isRunning else { return }
            if !self.isRestoreRefreshGuideActive {
                self.coreLocation.stop()
                self.isRestoringRealLocation = false
            }
        }
    }

    private func handleCoreLocationAuthChangeForRestore(_ status: CLAuthorizationStatus) {
        let prev = lastRestoreAuthStatus
        lastRestoreAuthStatus = status

        // Active injection refresh guide: react directly to real system Location Services OFF/ON transitions.
        if isLocationRefreshGuideActive && snapshot.isRunning {
            if status == .denied || status == .restricted {
                locationStopDebounceTask?.cancel()
                locationStopDebounceTask = nil
                if !locationRefreshSawDisabled {
                    locationRefreshSawDisabled = true
                    startLocationRefreshCountdown()
                }
            } else if locationRefreshSawDisabled,
                      (prev == .denied || prev == .restricted),
                      (status == .authorizedAlways || status == .authorizedWhenInUse) {
                refreshCountdownTask?.cancel()
                refreshCountdownTask = nil
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 3,
                    headline: L10n.tr("pip.step3.reopened.headline"),
                    subtitle: L10n.tr("pip.step3.reopened.subtitle")
                )
                session?.triggerFastBurst(seconds: 25.0)
                schedulePostRefreshRecoveryWatchdog()
            }
            return
        }

        guard isRestoreRefreshGuideActive else { return }

        if status == .denied || status == .restricted {
            // User just toggled Location Services OFF -> start 5s countdown in PiP!
            startRestoreRefreshCountdown()
        } else if (prev == .denied || prev == .restricted)
            && (status == .authorizedAlways || status == .authorizedWhenInUse) {
            refreshCountdownTask?.cancel()
            refreshCountdownTask = nil
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.restoring.headline"),
                subtitle: L10n.tr("pip.step3.restoring.subtitle")
            )
            coreLocation.requestAndStart()
            coreLocation.pulseForAccessoryLock(requestSingleFix: true)
        }
    }

    public func launchOneTapRestoreRefresh(skipAutoSettingsJump: Bool = false) {
        restoreTask?.cancel()
        restoreTask = nil
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        isRestoreRefreshGuideActive = true
        isRestoringRealLocation = true
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        LocationRefreshPresenter.shared.startLocationRefreshGuide(countdownSeconds: 7, isDistant: false)
        LocationRefreshPresenter.shared.updateLocationRefresh(
            step: 1,
            headline: L10n.tr("pip.step1.headline"),
            subtitle: L10n.tr("pip.step1.restore.subtitle")
        )
        guard !skipAutoSettingsJump else { return }
        // Let PiP enter smoothly before switching apps to Settings (avoids transition stutter).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.isRestoreRefreshGuideActive else { return }
            self.openLocationServicesSettings()
        }
    }

    private func startRestoreRefreshCountdown() {
        refreshCountdownTask?.cancel()
        let countdownTotal = 7
        refreshCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: countdownTotal, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.isRestoreRefreshGuideActive else { return }
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 2,
                    headline: L10n.tr("pip.step2.restore.headline"),
                    subtitle: L10n.tr("pip.step2.subtitle"),
                    countdown: remaining
                )
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, self.isRestoreRefreshGuideActive else { return }
            RelocTheme.hapticMedium()
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.enable.headline"),
                subtitle: L10n.tr("pip.step3.restore.subtitle"),
                countdown: 0
            )
        }
    }

    // MARK: - Fast-Lock Auto-Trigger & One-Tap PiP Location Refresh

    private func cancelTriggerTasks() {
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        lockWatchdogTask?.cancel()
        lockWatchdogTask = nil
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        unexpectedStopRecoveryTask?.cancel()
        unexpectedStopRecoveryTask = nil
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        locationStopDebounceTask?.cancel()
        locationStopDebounceTask = nil
        locationRefreshSawDisabled = false
    }

    private func canTriggerAutoReconnect() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return lastAutoReconnectAt == 0 || (now - lastAutoReconnectAt) >= autoReconnectCooldownSeconds
    }

    private func handleSessionAuthenticated(forceRestartLocation: Bool = true) {
        guard snapshot.isRunning else { return }
        // Route LiveCoreLocationMonitor through BackgroundKeepAlive's single CLLocationManager
        // to avoid running two simultaneous navigation-grade CoreLocation consumers.
        coreLocation.setExternalFeedActive(true)
        // Activate navigation-grade CoreLocation right AFTER iAP2 auth succeeds so `locationd`
        // immediately pairs this fresh request with our authenticated external MFi GPS accessory.
        keepAlive.activateLocationSubscription(forceRestart: forceRestartLocation)
        updateInjectionPhase()

        // Escalating wake-up strategy if `locationd` doesn't dispatch 0xFFFA promptly:
        // 1–2: non-destructive accuracy-tier nudge (avoids dropping active consumers to 0)
        // 3: hard CoreLocation pulse
        // 4: cooldown-guarded iAP2 link reconnect to clear stale `iap2d` state, then surface 1-tap refresh.
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = Task { @MainActor [weak self] in
            for attempt in 1...3 {
                let delayNs: UInt64 = attempt == 1 ? 1_500_000_000 : 2_000_000_000
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
                if !self.snapshot.activeSentences.isEmpty { return }
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_pulse",
                    detail: "{\"event\":\"auto_subscription_pulse\",\"attempt\":\(attempt),\"mode\":\"\(attempt < 3 ? "nudge" : "pulse")\"}"
                ))
                if attempt < 3 {
                    self.keepAlive.nudgeLocationSubscription()
                } else {
                    self.keepAlive.pulseLocationSubscription()
                }
            }

            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
            if !self.snapshot.activeSentences.isEmpty { return }

            if self.canTriggerAutoReconnect() {
                self.lastAutoReconnectAt = ProcessInfo.processInfo.systemUptime
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_reconnect",
                    detail: "{\"event\":\"auto_subscription_reconnect\"}"
                ))
                self.session?.requestLinkReconnect(reason: "waiting_subscription_timeout")
            } else {
                self.needsLocationServiceRefresh = true
            }
        }
    }

    private func handleLocationSubscribed() {
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        unexpectedStopRecoveryTask?.cancel()
        unexpectedStopRecoveryTask = nil
        locationStopDebounceTask?.cancel()
        locationStopDebounceTask = nil
        updateInjectionPhase()

        if isLocationRefreshGuideActive {
            if locationRefreshSawDisabled {
                refreshCountdownTask?.cancel()
                refreshCountdownTask = nil
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 3,
                    headline: L10n.tr("pip.step3.subscribed.headline"),
                    subtitle: L10n.tr("pip.step3.subscribed.subtitle")
                )
                session?.triggerFastBurst(seconds: 25.0)
                schedulePostRefreshRecoveryWatchdog()
            }
            return
        }
        scheduleLockWatchdog()
    }

    private func handleLocationStoppedBySystem() {
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        session?.markCoreLocationConfirmed(false)
        updateInjectionPhase()

        // Debounce 0xFFFC by 0.9s during PiP refresh so transient app-switch hiccups never falsely
        // start the countdown before the user actually toggles Location Services off.
        if isLocationRefreshGuideActive && !locationRefreshSawDisabled {
            locationStopDebounceTask?.cancel()
            locationStopDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.isLocationRefreshGuideActive,
                      !self.locationRefreshSawDisabled,
                      self.snapshot.isRunning,
                      self.snapshot.activeSentences.isEmpty else { return }
                self.locationRefreshSawDisabled = true
                self.startLocationRefreshCountdown()
            }
            return
        }

        // Unexpected 0xFFFC during a multi-hour background session: debounce briefly, then
        // wake 0xFFFA non-destructively (never dropping the background location assertion).
        if !isLocationRefreshGuideActive && snapshot.isRunning {
            unexpectedStopRecoveryTask?.cancel()
            unexpectedStopRecoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.snapshot.isRunning,
                      !self.isLocationRefreshGuideActive,
                      self.snapshot.activeSentences.isEmpty else { return }
                self.appendEvent(ProtocolEvent(
                    name: "auto_subscription_recovery_after_stop",
                    detail: "{\"event\":\"auto_subscription_recovery_after_stop\"}"
                ))
                self.handleSessionAuthenticated(forceRestartLocation: false)
            }
        }
    }

    private func scheduleLockWatchdog() {
        lockWatchdogTask?.cancel()
        lockWatchdogTask = Task { @MainActor [weak self] in
            // Stage 1 (2.0s): boost valid NMEA stream to 5 Hz + non-destructive CoreLocation nudge.
            // Never emit void NMEA (quality=0) or tear down an active 0xFFFA endpoint here, as doing so
            // drops external GPS authority and causes CLNMEAScreener to lock onto real Wi-Fi/Cell fixes.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.appendEvent(ProtocolEvent(
                    name: "auto_lock_nudge",
                    detail: "{\"event\":\"auto_lock_nudge\"}"
                ))
                self.session?.triggerFastBurst(seconds: 12.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // Stage 2 (5.0s): second non-destructive nudge while keeping the healthy 0xFFFA stream unbroken.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.session?.triggerFastBurst(seconds: 10.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // Stage 3 (8.0s): if valid NMEA has been ACKed for 8s without confirmation, CLNMEAScreener
            // is blocking the jump — surface the 1-tap Location Services refresh banner cleanly.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning else { return }
            if !self.isAccessoryLocationConfirmed {
                self.needsLocationServiceRefresh = true
            }
        }
    }

    private func resetDeadReckoningTracker() {
        lastAccessoryVerticalAccuracy = nil
        consecutiveVertAccIncreases = 0
        lastAccessoryReportedCoordinate = nil
    }

    private func evaluateCoreLocationConfirmation(_ telemetry: LiveLocationTelemetry?) {
        if let telemetry, telemetry.isProducedByAccessory == false {
            let real = TargetLocation(latitude: telemetry.latitude, longitude: telemetry.longitude, altitude: telemetry.altitude)
            lastKnownRealLocation = real
            session?.setFallbackRealLocation(real)
            let shouldPersist: Bool
            if let prev = lastPersistedRealLocation {
                shouldPersist = RouteGeometry.distanceMeters(
                    lat1: prev.latitude,
                    lon1: prev.longitude,
                    lat2: real.latitude,
                    lon2: real.longitude
                ) > 50.0
            } else {
                shouldPersist = true
            }
            if shouldPersist {
                lastPersistedRealLocation = real
                store.saveCachedRealLocation(real)
            }
        }
        // Post-stop recovery check: wait until `locationd` delivers a fresh internal (non-accessory) fix.
        if isRestoringRealLocation && !snapshot.isRunning {
            guard let telemetry else { return }
            let isFresh = abs(telemetry.timestamp.timeIntervalSinceNow) < 15.0
            if isFresh && telemetry.isProducedByAccessory == false {
                restoreTask?.cancel()
                restoreTask = nil
                isRestoringRealLocation = false
                needsRestoreLocationRefresh = false
                realLocationRestoredNotice = true
                coreLocation.stop()
                RelocTheme.hapticSuccess()
                appendEvent(ProtocolEvent(
                    name: "real_location_restored",
                    detail: String(format: "{\"event\":\"real_location_restored\",\"lat\":%.5f,\"lon\":%.5f,\"accuracy_m\":%.1f}", telemetry.latitude, telemetry.longitude, telemetry.horizontalAccuracy)
                ))
                if isRestoreRefreshGuideActive {
                    isRestoreRefreshGuideActive = false
                    refreshCountdownTask?.cancel()
                    refreshCountdownTask = nil
                    LocationRefreshPresenter.shared.finishLocationRefresh(
                        succeeded: true,
                        message: L10n.tr("pip.finish.restored.message"),
                        headline: L10n.tr("pip.finish.restored.headline")
                    )
                }
                restoreNoticeTask?.cancel()
                restoreNoticeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.realLocationRestoredNotice = false
                }
            }
            return
        }

        guard snapshot.isRunning, let telemetry else {
            if !snapshot.isRunning {
                isAccessoryLocationConfirmed = false
                resetDeadReckoningTracker()
            }
            return
        }
        if coreLocation.isReducedAccuracy && !loggedReducedAccuracyForSession {
            loggedReducedAccuracyForSession = true
            appendEvent(ProtocolEvent(
                name: "reduced_accuracy_detected",
                detail: "{\"event\":\"reduced_accuracy_detected\"}",
                isError: true
            ))
        }
        let expectedLoc = session?.currentComparisonLocation() ?? targetLocation
        let targetCL = CLLocation(latitude: expectedLoc.latitude, longitude: expectedLoc.longitude)
        let reportedCL = CLLocation(latitude: telemetry.latitude, longitude: telemetry.longitude)
        let distance = targetCL.distance(from: reportedCL)
        let isFreshFix = abs(telemetry.timestamp.timeIntervalSinceNow) < 10.0

        // Detect iOS `locationd` @ClxADL dead-reckoning propagation when `CLNmeaScreener` rejects NMEA:
        // locationd keeps emitting `isProducedByAccessory == true` at the frozen prior coordinate while
        // `verticalAccuracy` inflates monotonically (~0.5 m/s) past 20 m.
        var isDeadReckoningFrozen = false
        if telemetry.isProducedByAccessory == true {
            let movedMeters: Double
            if let prevCoord = lastAccessoryReportedCoordinate {
                movedMeters = RouteGeometry.distanceMeters(
                    lat1: prevCoord.latitude,
                    lon1: prevCoord.longitude,
                    lat2: telemetry.latitude,
                    lon2: telemetry.longitude
                )
            } else {
                movedMeters = 0.0
            }
            let moveFloorMeters = (isTrajectoryDrivenSession || isJoystickSessionActive) ? 0.5 : 1.5
            if movedMeters >= moveFloorMeters {
                consecutiveVertAccIncreases = 0
            } else if telemetry.verticalAccuracy >= 0, let prevVert = lastAccessoryVerticalAccuracy {
                if telemetry.verticalAccuracy > prevVert + 0.05 {
                    consecutiveVertAccIncreases += 1
                } else if telemetry.verticalAccuracy < prevVert - 0.1 {
                    consecutiveVertAccIncreases = 0
                }
            }
            lastAccessoryVerticalAccuracy = telemetry.verticalAccuracy >= 0 ? telemetry.verticalAccuracy : nil
            lastAccessoryReportedCoordinate = CLLocationCoordinate2D(latitude: telemetry.latitude, longitude: telemetry.longitude)
            if consecutiveVertAccIncreases >= 6 && telemetry.verticalAccuracy >= 20.0 {
                isDeadReckoningFrozen = true
            }
        } else {
            resetDeadReckoningTracker()
        }

        // Tight distance thresholds prevent stale dead-reckoned pins from falsely confirming a route.
        // Use the live (unthrottled) progress while backgrounded so high-speed driving/cycling
        // doesn't fall back to a stale foreground speed and falsely trigger lock loss.
        let maxDistanceMeters: Double
        if isTrajectoryDrivenSession {
            let waitingForLock = session?.isTrajectoryWaitingForLock() ?? true
            let liveProg = pendingBackgroundTrajectoryProgress ?? trajectoryProgress
            if waitingForLock {
                maxDistanceMeters = 25.0
            } else if let prog = liveProg, !prog.isPaused && !prog.isCompleted {
                maxDistanceMeters = max(35.0, prog.currentSpeedMps * 3.5)
            } else {
                maxDistanceMeters = 50.0
            }
        } else if isJoystickSessionActive {
            let waitingForLock = session?.isTrajectoryWaitingForLock() ?? true
            let liveJoy = pendingBackgroundJoystickProgress ?? joystickProgress
            if waitingForLock {
                maxDistanceMeters = 25.0
            } else if let joy = liveJoy, joy.isMoving {
                maxDistanceMeters = max(40.0, joy.currentSpeedMps * 3.5)
            } else {
                maxDistanceMeters = 55.0
            }
        } else {
            maxDistanceMeters = 80.0
        }

        let hasFreshSessionPackets = isAccessoryLocationConfirmed || snapshot.packetsAcknowledged >= 2
        let confirmed = !snapshot.activeSentences.isEmpty
            && hasFreshSessionPackets
            && isFreshFix
            && (telemetry.isProducedByAccessory == true)
            && !isDeadReckoningFrozen
            && distance < maxDistanceMeters

        if confirmed {
            consecutiveLockLossCount = 0
        } else if isAccessoryLocationConfirmed {
            consecutiveLockLossCount += 1
            // Tolerate brief transient lag on tight turns (3 misses while still accessory-sourced;
            // 2 misses if internal GPS took over; immediate hold if @ClxADL dead-reckoning froze).
            let requiredMisses = (telemetry.isProducedByAccessory == true) ? 3 : 2
            if !isDeadReckoningFrozen && consecutiveLockLossCount < requiredMisses {
                return
            }
        }

        if confirmed != isAccessoryLocationConfirmed {
            let wasConfirmed = isAccessoryLocationConfirmed
            isAccessoryLocationConfirmed = confirmed
            session?.markCoreLocationConfirmed(confirmed)
            if confirmed {
                needsLocationServiceRefresh = false
                lockWatchdogTask?.cancel()
                lockWatchdogTask = nil
                keepAlive.endTransientBackgroundBridge()
                RelocTheme.hapticSuccess()
                appendEvent(ProtocolEvent(
                    name: "accessory_location_confirmed",
                    detail: String(format: "{\"event\":\"accessory_location_confirmed\",\"distance_m\":%.1f,\"accuracy_m\":%.1f,\"vert_acc_m\":%.1f,\"alt_m\":%.1f}", distance, telemetry.horizontalAccuracy, telemetry.verticalAccuracy, telemetry.altitude)
                ))
                if isLocationRefreshGuideActive {
                    isLocationRefreshGuideActive = false
                    locationRefreshRetryCount = 0
                    postRefreshRecoveryTask?.cancel()
                    postRefreshRecoveryTask = nil
                    refreshCountdownTask?.cancel()
                    refreshCountdownTask = nil
                    LocationRefreshPresenter.shared.finishLocationRefresh(
                        succeeded: true,
                        message: L10n.format("pip.finish.succeeded.message", selectedPlaceName)
                    )
                }
            } else if wasConfirmed && !isLocationRefreshGuideActive && !snapshot.activeSentences.isEmpty {
                // Mid-session lock drift or `CLNmeaScreener` dead-reckoning freeze: hold trajectory,
                // burst valid NMEA, and surface refresh banner immediately if screening blocked updates.
                let reason = isDeadReckoningFrozen ? "dead_reckoning_screening_block" : "coordinate_drift"
                appendEvent(ProtocolEvent(
                    name: "accessory_lock_lost",
                    detail: String(format: "{\"event\":\"accessory_lock_lost\",\"reason\":\"%@\",\"distance_m\":%.1f,\"vert_acc_m\":%.1f}", reason, distance, telemetry.verticalAccuracy),
                    isError: isDeadReckoningFrozen
                ))
                session?.triggerFastBurst(seconds: 15.0)
                keepAlive.nudgeLocationSubscription()
                if isDeadReckoningFrozen {
                    needsLocationServiceRefresh = true
                }
                scheduleLockWatchdog()
            }
            updateInjectionPhase()
        } else if !confirmed && isDeadReckoningFrozen && !needsLocationServiceRefresh && !isLocationRefreshGuideActive {
            needsLocationServiceRefresh = true
            appendEvent(ProtocolEvent(
                name: "accessory_screening_blocked",
                detail: String(format: "{\"event\":\"accessory_screening_blocked\",\"distance_m\":%.1f,\"vert_acc_m\":%.1f}", distance, telemetry.verticalAccuracy),
                isError: true
            ))
            updateInjectionPhase()
        }
    }

    private func updateInjectionPhase() {
        guard snapshot.isRunning else {
            injectionPhase = .idle
            return
        }
        if isAccessoryLocationConfirmed {
            injectionPhase = .activeConfirmed
        } else if !snapshot.activeSentences.isEmpty || snapshot.packetsAcknowledged > 0 {
            injectionPhase = .injectingPendingLock
        } else if snapshot.authenticated {
            injectionPhase = .waitingSubscription
        } else {
            injectionPhase = .connecting
        }
    }

    /// Launches a floating PiP countdown guide and jumps straight to iOS Location Services Settings
    /// for a guaranteed 100% cache flush when `locationd` clings to a stale internal GNSS/Wi-Fi fix.
    public func launchOneTapLocationRefresh(skipAutoSettingsJump: Bool = false) {
        guard snapshot.isRunning else { return }
        // Cancel background pulse/watchdog tasks immediately so they never stop CLLocationManager
        // and falsely trigger a 0xFFFC countdown before the user touches Location Services.
        cancelTriggerTasks()
        let countdown = effectiveRefreshCountdownSeconds
        let distant = isDistantFromRealLocation || isInspectedLocationDistant
        // Acquire a temporary OS background task (~25–30s) paired with PiP to bridge the
        // Location Services OFF window without playing any silent audio.
        keepAlive.beginTransientBackgroundBridge(reason: "Reloc.LocationRefresh")
        isLocationRefreshGuideActive = true
        locationRefreshSawDisabled = false
        locationRefreshRetryCount = 0
        lastRestoreAuthStatus = coreLocation.authorizationStatus
        LocationRefreshPresenter.shared.startLocationRefreshGuide(countdownSeconds: countdown, isDistant: distant)
        session?.triggerFastBurst(seconds: max(60.0, Double(countdown) + 40.0))
        guard !skipAutoSettingsJump else { return }
        // Wait briefly for PiP to enter smoothly before switching to Settings (prevents stutter).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.isLocationRefreshGuideActive, self.snapshot.isRunning else { return }
            self.openLocationServicesSettings()
        }
    }

    private func handleRefreshGuideClosed() {
        let wasInjectionGuide = isLocationRefreshGuideActive
        let wasRestoreGuide = isRestoreRefreshGuideActive
        isLocationRefreshGuideActive = false
        isRestoreRefreshGuideActive = false
        locationRefreshSawDisabled = false
        refreshCountdownTask?.cancel()
        refreshCountdownTask = nil
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        if wasInjectionGuide && snapshot.isRunning {
            keepAlive.endTransientBackgroundBridge()
            if !isAccessoryLocationConfirmed {
                if snapshot.activeSentences.isEmpty {
                    handleSessionAuthenticated(forceRestartLocation: false)
                } else {
                    scheduleLockWatchdog()
                }
            }
        }
        if wasRestoreGuide && !snapshot.isRunning {
            restoreTask?.cancel()
            restoreTask = nil
            isRestoringRealLocation = false
            needsRestoreLocationRefresh = false
            coreLocation.stop()
        }
    }

    /// Actively monitors lock acquisition after the user re-enables Location Services inside the PiP guide.
    /// Wakes stalled 0xFFFA subscriptions after long 18–30s OFF windows, nudges CoreLocation, and allows
    /// an immediate in-place longer retry if distant cache still resisted the first toggle.
    private func schedulePostRefreshRecoveryWatchdog() {
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = Task { @MainActor [weak self] in
            // 2.5s: if 0xFFFA hasn't returned yet after a long Location Services OFF window, wake it.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            if self.snapshot.activeSentences.isEmpty {
                self.appendEvent(ProtocolEvent(
                    name: "post_refresh_wake_subscription",
                    detail: "{\"event\":\"post_refresh_wake_subscription\"}"
                ))
                self.keepAlive.refreshAfterLocationToggle()
                self.keepAlive.nudgeLocationSubscription()
            }

            // 4.5s: if subscribed but still unconfirmed, reinforce fast burst + non-destructive nudge.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            self.session?.triggerFastBurst(seconds: 20.0)
            self.keepAlive.nudgeLocationSubscription()

            // 7.0s: if 0xFFFA is STILL missing, soft-reconnect the virtual iAP2 link.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            if self.snapshot.activeSentences.isEmpty {
                self.appendEvent(ProtocolEvent(
                    name: "post_refresh_soft_reconnect",
                    detail: "{\"event\":\"post_refresh_soft_reconnect\"}"
                ))
                self.session?.requestLinkReconnect(reason: "post_refresh_sub_timeout")
                self.keepAlive.nudgeLocationSubscription()
            } else {
                self.session?.triggerFastBurst(seconds: 15.0)
                self.keepAlive.nudgeLocationSubscription()
            }

            // 12.0s: if STILL unconfirmed (common on >100 km jumps or when Control Center Wi-Fi is still on),
            // unlock immediate in-place retry with a deeper 25–30s countdown right inside Settings!
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, self.snapshot.isRunning, self.isLocationRefreshGuideActive else { return }
            if self.isAccessoryLocationConfirmed { return }
            self.locationRefreshRetryCount += 1
            self.locationRefreshSawDisabled = false
            self.needsLocationServiceRefresh = true
            let nextSecs = min(30, max(self.effectiveRefreshCountdownSeconds, 25))
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 1,
                headline: L10n.tr("pip.step3.retry_longer.headline"),
                subtitle: L10n.format("pip.step3.retry_longer.subtitle", nextSecs)
            )
        }
    }

    /// Manually triggers a zero-click iAP2 soft-reconnect + fast NMEA burst without leaving Reloc.
    public func retryAutoLock() {
        guard snapshot.isRunning else { return }
        needsLocationServiceRefresh = false
        lastAutoReconnectAt = ProcessInfo.processInfo.systemUptime
        session?.triggerFastBurst(seconds: 15.0)
        if snapshot.activeSentences.isEmpty {
            keepAlive.pulseLocationSubscription()
            handleSessionAuthenticated()
        } else {
            session?.requestLinkReconnect(reason: "manual_retry_soft_reconnect")
            keepAlive.nudgeLocationSubscription()
            scheduleLockWatchdog()
        }
    }

    private func startLocationRefreshCountdown() {
        refreshCountdownTask?.cancel()
        postRefreshRecoveryTask?.cancel()
        postRefreshRecoveryTask = nil
        keepAlive.beginTransientBackgroundBridge(reason: "Reloc.LocationRefreshCountdown")
        let baseCountdown = effectiveRefreshCountdownSeconds
        let rawCountdown = locationRefreshRetryCount > 0 ? max(baseCountdown, 25) : baseCountdown
        let countdownTotal = max(5, min(30, rawCountdown))
        refreshCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: countdownTotal, through: 1, by: -1) {
                guard !Task.isCancelled, let self, self.isLocationRefreshGuideActive else { return }
                LocationRefreshPresenter.shared.updateLocationRefresh(
                    step: 2,
                    headline: L10n.tr("pip.step2.headline"),
                    subtitle: L10n.tr("pip.step2.subtitle"),
                    countdown: remaining
                )
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, let self, self.isLocationRefreshGuideActive else { return }
            RelocTheme.hapticMedium()
            LocationRefreshPresenter.shared.updateLocationRefresh(
                step: 3,
                headline: L10n.tr("pip.step3.enable.headline"),
                subtitle: L10n.tr("pip.step3.enable.subtitle"),
                countdown: 0
            )
        }
    }

    public func openLocationServicesSettings() {
        let candidates = [
            "App-Prefs:root=Privacy&path=LOCATION",
            "prefs:root=Privacy&path=LOCATION",
            UIApplication.openSettingsURLString,
        ]
        openFirstSupportedURL(candidates)
    }

    public func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func openFirstSupportedURL(_ strings: [String], index: Int = 0) {
        guard index < strings.count, let url = URL(string: strings[index]) else { return }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            if !success {
                Task { @MainActor in
                    self?.openFirstSupportedURL(strings, index: index + 1)
                }
            }
        }
    }

    // MARK: - Places Management

    public var favoriteGroups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for fav in favorites {
            if let grp = fav.group?.trimmingCharacters(in: .whitespacesAndNewlines), !grp.isEmpty, seen.insert(grp).inserted {
                result.append(grp)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func toggleFavoriteForInspected() {
        let loc = inspectedLocation
        if let idx = favorites.firstIndex(where: { abs($0.latitude - loc.latitude) < 1e-4 && abs($0.longitude - loc.longitude) < 1e-4 }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteLocation(
                    name: selectedPlaceName,
                    subtitle: selectedPlaceAddress,
                    latitude: loc.latitude,
                    longitude: loc.longitude,
                    altitude: loc.altitude
                ),
                at: 0
            )
        }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func toggleFavorite(forRecent recent: RecentLocation) {
        if let idx = favorites.firstIndex(where: { abs($0.latitude - recent.latitude) < 1e-4 && abs($0.longitude - recent.longitude) < 1e-4 }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(
                FavoriteLocation(
                    name: recent.name,
                    subtitle: recent.subtitle,
                    latitude: recent.latitude,
                    longitude: recent.longitude,
                    altitude: recent.altitude
                ),
                at: 0
            )
        }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func saveCurrentAsFavorite(name: String, group: String? = nil, note: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let loc = inspectedLocation
        favorites.insert(
            FavoriteLocation(
                name: trimmed,
                subtitle: selectedPlaceAddress,
                group: group,
                note: note,
                latitude: loc.latitude,
                longitude: loc.longitude,
                altitude: loc.altitude
            ),
            at: 0
        )
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func updateFavorite(
        id: UUID,
        name: String,
        subtitle: String?,
        group: String?,
        note: String?,
        latitude: Double,
        longitude: Double,
        altitude: Double
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              latitude.isFinite, longitude.isFinite, altitude.isFinite,
              (-90.0...90.0).contains(latitude),
              (-180.0...180.0).contains(longitude),
              let idx = favorites.firstIndex(where: { $0.id == id }) else { return }
        let cleanSubtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGroup = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        favorites[idx] = FavoriteLocation(
            id: id,
            name: trimmed,
            subtitle: (cleanSubtitle?.isEmpty == false) ? cleanSubtitle : nil,
            group: (cleanGroup?.isEmpty == false) ? cleanGroup : nil,
            note: (cleanNote?.isEmpty == false) ? cleanNote : nil,
            latitude: latitude,
            longitude: longitude,
            altitude: min(50_000.0, max(-500.0, altitude))
        )
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func renameFavorite(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[idx].name = trimmed
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteFavorite(at offsets: IndexSet) {
        favorites.remove(atOffsets: offsets)
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func deleteFavorite(id: UUID) {
        favorites.removeAll { $0.id == id }
        store.saveFavorites(favorites)
        RelocAppShortcuts.updateAppShortcutParameters()
    }

    public func recordRecent(name: String, subtitle: String?, location: TargetLocation) {
        recents.removeAll {
            abs($0.latitude - location.latitude) < 1e-4 && abs($0.longitude - location.longitude) < 1e-4
        }
        recents.insert(
            RecentLocation(
                name: name.isEmpty ? String(format: "%.5f, %.5f", location.latitude, location.longitude) : name,
                subtitle: subtitle,
                latitude: location.latitude,
                longitude: location.longitude,
                altitude: location.altitude
            ),
            at: 0
        )
        if recents.count > 30 {
            recents = Array(recents.prefix(30))
        }
        store.saveRecents(recents)
    }

    public func deleteRecent(id: UUID) {
        recents.removeAll { $0.id == id }
        store.saveRecents(recents)
    }

    public func clearRecents() {
        recents.removeAll()
        store.saveRecents([])
    }

    public func clearLogs() {
        events.removeAll()
    }

    public func exportedLogsText() -> String {
        let formatter = ISO8601DateFormatter()
        return events.map { "[\(formatter.string(from: $0.timestamp))] \($0.detail)" }.joined(separator: "\n")
    }

    // MARK: - Shortcuts (App Intents) & URL Scheme Helpers

    public var isMFiSignerReady: Bool {
        mfiSigner != nil
    }

    /// Tears down an active session cleanly without launching real-GPS recovery so a Shortcut
    /// can immediately switch from a route/joystick session to a fixed favorite or another route.
    private func stopSessionForImmediateSwitch() async {
        guard snapshot.isRunning else { return }
        // 冷卻：捷徑直接換點，離開目前模擬位置的這一刻開始計時。
        recordCooldownDeparture(from: currentLiveCoordinateSummary, to: nil)
        cancelTriggerTasks()
        if isLocationRefreshGuideActive || isRestoreRefreshGuideActive {
            isLocationRefreshGuideActive = false
            isRestoreRefreshGuideActive = false
            LocationRefreshPresenter.shared.teardown()
        }
        let activeSession = session
        session = nil
        pendingBackgroundSnapshot = nil
        pendingBackgroundTrajectoryProgress = nil
        pendingBackgroundJoystickProgress = nil
        isRouteSessionActive = false
        trajectoryProgress = nil
        resetGoToState()
        isJoystickSessionActive = false
        joystickProgress = nil
        joystickCruiseLocked = false
        activeSession?.stop()
        keepAlive.stop()
        coreLocation.setExternalFeedActive(false)
        snapshot.isRunning = false
        snapshot.activeSentences = []
        isAccessoryLocationConfirmed = false
        consecutiveLockLossCount = 0
        resetDeadReckoningTracker()
        needsLocationServiceRefresh = false
        injectionPhase = .idle
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    /// Starts fixed-pin location injection (or live-updates coordinates if fixed mode is already active).
    public func startFixedLocationFromShortcut(
        wgsLocation: TargetLocation,
        name: String?,
        subtitle: String? = nil,
        resolveAltitude: Bool = false
    ) async {
        let displayName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)
        let displaySubtitle = (subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? String(format: "%.5f, %.5f", wgsLocation.latitude, wgsLocation.longitude)

        if snapshot.isRunning && !isTrajectoryDrivenSession && !isJoystickSessionActive {
            selectedPlaceName = displayName
            selectedPlaceAddress = displaySubtitle
            pendingLocation = wgsLocation
            applyPendingLocationUpdate()
            if resolveAltitude {
                resolveElevation(for: wgsLocation)
            }
            return
        }

        if snapshot.isRunning {
            await stopSessionForImmediateSwitch()
        }

        controlMode = .fixed
        pendingLocation = nil
        targetLocation = wgsLocation
        selectedPlaceName = displayName
        selectedPlaceAddress = displaySubtitle
        if resolveAltitude {
            resolveElevation(for: wgsLocation)
        }
        pendingCameraFocus = activeMapCoordinate
        start(mode: .send)
    }

    /// Loads and starts a saved route by ID or name (used by App Intents and `reloc://route`).
    @discardableResult
    public func startSavedRouteFromShortcut(
        routeID: String? = nil,
        routeName: String? = nil,
        speedOverrideMps: Double? = nil
    ) async -> Bool {
        let match: SavedRoute? = {
            if let idStr = routeID, let uuid = UUID(uuidString: idStr),
               let found = savedRoutes.first(where: { $0.id == uuid }) {
                return found
            }
            if let name = routeName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                if let exact = savedRoutes.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    return exact
                }
                if let partial = savedRoutes.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                    return partial
                }
            }
            return nil
        }()
        guard let route = match else { return false }

        if snapshot.isRunning {
            await stopSessionForImmediateSwitch()
        }
        loadSavedRoute(route)
        if let overrideSpeed = speedOverrideMps, overrideSpeed.isFinite, overrideSpeed >= 0.3 {
            routeSpeedMps = min(35.0, overrideSpeed)
        }
        if let first = routeMapWaypointCoordinates.first {
            pendingCameraFocus = first
        }
        startRouteSession()
        return isRouteSessionActive
    }

    /// Waits briefly until iAP2 MFi authentication finishes (or session errors/stops) before
    /// launching the Location Services cache-refresh transition.
    public func waitForShortcutAuthReady(timeoutSeconds: TimeInterval = 2.5) async {
        let deadline = Date().addingTimeInterval(max(0.2, timeoutSeconds))
        while Date() < deadline {
            if !snapshot.isRunning || snapshot.lastError != nil || snapshot.authenticated {
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Handles incoming `.gpx` / `.json` backup files (from Files / AirDrop / "Open in Reloc") as well as
    /// `reloc://` URL commands:
    /// - `reloc://start?lat=...&lon=...&alt=...&name=...&gcj02=0|1&refresh=0|1`
    /// - `reloc://route?id=...&name=...&speed=...&refresh=0|1`
    /// - `reloc://favorite?id=...&name=...&refresh=0|1`
    /// - `reloc://stop?refresh=0|1`
    /// - `reloc://refresh`
    public func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            Task { @MainActor [weak self] in
                self?.importIncomingFile(from: url)
            }
            return
        }
        guard url.scheme?.lowercased() == "reloc" else { return }
        let action = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        func param(_ key: String) -> String? {
            queryItems.first(where: { $0.name.lowercased() == key })?.value
        }
        let autoRefresh = (param("refresh")?.lowercased() ?? "1") != "0"

        incomingURLTask?.cancel()
        incomingURLTask = Task { @MainActor [weak self] in
            guard let self else { return }
            switch action {
            case "stop":
                if self.snapshot.isRunning {
                    self.stopAndRestore()
                }
                if param("refresh")?.lowercased() == "1" {
                    self.launchOneTapRestoreRefresh()
                }
            case "refresh":
                if self.snapshot.isRunning {
                    self.launchOneTapLocationRefresh()
                } else {
                    self.launchOneTapRestoreRefresh()
                }
            case "start":
                guard let latStr = param("lat"), let lonStr = param("lon"),
                      let rawLat = Double(latStr), let rawLon = Double(lonStr),
                      rawLat.isFinite, rawLon.isFinite,
                      (-90.0...90.0).contains(rawLat),
                      (-180.0...180.0).contains(rawLon) else {
                    self.alertMessage = L10n.tr("intent.error.invalid_coordinate")
                    return
                }
                let isGCJ02 = (param("gcj02")?.lowercased() == "1" || param("gcj02")?.lowercased() == "true")
                let wgs: CLLocationCoordinate2D = isGCJ02
                    ? CoordinateTransform.gcj02ToWGS84(lat: rawLat, lon: rawLon)
                    : CLLocationCoordinate2D(latitude: rawLat, longitude: rawLon)
                let parsedAlt = param("alt").flatMap(Double.init).flatMap { $0.isFinite ? min(50_000.0, max(-500.0, $0)) : nil }
                let loc = TargetLocation(
                    latitude: wgs.latitude,
                    longitude: wgs.longitude,
                    altitude: parsedAlt ?? self.inspectedLocation.altitude
                )
                await self.startFixedLocationFromShortcut(
                    wgsLocation: loc,
                    name: param("name"),
                    subtitle: nil,
                    resolveAltitude: parsedAlt == nil
                )
                guard !Task.isCancelled else { return }
                if autoRefresh {
                    await self.waitForShortcutAuthReady(timeoutSeconds: 2.5)
                    guard !Task.isCancelled else { return }
                    if self.snapshot.isRunning {
                        self.launchOneTapLocationRefresh()
                    }
                }
            case "route":
                let speedOverride = param("speed").flatMap(Double.init)
                let started = await self.startSavedRouteFromShortcut(
                    routeID: param("id"),
                    routeName: param("name"),
                    speedOverrideMps: speedOverride
                )
                guard !Task.isCancelled else { return }
                if !started {
                    self.alertMessage = L10n.tr("intent.error.route_not_found")
                    return
                }
                if autoRefresh {
                    await self.waitForShortcutAuthReady(timeoutSeconds: 2.5)
                    guard !Task.isCancelled else { return }
                    if self.snapshot.isRunning {
                        self.launchOneTapLocationRefresh()
                    }
                }
            case "favorite":
                let idParam = param("id")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nameParam = param("name")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasExplicitFilter = (idParam?.isEmpty == false) || (nameParam?.isEmpty == false)
                let fav: FavoriteLocation? = {
                    if let idStr = idParam, !idStr.isEmpty {
                        if let uuid = UUID(uuidString: idStr) {
                            return self.favorites.first(where: { $0.id == uuid })
                        }
                        return nil
                    }
                    if let name = nameParam, !name.isEmpty {
                        if let exact = self.favorites.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                            return exact
                        }
                        return self.favorites.first(where: { $0.name.localizedCaseInsensitiveContains(name) })
                    }
                    return self.favorites.first
                }()
                if let fav {
                    await self.startFixedLocationFromShortcut(
                        wgsLocation: TargetLocation(latitude: fav.latitude, longitude: fav.longitude, altitude: fav.altitude),
                        name: fav.name,
                        subtitle: fav.subtitle
                    )
                    guard !Task.isCancelled else { return }
                    if autoRefresh {
                        await self.waitForShortcutAuthReady(timeoutSeconds: 2.5)
                        guard !Task.isCancelled else { return }
                        if self.snapshot.isRunning {
                            self.launchOneTapLocationRefresh()
                        }
                    }
                } else if hasExplicitFilter {
                    self.alertMessage = L10n.tr("places.search.empty")
                }
            default:
                break
            }
        }
    }
}
