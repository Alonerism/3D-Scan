/*
 HumanDetectionConfig.swift
 RoomPlanSimple

 Abstract:
 Protocols and configuration for human detection pipeline.
 Supports YOLOv8 detection + pose estimation with ByteTrack tracking.

 Defense/Security Demo - Proof of Concept
*/

import Foundation
import simd
import CoreGraphics
import CoreVideo
import UIKit

// MARK: - Human State Classification

/// Classification of detected human's motion state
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

// MARK: - Tactical Posture Classification

/// Posture classification for tactical assessment
enum TacticalPosture: String {
    case standing = "STANDING"      // Upright, potential threat
    case sitting = "SITTING"        // Seated, lower threat
    case crouching = "CROUCHING"    // Crouched, could be taking cover
    case prone = "PRONE"            // Lying down
    case unknown = "UNKNOWN"
    
    var threatMultiplier: Float {
        switch self {
        case .standing: return 1.0
        case .crouching: return 1.2  // Slightly higher - tactical position
        case .sitting: return 0.5
        case .prone: return 0.3
        case .unknown: return 0.7
        }
    }
    
    var emoji: String {
        switch self {
        case .standing: return "🧍"
        case .sitting: return "🪑"
        case .crouching: return "🏃"
        case .prone: return "🛏️"
        case .unknown: return "❓"
        }
    }
}

/// Weapon posture detection
enum WeaponPosture: String {
    case none = "CLEAR"             // No weapon posture detected
    case possibleRifle = "RIFLE?"   // Arms extended as if holding long gun
    case handsUp = "HANDS_UP"       // Surrender posture
    case unknown = "UNKNOWN"
    
    var emoji: String {
        switch self {
        case .none: return "✅"
        case .possibleRifle: return "⚠️🔫"
        case .handsUp: return "🙌"
        case .unknown: return ""
        }
    }
    
    var isThreat: Bool {
        return self == .possibleRifle
    }
}

/// Overall threat level
enum ThreatLevel: Int, Comparable {
    case low = 0        // Green - sitting, hands visible, no weapon posture
    case medium = 1     // Yellow - standing, moving
    case high = 2       // Orange - weapon posture or aggressive stance
    case critical = 3   // Red - confirmed weapon posture + moving
    
    static func < (lhs: ThreatLevel, rhs: ThreatLevel) -> Bool {
        return lhs.rawValue < rhs.rawValue
    }
    
    var color: String {
        switch self {
        case .low: return "green"
        case .medium: return "yellow"
        case .high: return "orange"
        case .critical: return "red"
        }
    }
    
    var label: String {
        switch self {
        case .low: return "LOW"
        case .medium: return "MED"
        case .high: return "HIGH"
        case .critical: return "CRIT"
        }
    }
}

// MARK: - Pose Keypoint (moved from ByteTracker for shared access)

/// Single pose keypoint from YOLOv8-pose
struct DetectedPoseKeypoint: Sendable {
    let name: String
    let x: Float        // Normalized x coordinate (0-1)
    let y: Float        // Normalized y coordinate (0-1)
    let confidence: Float
    
    var point: CGPoint {
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }
    
    var isVisible: Bool {
        return confidence > 0.5
    }
    
    // COCO keypoint names (17 keypoints)
    static let keypointNames = [
        "nose", "left_eye", "right_eye", "left_ear", "right_ear",
        "left_shoulder", "right_shoulder", "left_elbow", "right_elbow",
        "left_wrist", "right_wrist", "left_hip", "right_hip",
        "left_knee", "right_knee", "left_ankle", "right_ankle"
    ]
    
    // Skeleton connections for drawing
    static let skeleton: [(Int, Int)] = [
        (0, 1), (0, 2), (1, 3), (2, 4),           // Face
        (5, 6),                                     // Shoulders
        (5, 7), (7, 9), (6, 8), (8, 10),           // Arms
        (5, 11), (6, 12), (11, 12),                // Torso
        (11, 13), (13, 15), (12, 14), (14, 16)    // Legs
    ]
    
    // Keypoint indices for posture analysis
    static let noseIndex = 0
    static let leftShoulderIndex = 5
    static let rightShoulderIndex = 6
    static let leftHipIndex = 11
    static let rightHipIndex = 12
    static let leftWristIndex = 9
    static let rightWristIndex = 10
}

// MARK: - Detected Human Model

/// Represents a detected human with position, pose, and tracking info
struct DetectedHuman: Identifiable, Sendable {
    let id: UUID
    let timestamp: Date

