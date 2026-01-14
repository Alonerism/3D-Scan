/*
 HumanDetectionManager.swift
 RoomPlanSimple

 Abstract:
 Vision framework-based human detection using Apple's recommended approach:
 - Detect on keyframes using VNDetectHumanRectanglesRequest
 - Track between frames using VNTrackObjectRequest
 - Proper coordinate conversion respecting aspectFill + orientation
 
 Based on Apple samples:
 - "Tracking the User's Face in Real Time"
 - "Tracking Multiple Objects or Rectangles in Video"

 Defense/Security Demo - Proof of Concept
*/

import Foundation
import Vision
import CoreImage
import simd
import ARKit

// MARK: - Vision Human Detection Provider

/// Apple Vision framework implementation of human detection
/// Uses keyframe detection + inter-frame tracking (Apple's recommended pattern)
final class VisionHumanDetectionProvider: HumanDetectionProvider {

    // MARK: - Properties

    let providerName = "Apple Vision Framework"
    private(set) var isActive: Bool = false
    weak var delegate: HumanDetectionDelegate?

    private var configuration: HumanDetectionConfiguration
    private let processingQueue = DispatchQueue(label: "com.sentinel.humandetection", qos: .userInteractive)

    // View size for coordinate conversion
    private var viewSize: CGSize = CGSize(width: 390, height: 844) // Default iPhone size
    private var imageSize: CGSize = .zero
    
    // Frame counter for keyframe detection
    private var frameCounter: Int = 0
    private var isKeyframe: Bool { frameCounter % configuration.keyframeInterval == 0 }
    
    // Sequence handler for tracking continuity
    private var sequenceHandler = VNSequenceRequestHandler()

    // Vision requests
    private lazy var humanRectanglesRequest: VNDetectHumanRectanglesRequest = {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        return request
    }()
    
    private lazy var bodyPoseRequest: VNDetectHumanBodyPoseRequest = {
        return VNDetectHumanBodyPoseRequest()
    }()

    // Active tracking requests (one per tracked human)
    private var trackingRequests: [String: VNTrackObjectRequest] = [:]
    
    // Tracked human state with smoothing
    private var trackedHumans: [String: TrackedHumanState] = [:]
    private let trackingLock = NSLock()

    // MARK: - Tracked Human State

    private struct TrackedHumanState {
        var trackingID: String
        var lastSeen: Date
        var lastObservation: VNDetectedObjectObservation?
        
        // Raw normalized bounding box from Vision
        var rawNormalizedBox: CGRect
        
        // Smoothed normalized bounding box
        var smoothedNormalizedBox: CGRect
        
        // Screen-space bounding box (converted)
        var screenBox: CGRect
        
        // Smoothed screen box
        var smoothedScreenBox: CGRect
        
        // Position history for motion detection
        var centerHistory: [CGPoint] = []
        
        // Distance estimation
        var rawDistance: Float?
        var smoothedDistance: Float?
        
        // Motion state
        var currentState: HumanMotionState
        var confidence: Float

        /// Calculate motion from center point movement
        var motionMagnitude: Float {
            guard centerHistory.count >= 2 else { return 0 }
            let recent = Array(centerHistory.suffix(5))
            guard let first = recent.first, let last = recent.last else { return 0 }
            let dx = Float(last.x - first.x)
            let dy = Float(last.y - first.y)
            return sqrt(dx * dx + dy * dy)
        }
    }

    // MARK: - Initialization

    init(configuration: HumanDetectionConfiguration = .default) {
        self.configuration = configuration
    }

    // MARK: - HumanDetectionProvider Protocol
    
    func setViewSize(_ size: CGSize) {
        viewSize = size
        print("📐 View size set to: \(size)")
    }

    func startDetection() {
        isActive = true
        frameCounter = 0
        trackingLock.lock()
        trackedHumans.removeAll()
        trackingRequests.removeAll()
        trackingLock.unlock()
        sequenceHandler = VNSequenceRequestHandler()
        print("🟢 Human Detection Started [\(providerName)]")
    }

