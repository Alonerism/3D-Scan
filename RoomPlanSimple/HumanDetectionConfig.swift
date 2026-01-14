/*
 HumanDetectionConfig.swift
 RoomPlanSimple

 Abstract:
 Protocols and configuration for human detection pipeline.
 Designed for easy swapping between Vision, thermal, IR, or external sensors.

 Defense/Security Demo - Proof of Concept
*/

import Foundation
import simd
import CoreGraphics
import CoreVideo
import UIKit

// MARK: - Human State Classification

/// Classification of detected human's motion state
/// Simple heuristic: stationary/sitting = green, moving = red
enum HumanMotionState: String, Codable {
    case stationary = "STATIONARY"  // Green indicator - low threat
    case moving = "MOVING"          // Red indicator - active tracking

    var displayColor: String {
        switch self {
        case .stationary: return "green"
        case .moving: return "red"
        }
    }

    var threatLevel: String {
        switch self {
        case .stationary: return "LOW"
        case .moving: return "ACTIVE"
        }
    }
}

// MARK: - Detected Human Model

/// Represents a detected human with position, state, and confidence
struct DetectedHuman: Identifiable, Sendable {
    let id: UUID
    let timestamp: Date

    /// 3D world position (if depth available), otherwise screen-space
    var worldPosition: SIMD3<Float>?

    /// 2D bounding box in normalized Vision coordinates (0-1, origin bottom-left)
    var normalizedBoundingBox: CGRect
    
    /// 2D bounding box converted to screen coordinates (for rendering)
    var screenBoundingBox: CGRect
    
    /// Smoothed screen bounding box (temporal filtering applied)
    var smoothedScreenBoundingBox: CGRect

    /// Current motion state classification
    var motionState: HumanMotionState

    /// Detection confidence (0-1)
    var confidence: Float

    /// Tracking identifier for motion analysis across frames
    var trackingID: String
    
    /// Estimated distance from camera in meters
    var distanceMeters: Float?
    
    /// Smoothed distance (less jittery)
    var smoothedDistanceMeters: Float?

    /// Historical positions for motion vector calculation
    var positionHistory: [SIMD3<Float>] = []

    /// Computed motion vector (direction and magnitude)
    var motionVector: SIMD3<Float> {
        guard positionHistory.count >= 2 else { return .zero }
        let recent = positionHistory.suffix(2)
        guard let last = recent.last, let prev = recent.first else { return .zero }
        return last - prev
    }

    /// Motion magnitude (speed proxy)
    var motionMagnitude: Float {
        simd_length(motionVector)
    }
    
    /// Distance formatted for display
    var formattedDistance: String? {
        guard let distance = smoothedDistanceMeters ?? distanceMeters else { return nil }
        // Check user's locale for metric vs imperial
        let useMetric = Locale.current.measurementSystem == .metric
        if useMetric {
            return String(format: "%.1fm", distance)
        } else {
            let feet = distance * 3.28084
            return String(format: "%.1fft", feet)
        }
    }

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        worldPosition: SIMD3<Float>? = nil,
        normalizedBoundingBox: CGRect,
        screenBoundingBox: CGRect = .zero,
        smoothedScreenBoundingBox: CGRect = .zero,
        motionState: HumanMotionState = .stationary,
        confidence: Float,
        trackingID: String,
        distanceMeters: Float? = nil,
        smoothedDistanceMeters: Float? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.worldPosition = worldPosition
        self.normalizedBoundingBox = normalizedBoundingBox
        self.screenBoundingBox = screenBoundingBox
        self.smoothedScreenBoundingBox = smoothedScreenBoundingBox
        self.motionState = motionState
        self.confidence = confidence
        self.trackingID = trackingID
        self.distanceMeters = distanceMeters
        self.smoothedDistanceMeters = smoothedDistanceMeters
    }
}

// MARK: - Human Detection Provider Protocol

/// Protocol for swappable human detection backends
/// Implement this to add thermal, IR, or external sensor support
protocol HumanDetectionProvider: AnyObject {

    /// Provider identifier for debugging
    var providerName: String { get }

    /// Whether the provider is currently active
    var isActive: Bool { get }

    /// Delegate for detection callbacks
    var delegate: HumanDetectionDelegate? { get set }

    /// Start detection pipeline
    func startDetection()

    /// Stop detection pipeline
    func stopDetection()

    /// Process a single frame (for Vision-based providers)
    /// - Parameters:
    ///   - pixelBuffer: Camera frame pixel buffer
    ///   - timestamp: Frame timestamp
    ///   - cameraTransform: Camera transform matrix for 3D positioning
    func processFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    )
    
    /// Set the view size for coordinate conversion
    func setViewSize(_ size: CGSize)
}

// MARK: - Human Detection Delegate

/// Delegate protocol for receiving detection results
@MainActor
protocol HumanDetectionDelegate: AnyObject {

    /// Called when humans are detected or updated
    /// - Parameter humans: Array of currently detected humans
    func humanDetectionDidUpdate(humans: [DetectedHuman])

    /// Called when detection encounters an error
    /// - Parameter error: The error that occurred
    func humanDetectionDidFail(error: Error)

    /// Called when a human's state changes (stationary <-> moving)
    /// - Parameters:
    ///   - human: The human whose state changed
    ///   - previousState: The previous motion state
    func humanStateDidChange(human: DetectedHuman, previousState: HumanMotionState)
}

// MARK: - Default Delegate Implementation

extension HumanDetectionDelegate {
    func humanDetectionDidFail(error: Error) {
        print("⚠️ Human Detection Error: \(error.localizedDescription)")
    }