    /// 3D world position (if depth available)
    var worldPosition: SIMD3<Float>?

    /// 2D bounding box in normalized coordinates (0-1, origin bottom-left for Vision)
    var normalizedBoundingBox: CGRect
    
    /// 2D bounding box in screen coordinates
    var screenBoundingBox: CGRect
    
    /// Smoothed screen bounding box (temporal filtering)
    var smoothedScreenBoundingBox: CGRect

    /// Current motion state classification
    var motionState: HumanMotionState

    /// Detection confidence (0-1)
    var confidence: Float

    /// Tracking ID from ByteTrack (consistent across frames)
    var trackingID: String
    
    /// Estimated distance from camera in meters
    var distanceMeters: Float?
    
    /// Smoothed distance
    var smoothedDistanceMeters: Float?
    
    /// Pose keypoints from YOLOv8-pose (17 COCO keypoints)
    var poseKeypoints: [DetectedPoseKeypoint]?

    /// Historical positions for motion vector calculation
    var positionHistory: [SIMD3<Float>] = []

    /// Motion vector (direction and magnitude)
    var motionVector: SIMD3<Float> {
        guard positionHistory.count >= 2 else { return .zero }
        let recent = positionHistory.suffix(2)
        guard let last = recent.last, let prev = recent.first else { return .zero }
        return last - prev
    }

    /// Motion magnitude
    var motionMagnitude: Float {
        simd_length(motionVector)
    }
    
    /// Formatted distance for display (respects locale)
    var formattedDistance: String? {
        guard let distance = smoothedDistanceMeters ?? distanceMeters else { return nil }
        let useMetric = Locale.current.measurementSystem == .metric
        if useMetric {
            return String(format: "%.1fm", distance)
        } else {
            let feet = distance * 3.28084
            return String(format: "%.1fft", feet)
        }
    }
    
    /// Whether pose data is available
    var hasPose: Bool {
        return poseKeypoints != nil && !(poseKeypoints?.isEmpty ?? true)
    }
    
    /// Get specific keypoint by name
    func keypoint(named name: String) -> DetectedPoseKeypoint? {
        return poseKeypoints?.first { $0.name == name }
    }
    
    /// Check if person appears to be sitting (heuristic)
    var isSitting: Bool {
        guard let keypoints = poseKeypoints else { return false }
        
        // Get hip and knee positions
        let leftHip = keypoints.first { $0.name == "left_hip" }
        let rightHip = keypoints.first { $0.name == "right_hip" }
        let leftKnee = keypoints.first { $0.name == "left_knee" }
        let rightKnee = keypoints.first { $0.name == "right_knee" }
        
        // If hips are at similar height to knees, person might be sitting
        if let lh = leftHip, let lk = leftKnee, lh.isVisible && lk.isVisible {
            if abs(lh.y - lk.y) < 0.1 { return true }
        }
        if let rh = rightHip, let rk = rightKnee, rh.isVisible && rk.isVisible {
            if abs(rh.y - rk.y) < 0.1 { return true }
        }
        
        return false
    }
    
    /// Check if person has raised hands (above shoulders)
    var hasRaisedHands: Bool {
        guard let keypoints = poseKeypoints else { return false }
        
        let leftWrist = keypoints.first { $0.name == "left_wrist" }
        let rightWrist = keypoints.first { $0.name == "right_wrist" }
        let leftShoulder = keypoints.first { $0.name == "left_shoulder" }
        let rightShoulder = keypoints.first { $0.name == "right_shoulder" }
        
        // Check if either wrist is above corresponding shoulder
        if let lw = leftWrist, let ls = leftShoulder, lw.isVisible && ls.isVisible {
            if lw.y > ls.y { return true }  // Remember: y increases upward in normalized coords
        }
        if let rw = rightWrist, let rs = rightShoulder, rw.isVisible && rs.isVisible {
            if rw.y > rs.y { return true }
        }
        
        return false
    }
    
    // MARK: - Tactical Assessment
    
