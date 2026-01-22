/*
 HumanDetectionManager.swift
 RoomPlanSimple

 Abstract:
 Main manager for human detection using YOLOv8 + ByteTrack.
 Coordinates the detection provider and publishes results to the UI.

 Defense/Security Demo - Proof of Concept
*/

import Foundation
import Vision
import CoreImage
import simd
import ARKit

// MARK: - Human Detection Manager

/// Main manager class that coordinates YOLOv8 detection and ByteTrack tracking
@MainActor
final class HumanDetectionManager: NSObject, ObservableObject {

    // MARK: - Published Properties

    @Published var isEnabled: Bool = false
    @Published var isProcessing: Bool = false
    @Published var detectedHumans: [DetectedHuman] = []
    @Published var humanCount: Int = 0
    @Published var showDebugOverlay: Bool = false
    @Published var showPoseSkeleton: Bool = false  // Off by default for cleaner tactical view

    // MARK: - Properties

    private var provider: HumanDetectionProvider
    private var configuration: HumanDetectionConfiguration

    /// Callback for UI updates
    var onHumansUpdated: (([DetectedHuman]) -> Void)?

    // MARK: - Initialization

    init(
        configuration: HumanDetectionConfiguration = .default,
        provider: HumanDetectionProvider? = nil
    ) {
        self.configuration = configuration
        
        // Use YOLOv8 provider by default
        if configuration.useYOLOv8 {
            let yoloConfig = YOLOv8DetectionProvider.YOLOConfig(
                confidenceThreshold: configuration.confidenceThreshold,
                iouThreshold: configuration.iouThreshold,
                usePoseModel: configuration.usePoseEstimation
            )
            self.provider = provider ?? YOLOv8DetectionProvider(
                config: yoloConfig,
                detectionConfig: configuration
            )
        } else {
            self.provider = provider ?? YOLOv8DetectionProvider(detectionConfig: configuration)
        }
        
        super.init()
        self.provider.delegate = self
    }

    // MARK: - Public API

    /// Set view size for coordinate conversion
    func setViewSize(_ size: CGSize) {
        provider.setViewSize(size)
    }

    /// Start detection
    func startDetection() {
        guard !isEnabled else { return }
        isEnabled = true
        isProcessing = true
        provider.startDetection()
        
        // Log which detection method is being used
        if let yoloProvider = provider as? YOLOv8DetectionProvider {
            print("👁️ Human Detection Manager: Started")
            print("👁️ Detection Method: \(yoloProvider.activeDetectionMethod)")
        } else {
            print("👁️ Human Detection Manager: Started (Custom Provider: \(provider.providerName))")
        }
    }
    
    /// Get the currently active detection method name
    var activeDetectionMethod: String {
        if let yoloProvider = provider as? YOLOv8DetectionProvider {
            return yoloProvider.activeDetectionMethod
        }
        return provider.providerName
    }

    /// Stop detection
    func stopDetection() {
        isEnabled = false
        isProcessing = false
        provider.stopDetection()
        detectedHumans.removeAll()
        humanCount = 0
        print("👁️ Human Detection Manager: Stopped")
    }

    /// Process AR frame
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
    
    /// Toggle pose skeleton display
    func togglePoseSkeleton() {
        showPoseSkeleton.toggle()
        
        // Keep the provider aligned with the UI toggle: only load/run the pose model when pose UI is enabled.
        if let yoloProvider = provider as? YOLOv8DetectionProvider {
            yoloProvider.setUsePoseModel(showPoseSkeleton)
        }
    }

    /// Swap detection provider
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
        
        // Tactical summary
        let criticalCount = detectedHumans.filter { $0.threatLevel == .critical }.count
        let highCount = detectedHumans.filter { $0.threatLevel == .high }.count
        let weaponCount = detectedHumans.filter { $0.weaponPosture == .possibleRifle }.count
        let standingCount = detectedHumans.filter { $0.tacticalPosture == .standing }.count
        
        let methodEmoji = activeDetectionMethod.contains("YOLO") ? "🤖" : "👁️"
        var parts = ["\(methodEmoji) \(humanCount) targets"]
        
        if criticalCount > 0 { parts.append("🔴\(criticalCount)") }
        if highCount > 0 { parts.append("🟠\(highCount)") }
        if weaponCount > 0 { parts.append("⚠️🔫\(weaponCount)") }
        if standingCount > 0 { parts.append("🧍\(standingCount)") }
        
        return parts.joined(separator: " ")
    }
    
    /// Get humans with raised hands (for gesture detection)
    var humansWithRaisedHands: [DetectedHuman] {
        return detectedHumans.filter { $0.hasRaisedHands }
    }
    
    /// Get humans that appear to be sitting
    var sittingHumans: [DetectedHuman] {
        return detectedHumans.filter { $0.isSitting }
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