    func stopDetection() {
        isActive = false
        trackingLock.lock()
        trackedHumans.removeAll()
        trackingRequests.removeAll()
        trackingLock.unlock()
        print("🔴 Human Detection Stopped")
    }

    func processFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        guard isActive else { return }
        
        // Store image size for coordinate conversion
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        imageSize = CGSize(width: width, height: height)

        frameCounter += 1

        processingQueue.async { [weak self] in
            guard let self = self else { return }
            
            if self.isKeyframe || self.trackingRequests.isEmpty {
                // Keyframe: run full detection
                self.performDetection(
                    pixelBuffer: pixelBuffer,
                    timestamp: timestamp,
                    cameraTransform: cameraTransform
                )
            } else {
                // Inter-frame: run tracking only
                self.performTracking(
                    pixelBuffer: pixelBuffer,
                    timestamp: timestamp,
                    cameraTransform: cameraTransform
                )
            }
        }
    }

    // MARK: - Keyframe Detection

    private func performDetection(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: .up,
            options: [:]
        )

        var requests: [VNRequest] = [humanRectanglesRequest]
        if configuration.useBodyPoseDetection {
            requests.append(bodyPoseRequest)
        }

        do {
            try handler.perform(requests)

            var detectedObservations: [(VNDetectedObjectObservation, Float?)] = []
            
            // Get human rectangles
            if let results = humanRectanglesRequest.results {
                for observation in results {
                    if observation.confidence >= VNConfidence(configuration.confidenceThreshold) {
                        // Estimate distance from bounding box size (larger = closer)
                        let distance = estimateDistance(from: observation.boundingBox)
                        detectedObservations.append((observation, distance))
                    }
                }
            }
            
            // Debug output
            if !detectedObservations.isEmpty {
                print("🎯 KEYFRAME: Detected \(detectedObservations.count) humans")
            }

            // Update tracking with new detections
            updateTrackingFromDetections(
                detectedObservations,
                timestamp: timestamp,
                cameraTransform: cameraTransform
            )

        } catch {
            Task { @MainActor in
                self.delegate?.humanDetectionDidFail(error: HumanDetectionError.processingFailed(underlying: error))
            }
        }
    }

    // MARK: - Inter-frame Tracking

    private func performTracking(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        trackingLock.lock()
        let currentRequests = Array(trackingRequests.values)
        trackingLock.unlock()
        
        guard !currentRequests.isEmpty else { return }

        do {
            try sequenceHandler.perform(currentRequests, on: pixelBuffer, orientation: .up)

            var updatedHumans: [String: VNDetectedObjectObservation] = [:]
            
            trackingLock.lock()
            for (trackID, request) in trackingRequests {
                if let results = request.results, let observation = results.first {
                    if observation.confidence > 0.3 {
                        updatedHumans[trackID] = observation as? VNDetectedObjectObservation
                        // Update tracking request for next frame
                        trackingRequests[trackID] = VNTrackObjectRequest(detectedObjectObservation: observation as! VNDetectedObjectObservation)
                    }
                }
            }
            trackingLock.unlock()

            // Update tracked humans with new observations
            updateTrackingFromTracker(
                updatedHumans,
                timestamp: timestamp,
                cameraTransform: cameraTransform
            )

        } catch {
            // Tracking failed - next keyframe will re-detect
            print("⚠️ Tracking failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Tracking Management

    private func updateTrackingFromDetections(
        _ observations: [(VNDetectedObjectObservation, Float?)],
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        trackingLock.lock()
        defer { trackingLock.unlock() }

        let now = Date()
        var matchedIDs: Set<String> = []

        for (observation, distance) in observations {
            let normalizedBox = observation.boundingBox
            let trackID = findOrCreateTrack(for: normalizedBox, at: now)
            matchedIDs.insert(trackID)

            // Convert to screen coordinates
            let screenBox = VisionCoordinateConverter.convertToScreen(
                normalizedRect: normalizedBox,
                viewSize: viewSize,
                imageSize: imageSize
            )

            if var track = trackedHumans[trackID] {
                // Update existing track with smoothing
                track.lastSeen = now
                track.lastObservation = observation
                track.rawNormalizedBox = normalizedBox
                track.confidence = Float(observation.confidence)
                track.rawDistance = distance
                
                // Smooth normalized box
                track.smoothedNormalizedBox = VisionCoordinateConverter.smoothRect(
                    current: normalizedBox,
                    previous: track.smoothedNormalizedBox,
                    factor: configuration.boundingBoxSmoothingFactor
                )
                
                // Convert smoothed normalized to screen
                track.screenBox = screenBox
                track.smoothedScreenBox = VisionCoordinateConverter.convertToScreen(
                    normalizedRect: track.smoothedNormalizedBox,
                    viewSize: viewSize,
                    imageSize: imageSize
                )
                
                // Smooth distance
                if let rawDist = distance, let prevDist = track.smoothedDistance {
                    track.smoothedDistance = VisionCoordinateConverter.smoothValue(
                        current: rawDist,
                        previous: prevDist,
                        factor: configuration.distanceSmoothingFactor
                    )
                } else {
                    track.smoothedDistance = distance
                }

                // Update center history for motion detection
                let center = CGPoint(
                    x: track.smoothedNormalizedBox.midX,
                    y: track.smoothedNormalizedBox.midY
                )
                track.centerHistory.append(center)
                if track.centerHistory.count > configuration.historyFrameCount {
                    track.centerHistory.removeFirst()
                }

                // Classify motion
                let previousState = track.currentState
                track.currentState = classifyMotion(track: track)
                
                trackedHumans[trackID] = track

                // Create new tracking request
                trackingRequests[trackID] = VNTrackObjectRequest(detectedObjectObservation: observation)

                // Notify state change
                if previousState != track.currentState {
                    let human = buildDetectedHuman(from: track)
                    Task { @MainActor in
                        self.delegate?.humanStateDidChange(human: human, previousState: previousState)
                    }
                }
            } else {
                // Create new track
                let newTrack = TrackedHumanState(
                    trackingID: trackID,
                    lastSeen: now,
                    lastObservation: observation,
                    rawNormalizedBox: normalizedBox,
                    smoothedNormalizedBox: normalizedBox,
                    screenBox: screenBox,
                    smoothedScreenBox: screenBox,
                    centerHistory: [CGPoint(x: normalizedBox.midX, y: normalizedBox.midY)],
                    rawDistance: distance,
                    smoothedDistance: distance,
                    currentState: .stationary,
                    confidence: Float(observation.confidence)
                )
                trackedHumans[trackID] = newTrack
                trackingRequests[trackID] = VNTrackObjectRequest(detectedObjectObservation: observation)
            }
        }

        // Remove stale tracks
        let staleThreshold: TimeInterval = 1.0
        let staleIDs = trackedHumans.filter { now.timeIntervalSince($0.value.lastSeen) >= staleThreshold }.keys
        for id in staleIDs {
            trackedHumans.removeValue(forKey: id)
            trackingRequests.removeValue(forKey: id)
        }

        // Notify delegate
        let humans = trackedHumans.values.map { buildDetectedHuman(from: $0) }
        Task { @MainActor in
            self.delegate?.humanDetectionDidUpdate(humans: humans)
        }
    }

    private func updateTrackingFromTracker(
        _ observations: [String: VNDetectedObjectObservation],
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        trackingLock.lock()
        defer { trackingLock.unlock() }

        let now = Date()

        for (trackID, observation) in observations {
            guard var track = trackedHumans[trackID] else { continue }

            let normalizedBox = observation.boundingBox
            let screenBox = VisionCoordinateConverter.convertToScreen(
                normalizedRect: normalizedBox,
                viewSize: viewSize,
                imageSize: imageSize
            )

            track.lastSeen = now
            track.lastObservation = observation
            track.rawNormalizedBox = normalizedBox
            track.confidence = Float(observation.confidence)
            
            // Re-estimate distance
            track.rawDistance = estimateDistance(from: normalizedBox)
            
            // Smooth normalized box
            track.smoothedNormalizedBox = VisionCoordinateConverter.smoothRect(
                current: normalizedBox,
                previous: track.smoothedNormalizedBox,
                factor: configuration.boundingBoxSmoothingFactor
            )
            
            // Convert smoothed to screen
            track.screenBox = screenBox
            track.smoothedScreenBox = VisionCoordinateConverter.convertToScreen(
                normalizedRect: track.smoothedNormalizedBox,
                viewSize: viewSize,
                imageSize: imageSize
            )
            
            // Smooth distance
            if let rawDist = track.rawDistance, let prevDist = track.smoothedDistance {
                track.smoothedDistance = VisionCoordinateConverter.smoothValue(
                    current: rawDist,
                    previous: prevDist,
                    factor: configuration.distanceSmoothingFactor
                )
            }

            // Update center history
            let center = CGPoint(
                x: track.smoothedNormalizedBox.midX,
                y: track.smoothedNormalizedBox.midY
            )
            track.centerHistory.append(center)
            if track.centerHistory.count > configuration.historyFrameCount {
                track.centerHistory.removeFirst()
            }

            // Classify motion
            let previousState = track.currentState
            track.currentState = classifyMotion(track: track)

            trackedHumans[trackID] = track

            if previousState != track.currentState {
                let human = buildDetectedHuman(from: track)
                Task { @MainActor in
                    self.delegate?.humanStateDidChange(human: human, previousState: previousState)
                }
            }
        }

        // Remove stale tracks
        let staleThreshold: TimeInterval = 1.0
        let staleIDs = trackedHumans.filter { now.timeIntervalSince($0.value.lastSeen) >= staleThreshold }.keys
        for id in staleIDs {
            trackedHumans.removeValue(forKey: id)
            trackingRequests.removeValue(forKey: id)
        }

        // Notify delegate
        let humans = trackedHumans.values.map { buildDetectedHuman(from: $0) }
        Task { @MainActor in
            self.delegate?.humanDetectionDidUpdate(humans: humans)
        }
    }

    // MARK: - Track Matching

    private func findOrCreateTrack(for box: CGRect, at time: Date) -> String {
        // Match by IoU
        var bestMatch: (id: String, iou: Float)? = nil

        for (trackID, track) in trackedHumans {
            let iou = calculateIoU(box, track.smoothedNormalizedBox)
            if iou > 0.3, bestMatch == nil || iou > bestMatch!.iou {
                bestMatch = (trackID, iou)
            }
        }

        if let match = bestMatch {
            return match.id
        }

        // Create new track ID
        return "human_\(UUID().uuidString.prefix(8))"
    }

    private func calculateIoU(_ rect1: CGRect, _ rect2: CGRect) -> Float {
        let intersection = rect1.intersection(rect2)
        guard !intersection.isNull else { return 0 }
        let intersectionArea = intersection.width * intersection.height
        let unionArea = rect1.width * rect1.height + rect2.width * rect2.height - intersectionArea
        return Float(intersectionArea / unionArea)
    }

    // MARK: - Motion Classification

    private func classifyMotion(track: TrackedHumanState) -> HumanMotionState {
        return track.motionMagnitude > configuration.motionThreshold ? .moving : .stationary
    }

    // MARK: - Distance Estimation

    private func estimateDistance(from boundingBox: CGRect) -> Float {
        // Simple heuristic: larger bounding box = closer
        // Assuming average human height fills ~0.6 of frame at 2m distance
        let boxHeight = Float(boundingBox.height)
        guard boxHeight > 0.05 else { return 10.0 } // Too small, assume far
        
        // Rough calibration: height of 0.6 = 2m, height of 0.3 = 4m, etc.
        let estimatedDistance = 1.2 / boxHeight
        return min(max(estimatedDistance, 0.5), 10.0) // Clamp to 0.5m - 10m
    }

    // MARK: - Build Output

    private func buildDetectedHuman(from track: TrackedHumanState) -> DetectedHuman {
        return DetectedHuman(
            timestamp: track.lastSeen,
            worldPosition: nil, // Would need ARKit depth for accurate 3D
            normalizedBoundingBox: track.rawNormalizedBox,
            screenBoundingBox: track.screenBox,
            smoothedScreenBoundingBox: track.smoothedScreenBox,
            motionState: track.currentState,
            confidence: track.confidence,
            trackingID: track.trackingID,
            distanceMeters: track.rawDistance,
            smoothedDistanceMeters: track.smoothedDistance
        )
    }
}

// MARK: - Human Detection Manager

/// Main manager class that coordinates detection providers and AR integration
@MainActor
final class HumanDetectionManager: NSObject, ObservableObject {

    // MARK: - Published Properties

    @Published var isEnabled: Bool = false
    @Published var isProcessing: Bool = false
    @Published var detectedHumans: [DetectedHuman] = []
    @Published var humanCount: Int = 0
    @Published var showDebugOverlay: Bool = false

    // MARK: - Properties

    private var provider: HumanDetectionProvider
    private var configuration: HumanDetectionConfiguration

    /// Callback for AR indicator updates
    var onHumansUpdated: (([DetectedHuman]) -> Void)?

    // MARK: - Initialization

    init(
        configuration: HumanDetectionConfiguration = .default,
        provider: HumanDetectionProvider? = nil
    ) {
        self.configuration = configuration
        self.provider = provider ?? VisionHumanDetectionProvider(configuration: configuration)
        super.init()
        self.provider.delegate = self
    }

    // MARK: - Public API

    /// Set the view size for coordinate conversion
    func setViewSize(_ size: CGSize) {
        provider.setViewSize(size)
    }

    /// Start human detection
    func startDetection() {
        guard !isEnabled else { return }
        isEnabled = true
        isProcessing = true
        provider.startDetection()
        print("👁️ Human Detection Manager: Started")
    }

    /// Stop human detection
    func stopDetection() {
        isEnabled = false
        isProcessing = false
        provider.stopDetection()
        detectedHumans.removeAll()
        humanCount = 0
        print("👁️ Human Detection Manager: Stopped")
    }

    /// Process a camera frame from ARSession
    func processARFrame(_ frame: ARFrame) {
        guard isEnabled else { return }

        provider.processFrame(
            pixelBuffer: frame.capturedImage,
            timestamp: frame.timestamp,
            cameraTransform: frame.camera.transform
        )
    }

    /// Toggle detection on/off
    func toggle() {
        if isEnabled {
            stopDetection()
        } else {
            startDetection()
        }
    }
    
    /// Toggle debug overlay
    func toggleDebugOverlay() {
        showDebugOverlay.toggle()
    }

    /// Swap detection provider (for future thermal/IR support)
    func setProvider(_ newProvider: HumanDetectionProvider) {
        let wasEnabled = isEnabled
        if wasEnabled {
            stopDetection()
        }
        provider = newProvider
        provider.delegate = self
        if wasEnabled {
            startDetection()
        }
    }

    // MARK: - Statistics

    var summary: String {
        guard isEnabled else { return "Detection: OFF" }
        let movingCount = detectedHumans.filter { $0.motionState == .moving }.count
        let stationaryCount = detectedHumans.filter { $0.motionState == .stationary }.count
        return "Detected: \(humanCount) | 🔴 \(movingCount) moving | 🟢 \(stationaryCount) stationary"
    }
}

// MARK: - HumanDetectionDelegate

extension HumanDetectionManager: HumanDetectionDelegate {

    nonisolated func humanDetectionDidUpdate(humans: [DetectedHuman]) {
        Task { @MainActor in
            self.detectedHumans = humans
            self.humanCount = humans.count
            self.onHumansUpdated?(humans)
        }
    }

    nonisolated func humanDetectionDidFail(error: Error) {
        Task { @MainActor in
            print("⚠️ Human Detection Error: \(error.localizedDescription)")
        }
    }

    nonisolated func humanStateDidChange(human: DetectedHuman, previousState: HumanMotionState) {
        Task { @MainActor in
            print("👤 State Change: \(human.trackingID) → \(human.motionState.rawValue)")
        }
    }
}
