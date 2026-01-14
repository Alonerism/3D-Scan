/*
See LICENSE folder for this sample's licensing information.

Abstract:
Manages WiFi signal quality sampling during room scanning.

IMPORTANT: Apple restricts WiFi access on personal developer accounts.
- We can ONLY access the currently connected network
- Real RSSI requires private APIs or enterprise entitlements
- We use network latency as a proxy for signal quality (legitimate approach)

This implementation:
1. Reads connected network info (SSID/BSSID) via NEHotspotNetwork
2. Measures network latency via ping to estimate signal quality
3. Attaches samples to 3D positions from RoomPlan
4. Stores samples for later replay/visualization
*/

import Foundation
import CoreLocation
import NetworkExtension
import SystemConfiguration.CaptiveNetwork
import Network

// MARK: - WiFi Sample Model

/// Represents a single WiFi signal measurement at a specific location
struct WiFiSample: Codable, Sendable {
    let id: UUID
    let timestamp: Date
    let ssid: String?
    let bssid: String?
    let signalQuality: SignalQuality
    let latencyMs: Double?  // Network latency in milliseconds (our measurable proxy)
    let position: Position

    struct Position: Codable, Sendable {
        let x: Float
        let y: Float
        let z: Float
    }

    /// Signal quality derived from latency measurement
    /// This is what we CAN actually measure without private APIs
    enum SignalQuality: String, Codable, CaseIterable {
        case excellent  // < 20ms latency
        case good       // 20-50ms
        case fair       // 50-100ms
        case poor       // > 100ms or unreachable

        var color: String {
            switch self {
            case .excellent: return "green"
            case .good: return "yellow"
            case .fair: return "orange"
            case .poor: return "red"
            }
        }

        /// Estimated RSSI for visualization (not real data!)
        var estimatedRSSI: Int {
            switch self {
            case .excellent: return -45
            case .good: return -55
            case .fair: return -70
            case .poor: return -85
            }
        }

        static func from(latencyMs: Double?) -> SignalQuality {
            guard let latency = latencyMs else { return .poor }
            switch latency {
            case ..<20: return .excellent
            case 20..<50: return .good
            case 50..<100: return .fair
            default: return .poor
            }
        }
    }

    // Legacy compatibility: expose rssi as estimated value
    var rssi: Int { signalQuality.estimatedRSSI }
}

// MARK: - WiFi Signal Manager

/// Manages WiFi signal quality sampling during room scanning
/// Uses network latency as a proxy for signal strength (Apple-approved approach)
@MainActor
final class WiFiSignalManager: NSObject, ObservableObject {

    // MARK: - Published Properties

    @Published var isEnabled: Bool = false
    @Published var isAuthorized: Bool = false
    @Published var currentQuality: WiFiSample.SignalQuality?
    @Published var currentSSID: String?
    @Published var currentLatencyMs: Double?
    @Published var sampleCount: Int = 0

    // MARK: - Private Properties

    private var samples: [WiFiSample] = []
    private var locationManager: CLLocationManager?
    private var samplingTimer: Timer?
    private var currentPosition: SIMD3<Float> = .zero
    private var pendingEnable: Bool = false

    // Network monitoring
    private var networkMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.roomplan.wifi.monitor")

    // Latency measurement
    private var latencyMeasurer: LatencyMeasurer?

    private let samplingInterval: TimeInterval = 2.0  // Sample every 2 seconds

    // MARK: - Initialization

    override init() {
        super.init()
        setupLocationManager()
        setupNetworkMonitor()
        latencyMeasurer = LatencyMeasurer()
    }

    deinit {
        networkMonitor?.cancel()
    }

    // MARK: - Public API

    /// Request location permission (required for WiFi network info)
    func requestPermission() {
        pendingEnable = true
        locationManager?.requestWhenInUseAuthorization()
    }

    /// Start sampling WiFi signal quality
    func startSampling() {
        guard isEnabled && isAuthorized else { return }

        samples.removeAll()
        sampleCount = 0

        // Start periodic sampling
        samplingTimer = Timer.scheduledTimer(withTimeInterval: samplingInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.takeSample()
            }
        }