    /// Determine tactical posture from pose keypoints
    var tacticalPosture: TacticalPosture {
        guard let keypoints = poseKeypoints else { return .unknown }
        
        let nose = keypoints.first { $0.name == "nose" }
        let leftHip = keypoints.first { $0.name == "left_hip" }
        let rightHip = keypoints.first { $0.name == "right_hip" }
        let leftKnee = keypoints.first { $0.name == "left_knee" }
        let rightKnee = keypoints.first { $0.name == "right_knee" }
        let leftAnkle = keypoints.first { $0.name == "left_ankle" }
        let rightAnkle = keypoints.first { $0.name == "right_ankle" }
        
        // Calculate average hip Y
        var hipY: Float = 0
        var hipCount = 0
        if let lh = leftHip, lh.isVisible { hipY += lh.y; hipCount += 1 }
        if let rh = rightHip, rh.isVisible { hipY += rh.y; hipCount += 1 }
        hipY = hipCount > 0 ? hipY / Float(hipCount) : 0.5
        
        // Calculate average knee Y
        var kneeY: Float = 0
        var kneeCount = 0
        if let lk = leftKnee, lk.isVisible { kneeY += lk.y; kneeCount += 1 }
        if let rk = rightKnee, rk.isVisible { kneeY += rk.y; kneeCount += 1 }
        kneeY = kneeCount > 0 ? kneeY / Float(kneeCount) : 0.3
        
        // Calculate average ankle Y
        var ankleY: Float = 0
        var ankleCount = 0
        if let la = leftAnkle, la.isVisible { ankleY += la.y; ankleCount += 1 }
        if let ra = rightAnkle, ra.isVisible { ankleY += ra.y; ankleCount += 1 }
        ankleY = ankleCount > 0 ? ankleY / Float(ankleCount) : 0.1
        
        // Get nose Y for head position
        let noseY = nose?.isVisible == true ? nose!.y : 0.8
        
        // Posture classification based on relative positions
        // (In normalized coords, higher Y = higher in image, but image is flipped)
        let hipKneeDiff = abs(hipY - kneeY)
        let headHipDiff = abs(noseY - hipY)
        
        // Prone: head and hips at similar level, very low in frame
        if headHipDiff < 0.15 && noseY < 0.4 {
            return .prone
        }
        
        // Sitting: hips close to knees vertically
        if hipKneeDiff < 0.12 {
            return .sitting
        }
        
        // Crouching: hips lower than normal standing but not sitting
        if hipY < 0.45 && hipKneeDiff > 0.08 && hipKneeDiff < 0.2 {
            return .crouching
        }
        
        // Standing: normal upright posture
        if hipY > 0.3 && hipKneeDiff > 0.1 {
            return .standing
        }
        
        return .unknown
    }
    
    /// Detect potential weapon holding posture
    var weaponPosture: WeaponPosture {
        guard let keypoints = poseKeypoints else { return .unknown }
        
        let leftWrist = keypoints.first { $0.name == "left_wrist" }
        let rightWrist = keypoints.first { $0.name == "right_wrist" }
        let leftElbow = keypoints.first { $0.name == "left_elbow" }
        let rightElbow = keypoints.first { $0.name == "right_elbow" }
        let leftShoulder = keypoints.first { $0.name == "left_shoulder" }
        let rightShoulder = keypoints.first { $0.name == "right_shoulder" }
        
        // Check for hands up (surrender)
        if hasRaisedHands {
            // Both hands must be raised for surrender
            let bothRaised = (leftWrist?.isVisible == true && leftShoulder?.isVisible == true && leftWrist!.y > leftShoulder!.y) &&
                            (rightWrist?.isVisible == true && rightShoulder?.isVisible == true && rightWrist!.y > rightShoulder!.y)
            if bothRaised {
                return .handsUp
            }
        }
        
        // Check for rifle holding posture:
        // - Both arms extended forward
        // - Wrists at similar height (holding something)
        // - Arms not raised above shoulders
        if let lw = leftWrist, let rw = rightWrist,
           let le = leftElbow, let re = rightElbow,
           lw.isVisible && rw.isVisible && le.isVisible && re.isVisible {
            
            // Wrists at similar height (holding something between hands)
            let wristHeightDiff = abs(lw.y - rw.y)
            
            // Arms extended (wrists away from body center)
            let wristSpread = abs(lw.x - rw.x)
            
            // Not raised above shoulders
            let leftNotRaised = leftShoulder?.isVisible != true || lw.y <= leftShoulder!.y + 0.1
            let rightNotRaised = rightShoulder?.isVisible != true || rw.y <= rightShoulder!.y + 0.1
            
            // Rifle posture: wrists aligned, spread apart, at chest/waist level
            if wristHeightDiff < 0.15 && wristSpread > 0.15 && wristSpread < 0.5 && leftNotRaised && rightNotRaised {
                // Additional check: elbows bent (not fully extended like pointing)
                let elbowsBent = abs(le.y - lw.y) > 0.05 || abs(re.y - rw.y) > 0.05
                if elbowsBent {
                    return .possibleRifle
                }
            }
        }
        
        return .none
    }
    