    func humanStateDidChange(human: DetectedHuman, previousState: HumanMotionState) {
        print("👤 Human \(human.trackingID): \(previousState.rawValue) → \(human.motionState.rawValue)")
    }
}

// MARK: - Detection Configuration

/// Configuration parameters for human detection
struct HumanDetectionConfiguration {

    /// Minimum confidence threshold for detections (0-1)
    var confidenceThreshold: Float = 0.5

    /// Motion threshold to classify as "moving" (in normalized units)
    var motionThreshold: Float = 0.02

    /// Number of frames to retain for motion analysis
    var historyFrameCount: Int = 10

    /// Maximum detection distance from camera (meters)
    var maxDetectionDistance: Float = 10.0

    /// Frame processing interval for full detection (keyframes)
    /// Between keyframes, use tracking for performance
    var keyframeInterval: Int = 15
    
    /// Smoothing factor for bounding boxes (0 = no smoothing, 1 = full smoothing)
    var boundingBoxSmoothingFactor: Float = 0.7
    
    /// Smoothing factor for distance (0 = no smoothing, 1 = full smoothing)
    var distanceSmoothingFactor: Float = 0.8

    /// Enable body pose detection (more accurate but heavier)
    var useBodyPoseDetection: Bool = true

    /// Enable rectangle detection fallback
    var useRectangleDetection: Bool = true
    
    /// Enable debug overlay showing raw vs converted rects
    var showDebugOverlay: Bool = false

    /// Indicator sphere radius in meters
    var indicatorRadius: Float = 0.15

    /// Indicator vertical offset above detected position
    var indicatorVerticalOffset: Float = 0.3

    /// Default configuration optimized for demo
    static let `default` = HumanDetectionConfiguration()

    /// High-performance configuration (less accurate, faster)
    static let performance = HumanDetectionConfiguration(
        confidenceThreshold: 0.4,
        keyframeInterval: 20,
        useBodyPoseDetection: false,
        useRectangleDetection: true
    )

    /// High-accuracy configuration (slower, more precise)
    static let accuracy = HumanDetectionConfiguration(
        confidenceThreshold: 0.6,
        keyframeInterval: 10,
        useBodyPoseDetection: true,
        useRectangleDetection: true
    )
}

// MARK: - Detection Errors

enum HumanDetectionError: LocalizedError {
    case providerNotAvailable
    case cameraAccessDenied
    case processingFailed(underlying: Error)
    case depthDataUnavailable
    case arSessionNotRunning

    var errorDescription: String? {
        switch self {
        case .providerNotAvailable:
            return "Human detection provider is not available on this device"
        case .cameraAccessDenied:
            return "Camera access is required for human detection"
        case .processingFailed(let error):
            return "Detection processing failed: \(error.localizedDescription)"
        case .depthDataUnavailable:
            return "Depth data unavailable - using 2D fallback"
        case .arSessionNotRunning:
            return "AR session is not running"
        }
    }
}

// MARK: - Coordinate Conversion Utilities

/// Utilities for converting between Vision normalized coordinates and screen coordinates
/// Based on Apple's "Tracking the User's Face in Real Time" sample
struct VisionCoordinateConverter {
    
    /// Convert Vision normalized rect to screen coordinates
    /// Vision uses bottom-left origin with Y going up
    /// UIKit uses top-left origin with Y going down
    /// This handles aspectFill crop and device orientation
    static func convertToScreen(
        normalizedRect: CGRect,
        viewSize: CGSize,
        imageSize: CGSize
    ) -> CGRect {
        // Calculate aspect ratios
        let viewAspect = viewSize.width / viewSize.height
        let imageAspect = imageSize.width / imageSize.height
        
        var scale: CGFloat
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        
        // AspectFill: scale to fill, crop overflow
        if imageAspect > viewAspect {
            // Image is wider - scale to height, crop width
            scale = viewSize.height / imageSize.height
            offsetX = (imageSize.width * scale - viewSize.width) / 2
        } else {
            // Image is taller - scale to width, crop height
            scale = viewSize.width / imageSize.width
            offsetY = (imageSize.height * scale - viewSize.height) / 2
        }
        
        // Convert normalized coordinates (0-1) to image pixel coordinates
        let imageX = normalizedRect.origin.x * imageSize.width
        let imageY = normalizedRect.origin.y * imageSize.height
        let imageW = normalizedRect.width * imageSize.width
        let imageH = normalizedRect.height * imageSize.height
        
        // Scale to view size and apply offset
        let screenX = imageX * scale - offsetX
        var screenY = imageY * scale - offsetY
        let screenW = imageW * scale
        let screenH = imageH * scale
        
        // Flip Y axis (Vision is bottom-left, UIKit is top-left)
        screenY = viewSize.height - screenY - screenH
        
        return CGRect(x: screenX, y: screenY, width: screenW, height: screenH)
    }
    
    /// Apply exponential smoothing to a rect
    static func smoothRect(
        current: CGRect,
        previous: CGRect,
        factor: Float
    ) -> CGRect {
        let f = CGFloat(factor)
        let invF = 1 - f
        
        return CGRect(
            x: previous.origin.x * f + current.origin.x * invF,
            y: previous.origin.y * f + current.origin.y * invF,
            width: previous.width * f + current.width * invF,
            height: previous.height * f + current.height * invF
        )
    }
    
    /// Apply exponential smoothing to a float value
    static func smoothValue(
        current: Float,
        previous: Float,
        factor: Float
    ) -> Float {
        return previous * factor + current * (1 - factor)
    }
}