        // Take first sample immediately
        takeSample()
    }

    /// Stop sampling
    func stopSampling() {
        samplingTimer?.invalidate()
        samplingTimer = nil
    }

    /// Update the current device position (called from RoomCaptureSession)
    func updatePosition(_ position: SIMD3<Float>) {
        currentPosition = position
    }

    /// Get all collected samples
    var collectedSamples: [WiFiSample] {
        samples
    }

    /// Clear all samples
    func clearSamples() {
        samples.removeAll()
        sampleCount = 0
        currentQuality = nil
        currentSSID = nil
        currentLatencyMs = nil
    }

    /// Check if WiFi tracking is available
    var isAvailable: Bool {
        CLLocationManager.locationServicesEnabled()
    }

    // For legacy compatibility
    var currentRSSI: Int? {
        currentQuality?.estimatedRSSI
    }

    // MARK: - Private Setup

    private func setupLocationManager() {
        locationManager = CLLocationManager()
        locationManager?.delegate = self
        updateAuthorizationStatus()
    }

    private func setupNetworkMonitor() {
        networkMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
        networkMonitor?.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                if path.status == .satisfied {
                    self?.fetchCurrentWiFiInfo()
                }
            }
        }
        networkMonitor?.start(queue: monitorQueue)
    }

    private func updateAuthorizationStatus() {
        guard let manager = locationManager else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            isAuthorized = true
        default:
            isAuthorized = false
        }
    }

    // MARK: - Sampling

    private func takeSample() {
        // Measure latency first (this is our actual signal quality proxy)
        latencyMeasurer?.measureLatency { [weak self] latencyMs in
            Task { @MainActor in
                guard let self = self else { return }

                self.currentLatencyMs = latencyMs
                let quality = WiFiSample.SignalQuality.from(latencyMs: latencyMs)
                self.currentQuality = quality

                // Create sample with current position
                let sample = WiFiSample(
                    id: UUID(),
                    timestamp: Date(),
                    ssid: self.currentSSID,
                    bssid: nil,  // Not reliably available
                    signalQuality: quality,
                    latencyMs: latencyMs,
                    position: WiFiSample.Position(
                        x: self.currentPosition.x,
                        y: self.currentPosition.y,
                        z: self.currentPosition.z
                    )
                )
                self.samples.append(sample)
                self.sampleCount = self.samples.count

                #if DEBUG
                print("📶 WiFi Sample: \(quality.rawValue) (\(latencyMs ?? -1)ms) at (\(self.currentPosition.x), \(self.currentPosition.y), \(self.currentPosition.z))")
                #endif
            }
        }
    }

    private func fetchCurrentWiFiInfo() {
        // Method 1: NEHotspotNetwork (iOS 14+) - this is what Apple allows
        if #available(iOS 14.0, *) {
            NEHotspotNetwork.fetchCurrent { [weak self] network in
                Task { @MainActor in
                    self?.currentSSID = network?.ssid
                }
            }
        } else {
            // Fallback for older iOS
            fetchWiFiInfoLegacy()
        }
    }

    private func fetchWiFiInfoLegacy() {
        if let interfaces = CNCopySupportedInterfaces() as? [String] {
            for interface in interfaces {
                if let networkInfo = CNCopyCurrentNetworkInfo(interface as CFString) as? [String: Any] {
                    currentSSID = networkInfo[kCNNetworkInfoKeySSID as String] as? String
                    break
                }
            }
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension WiFiSignalManager: CLLocationManagerDelegate {

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let wasAuthorized = self.isAuthorized
            self.updateAuthorizationStatus()

            if !wasAuthorized && self.isAuthorized && self.pendingEnable {
                self.pendingEnable = false
                self.isEnabled = true
                NotificationCenter.default.post(name: .wifiTrackingDidEnable, object: nil)
                // Fetch network info now that we have permission
                self.fetchCurrentWiFiInfo()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        Task { @MainActor in
            let wasAuthorized = self.isAuthorized
            self.updateAuthorizationStatus()

            if !wasAuthorized && self.isAuthorized && self.pendingEnable {
                self.pendingEnable = false
                self.isEnabled = true
                NotificationCenter.default.post(name: .wifiTrackingDidEnable, object: nil)
                self.fetchCurrentWiFiInfo()
            }
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let wifiTrackingDidEnable = Notification.Name("wifiTrackingDidEnable")
}

// MARK: - Latency Measurer

/// Measures network latency as a proxy for WiFi signal quality
/// This is a legitimate way to estimate signal quality without private APIs
private final class LatencyMeasurer: @unchecked Sendable {

    // Use reliable endpoints for latency measurement
    private let testEndpoints = [
        "https://www.apple.com",
        "https://www.google.com",
        "https://1.1.1.1"
    ]

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5.0
        config.timeoutIntervalForResource = 5.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    /// Measure network latency in milliseconds
    /// - Parameter completion: Callback with latency in ms, or nil if unreachable
    func measureLatency(completion: @escaping (Double?) -> Void) {
        guard let endpoint = testEndpoints.randomElement(),
              let url = URL(string: endpoint) else {
            completion(nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"  // Minimal data transfer
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        let startTime = CFAbsoluteTimeGetCurrent()

        let task = session.dataTask(with: request) { _, response, error in
            if error != nil {
                completion(nil)
                return
            }

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...399).contains(httpResponse.statusCode) else {
                completion(nil)
                return
            }

            let endTime = CFAbsoluteTimeGetCurrent()
            let latencyMs = (endTime - startTime) * 1000.0
            completion(latencyMs)
        }
        task.resume()
    }
}

// MARK: - WiFi Sample Statistics (Legacy Compatibility)

extension Array where Element == WiFiSample {

    var averageRSSI: Int? {
        guard !isEmpty else { return nil }
        let sum = reduce(0) { $0 + $1.rssi }
        return sum / count
    }

    var minRSSI: Int? {
        self.min(by: { $0.rssi < $1.rssi })?.rssi
    }

    var maxRSSI: Int? {
        self.max(by: { $0.rssi < $1.rssi })?.rssi
    }

    var qualityDistribution: [WiFiSample.SignalQuality: Int] {
        var distribution: [WiFiSample.SignalQuality: Int] = [:]
        for sample in self {
            distribution[sample.signalQuality, default: 0] += 1
        }
        return distribution
    }

    var summary: String {
        guard !isEmpty else { return "No WiFi data" }

        let dist = qualityDistribution
        var parts: [String] = ["\(count) samples"]

        if let excellent = dist[.excellent], excellent > 0 { parts.append("🟢\(excellent)") }
        if let good = dist[.good], good > 0 { parts.append("🟡\(good)") }
        if let fair = dist[.fair], fair > 0 { parts.append("🟠\(fair)") }
        if let poor = dist[.poor], poor > 0 { parts.append("🔴\(poor)") }

        return parts.joined(separator: " ")
    }
}