    /// Calculate overall threat level
    var threatLevel: ThreatLevel {
        var level: ThreatLevel = .low
        
        // Base level on posture
        switch tacticalPosture {
        case .standing:
            level = .medium
        case .crouching:
            level = .medium
        case .sitting, .prone:
            level = .low
        case .unknown:
            level = .low
        }
        
        // Increase for movement
        if motionState == .moving && level < .high {
            level = ThreatLevel(rawValue: level.rawValue + 1) ?? .high
        }
        
        // Weapon posture is critical
        if weaponPosture == .possibleRifle {
            level = motionState == .moving ? .critical : .high
        }
        
        // Hands up reduces threat
        if weaponPosture == .handsUp {
            level = .low
        }
        
        return level
    }
    
    /// Short tactical summary for display
    var tacticalSummary: String {
        let posture = tacticalPosture.emoji
        let weapon = weaponPosture.isThreat ? " ⚠️" : (weaponPosture == .handsUp ? " 🙌" : "")
        let threat = threatLevel.label
        return "\(posture)\(weapon) [\(threat)]"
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
        smoothedDistanceMeters: Float? = nil,
        poseKeypoints: [DetectedPoseKeypoint]? = nil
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
        self.poseKeypoints = poseKeypoints
    }
}

// MARK: - Human Detection Provider Protocol

/// Protocol for detection backends (YOLOv8, Vision fallback, thermal, etc.)
protocol HumanDetectionProvider: AnyObject {

    var providerName: String { get }
    var isActive: Bool { get }
    var delegate: HumanDetectionDelegate? { get set }

    func startDetection()
    func stopDetection()
    func processFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    )
    func setViewSize(_ size: CGSize)
}

// MARK: - Human Detection Delegate

@MainActor
protocol HumanDetectionDelegate: AnyObject {
    func humanDetectionDidUpdate(humans: [DetectedHuman])
    func humanDetectionDidFail(error: Error)
    func humanStateDidChange(human: DetectedHuman, previousState: HumanMotionState)
}

extension HumanDetectionDelegate {
    func humanDetectionDidFail(error: Error) {
        print("⚠️ Human Detection Error: \(error.localizedDescription)")
    }

    func humanStateDidChange(human: DetectedHuman, previousState: HumanMotionState) {
        print("👤 Human \(human.trackingID): \(previousState.rawValue) → \(human.motionState.rawValue)")
    }
}

// MARK: - Detection Configuration

struct HumanDetectionConfiguration {
    
    // Detection thresholds - balanced for good recall
    var confidenceThreshold: Float = 0.35     // Lower to catch more humans
    var motionThreshold: Float = 0.015        // Sensitive motion detection
    var historyFrameCount: Int = 10
    var maxDetectionDistance: Float = 15.0    // Extended range
    
    // Smoothing
    var boundingBoxSmoothingFactor: Float = 0.75   // More smoothing = less jitter
    var distanceSmoothingFactor: Float = 0.85
    
    // YOLOv8 specific
    var useYOLOv8: Bool = true
    var usePoseEstimation: Bool = true
    var iouThreshold: Float = 0.45            // Standard NMS
    
    // UI
    var showDebugOverlay: Bool = false
    var showPoseSkeleton: Bool = false        // Off by default for cleaner view
    var indicatorRadius: Float = 0.15
    var indicatorVerticalOffset: Float = 0.3
    
    // Tactical settings
    var showThreatLevel: Bool = true
    var showPosture: Bool = true
    var maxTargets: Int = 15                  // Allow more targets

    static let `default` = HumanDetectionConfiguration()
    
    // Tactical config for riot shield - balanced
    static let tactical = HumanDetectionConfiguration(
        confidenceThreshold: 0.35,
        motionThreshold: 0.01,
        iouThreshold: 0.45,
        showPoseSkeleton: false,
        maxTargets: 15
    )
    
    static let performance = HumanDetectionConfiguration(
        confidenceThreshold: 0.4,
        usePoseEstimation: false,
        showPoseSkeleton: false
    )
    
    static let accuracy = HumanDetectionConfiguration(
        confidenceThreshold: 0.3,
        usePoseEstimation: true,
        iouThreshold: 0.45
    )
}

// MARK: - Detection Errors

enum HumanDetectionError: LocalizedError {
    case providerNotAvailable
    case cameraAccessDenied
    case processingFailed(underlying: Error)
    case modelLoadFailed(String)
    case depthDataUnavailable
    case arSessionNotRunning

    var errorDescription: String? {
        switch self {
        case .providerNotAvailable:
            return "Detection provider not available"
        case .cameraAccessDenied:
            return "Camera access required"
        case .processingFailed(let error):
            return "Processing failed: \(error.localizedDescription)"
        case .modelLoadFailed(let model):
            return "Failed to load model: \(model)"
        case .depthDataUnavailable:
            return "Depth data unavailable"
        case .arSessionNotRunning:
            return "AR session not running"
        }
    }
}

// MARK: - Coordinate Conversion

struct VisionCoordinateConverter {
    
    /// Convert normalized rect to screen coordinates
    /// Handles the landscape camera → portrait screen transformation
    /// ARKit camera is always landscape (e.g., 1920x1080), but view is portrait (e.g., 390x844)
    static func convertToScreen(
        normalizedRect: CGRect,
        viewSize: CGSize,
        imageSize: CGSize
    ) -> CGRect {
        // Check if we need to rotate (landscape image → portrait view)
        let imageIsLandscape = imageSize.width > imageSize.height
        let viewIsPortrait = viewSize.height > viewSize.width
        let needsRotation = imageIsLandscape && viewIsPortrait
        
        if needsRotation {
            // Rotate coordinates 90° counter-clockwise (landscape → portrait)
            // This matches how ARKit camera frames map to portrait display
            // new_x = 1 - old_y - old_height, new_y = old_x
            let rotatedX = 1.0 - normalizedRect.origin.y - normalizedRect.height
            let rotatedY = normalizedRect.origin.x
            let rotatedW = normalizedRect.height  // Width and height swap
            let rotatedH = normalizedRect.width
            
            // Scale to view size
            let screenX = rotatedX * viewSize.width
            let screenY = rotatedY * viewSize.height
            let screenW = rotatedW * viewSize.width
            let screenH = rotatedH * viewSize.height
            
            return CGRect(x: screenX, y: screenY, width: screenW, height: screenH)
        } else {
            // No rotation needed - simple scaling with Y flip
            let screenX = normalizedRect.origin.x * viewSize.width
            let screenY = (1.0 - normalizedRect.origin.y - normalizedRect.height) * viewSize.height
            let screenW = normalizedRect.width * viewSize.width
            let screenH = normalizedRect.height * viewSize.height
            
            return CGRect(x: screenX, y: screenY, width: screenW, height: screenH)
        }
    }
    
    /// Convert pose keypoint to screen coordinates
    /// Handles the landscape camera → portrait screen transformation
    static func convertKeypointToScreen(
        keypoint: DetectedPoseKeypoint,
        viewSize: CGSize,
        imageSize: CGSize
    ) -> CGPoint {
        // Check if we need to rotate (landscape image → portrait view)
        let imageIsLandscape = imageSize.width > imageSize.height
        let viewIsPortrait = viewSize.height > viewSize.width
        let needsRotation = imageIsLandscape && viewIsPortrait
        
        if needsRotation {
            // Rotate coordinates 90° counter-clockwise (landscape → portrait)
            // This matches how ARKit camera frames map to portrait display
            let rotatedX = 1.0 - CGFloat(keypoint.y)
            let rotatedY = CGFloat(keypoint.x)
            
            let screenX = rotatedX * viewSize.width
            let screenY = rotatedY * viewSize.height
            
            return CGPoint(x: screenX, y: screenY)
        } else {
            // No rotation needed - simple scaling with Y flip
            let screenX = CGFloat(keypoint.x) * viewSize.width
            let screenY = (1.0 - CGFloat(keypoint.y)) * viewSize.height
            
            return CGPoint(x: screenX, y: screenY)
        }
    }
    
    static func smoothRect(current: CGRect, previous: CGRect, factor: Float) -> CGRect {
        let f = CGFloat(factor)
        let invF = 1 - f
        
        return CGRect(
            x: previous.origin.x * f + current.origin.x * invF,
            y: previous.origin.y * f + current.origin.y * invF,
            width: previous.width * f + current.width * invF,
            height: previous.height * f + current.height * invF
        )
    }
    
    static func smoothValue(current: Float, previous: Float, factor: Float) -> Float {
        return previous * factor + current * (1 - factor)
    }
}
