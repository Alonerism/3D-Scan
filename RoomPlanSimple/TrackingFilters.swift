/*
 TrackingFilters.swift
 RoomPlanSimple

 Abstract:
 Signal processing filters for smooth, low-latency human tracking.
 
 Implements the One Euro Filter - the industry standard for real-time
 noisy signal smoothing. Adapts between smoothness (when stationary) 
 and responsiveness (when moving).
 
 Reference: "1€ Filter: A Simple Speed-based Low-pass Filter for Noisy Input in Interactive Systems"
 https://cristal.univ-lille.fr/~casiez/1euro/
*/

import Foundation
import CoreGraphics

// MARK: - One Euro Filter (1D)

/// One Euro Filter for smooth, adaptive low-pass filtering of noisy signals.
/// Automatically adjusts cutoff frequency based on signal speed:
/// - Slow movement = more smoothing (reduces jitter)
/// - Fast movement = less smoothing (reduces lag)
final class OneEuroFilter {
    
    // Configuration
    private let minCutoff: Double      // Minimum cutoff frequency (Hz) - lower = more smoothing when still
    private let beta: Double           // Speed coefficient - higher = more responsive to fast movement
    private let dCutoff: Double        // Cutoff for derivative filter
    
    // State
    private var xFilter: LowPassFilter
    private var dxFilter: LowPassFilter
    private var lastTime: Double?
    private var lastValue: Double?
    private var initialized = false
    
    /// Create a One Euro Filter
    /// - Parameters:
    ///   - minCutoff: Minimum cutoff frequency (default 1.0 Hz). Lower = smoother when still.
    ///   - beta: Speed coefficient (default 0.007). Higher = more responsive to fast motion.
    ///   - dCutoff: Derivative cutoff (default 1.0 Hz). Usually left at default.
    init(minCutoff: Double = 1.0, beta: Double = 0.007, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
        self.xFilter = LowPassFilter()
        self.dxFilter = LowPassFilter()
    }
    
    /// Filter a new value
    /// - Parameters:
    ///   - value: Raw input value
    ///   - timestamp: Current timestamp (seconds)
    /// - Returns: Smoothed value
    func filter(_ value: Double, timestamp: Double) -> Double {
        // Initialize on first call
        guard initialized else {
            lastTime = timestamp
            lastValue = value
            xFilter.reset(to: value)
            dxFilter.reset(to: 0)
            initialized = true
            return value
        }
        
        // Calculate time delta
        let dt = max(timestamp - (lastTime ?? timestamp), 1e-6)
        lastTime = timestamp
        
        // Estimate derivative (speed)
        let dx = (value - (lastValue ?? value)) / dt
        lastValue = value
        
        // Filter the derivative
        let alpha_d = smoothingFactor(dt: dt, cutoff: dCutoff)
        let filteredDx = dxFilter.filter(dx, alpha: alpha_d)
        
        // Adaptive cutoff based on filtered derivative (speed)
        let cutoff = minCutoff + beta * abs(filteredDx)
        
        // Filter the value
        let alpha = smoothingFactor(dt: dt, cutoff: cutoff)
        return xFilter.filter(value, alpha: alpha)
    }
    
    /// Reset the filter state
    func reset() {
        initialized = false
        lastTime = nil
        lastValue = nil
        xFilter = LowPassFilter()
        dxFilter = LowPassFilter()
    }
    
    /// Reset the filter to a specific value
    func reset(to value: Double, timestamp: Double) {
        lastTime = timestamp
        lastValue = value
        xFilter.reset(to: value)
        dxFilter.reset(to: 0)
        initialized = true
    }
    
    private func smoothingFactor(dt: Double, cutoff: Double) -> Double {
        let tau = 1.0 / (2.0 * .pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }
}

// MARK: - Low Pass Filter

/// Simple exponential smoothing low-pass filter
final class LowPassFilter {
    private var lastValue: Double?
    
    func filter(_ value: Double, alpha: Double) -> Double {
        guard let last = lastValue else {
            lastValue = value
            return value
        }
        let filtered = alpha * value + (1 - alpha) * last
        lastValue = filtered
        return filtered
    }
    
    func reset(to value: Double) {
        lastValue = value
    }
    
    func reset() {
        lastValue = nil
    }
}

// NOTE: OneEuroFilter2D and OneEuroFilterRect removed for memory efficiency
// Using simpler EMA filters in TrackedObjectFilters instead

// MARK: - Pose Keypoint Filter (Lightweight)

/// Lightweight pose filter using simple exponential smoothing
/// Uses much less memory than per-keypoint One Euro filters
final class PoseKeypointFilter {
    private var lastKeypoints: [DetectedPoseKeypoint]?
    private let smoothingFactor: Float = 0.4  // 0 = no smoothing, 1 = full smoothing
    
    func filter(_ keypoints: [DetectedPoseKeypoint], timestamp: Double) -> [DetectedPoseKeypoint] {
        guard keypoints.count >= 17 else { 
            lastKeypoints = keypoints
            return keypoints 
        }
        
        guard let last = lastKeypoints, last.count == keypoints.count else {
            lastKeypoints = keypoints
            return keypoints
        }
        
        // Simple exponential moving average per keypoint
        let filtered = keypoints.enumerated().map { (idx, kp) -> DetectedPoseKeypoint in
            let prev = last[idx]
            
            // Only smooth if both current and previous are visible
            if kp.confidence > 0.3 && prev.confidence > 0.3 {
                let newX = prev.x * smoothingFactor + kp.x * (1 - smoothingFactor)
                let newY = prev.y * smoothingFactor + kp.y * (1 - smoothingFactor)
                let newConf = prev.confidence * smoothingFactor + kp.confidence * (1 - smoothingFactor)
                return DetectedPoseKeypoint(name: kp.name, x: newX, y: newY, confidence: newConf)
            }
            return kp
        }
        
        lastKeypoints = filtered
        return filtered
    }
    
    func reset() {
        lastKeypoints = nil
    }
}

// MARK: - Motion State Machine

/// Hysteresis-based state machine to prevent motion state flickering.
/// Requires consistent state for N frames before transitioning.
final class MotionStateMachine {
    
    struct Config {
        var movingThreshold: Float = 0.015       // Speed above this = potentially moving
        var stationaryThreshold: Float = 0.008   // Speed below this = potentially stationary
        var framesForMoving: Int = 3             // Consecutive frames above threshold to switch to moving
        var framesForStationary: Int = 8         // Consecutive frames below threshold to switch to stationary
        var smoothingFactor: Float = 0.3         // EMA for speed smoothing
        
        static let `default` = Config()
        static let responsive = Config(framesForMoving: 2, framesForStationary: 5)
        static let stable = Config(framesForMoving: 5, framesForStationary: 12)
    }
    
    private let config: Config
    private var currentState: HumanMotionState = .stationary
    private var framesInPotentialState: Int = 0
    private var potentialState: HumanMotionState = .stationary
    private var smoothedSpeed: Float = 0
    
    init(config: Config = .default) {
        self.config = config
    }
    
    /// Update state machine with new speed measurement
    /// - Parameter rawSpeed: Raw speed value from tracking
    /// - Returns: Current motion state (with hysteresis applied)
    func update(rawSpeed: Float) -> HumanMotionState {
        // Smooth the speed
        smoothedSpeed = smoothedSpeed * config.smoothingFactor + rawSpeed * (1 - config.smoothingFactor)
        
        // Determine potential new state based on thresholds (with hysteresis band)
        let newPotentialState: HumanMotionState
        if currentState == .stationary {
            // Need to exceed moving threshold to potentially switch
            newPotentialState = smoothedSpeed > config.movingThreshold ? .moving : .stationary
        } else {
            // Need to drop below stationary threshold to potentially switch
            newPotentialState = smoothedSpeed < config.stationaryThreshold ? .stationary : .moving
        }
        
        // Track consecutive frames in potential state
        if newPotentialState == potentialState {
            framesInPotentialState += 1
        } else {
            potentialState = newPotentialState
            framesInPotentialState = 1
        }
        
        // State transition with hysteresis
        let requiredFrames = potentialState == .moving ? config.framesForMoving : config.framesForStationary
        if potentialState != currentState && framesInPotentialState >= requiredFrames {
            currentState = potentialState
            framesInPotentialState = 0
        }
        
        return currentState
    }
    
    /// Get current smoothed speed
    var speed: Float { smoothedSpeed }
    
    /// Get current state
    var state: HumanMotionState { currentState }
    
    /// Reset state machine
    func reset() {
        currentState = .stationary
        potentialState = .stationary
        framesInPotentialState = 0
        smoothedSpeed = 0
    }
}

// NOTE: DistanceFilter and VelocitySmoother removed for memory efficiency
// Using simpler inline methods in TrackedObjectFilters instead

// MARK: - Tracked Object Filter Bundle (Lightweight)

/// Lightweight filter bundle - uses less memory than full One Euro filters
/// **FIX**: Smoothing now uses correct alpha: output = alpha * new + (1-alpha) * old
/// Higher alpha = more responsive; Lower alpha = more smooth
final class TrackedObjectFilters {
    // Use lightweight bbox filter (simple EMA instead of One Euro)
    private var lastBbox: CGRect?
    
    /// Alpha for EMA: 0.2 = 20% new + 80% old (smooth), 0.8 = responsive
    /// **FIX**: Was inverted before. Now correctly: low alpha = smooth
    private let bboxAlpha: CGFloat = 0.3  // Smooth but responsive
    
    let poseFilter: PoseKeypointFilter
    let motionState: MotionStateMachine
    
    // Simple distance smoother
    private var lastDistance: Float?
    private let distanceAlpha: Float = 0.25  // Distance should be very smooth
    
    // Velocity EMA for prediction
    private var smoothedVelocity: CGPoint = .zero
    private let velocityAlpha: CGFloat = 0.4  // More responsive for prediction
    
    /// Frames since last detection - for persistence
    var framesSinceDetection: Int = 0
    
    /// Last known filtered bounding box (for persistence during dropouts)
    var lastFilteredBbox: CGRect?
    var lastFilteredPose: [DetectedPoseKeypoint]?
    
    init() {
        self.poseFilter = PoseKeypointFilter()
        self.motionState = MotionStateMachine()
    }
    
    /// Filter bounding box with EMA: output = alpha * new + (1-alpha) * old
    func filterBbox(_ bbox: CGRect, timestamp: Double) -> CGRect {
        guard let last = lastBbox else {
            lastBbox = bbox
            return bbox
        }
        
        // **FIX**: Correct EMA formula
        let a = bboxAlpha
        let filtered = CGRect(
            x: a * bbox.origin.x + (1 - a) * last.origin.x,
            y: a * bbox.origin.y + (1 - a) * last.origin.y,
            width: a * bbox.width + (1 - a) * last.width,
            height: a * bbox.height + (1 - a) * last.height
        )
        lastBbox = filtered
        return filtered
    }
    
    /// Filter distance with EMA + outlier rejection
    func filterDistance(_ distance: Float, timestamp: Double) -> Float {
        guard let last = lastDistance else {
            lastDistance = distance
            return distance
        }
        
        // Reject outliers (sudden large jumps > 2m)
        if abs(distance - last) > 2.0 {
            return last
        }
        
        // **FIX**: Correct EMA formula
        let filtered = distanceAlpha * distance + (1 - distanceAlpha) * last
        lastDistance = filtered
        return filtered
    }
    
    /// Smooth velocity with EMA (returns smoothed value)
    func smoothVelocity(_ velocity: CGPoint) -> CGPoint {
        let a = velocityAlpha
        smoothedVelocity = CGPoint(
            x: a * velocity.x + (1 - a) * smoothedVelocity.x,
            y: a * velocity.y + (1 - a) * smoothedVelocity.y
        )
        return smoothedVelocity
    }
    
    /// Get current smoothed velocity for prediction
    var currentVelocity: CGPoint {
        return smoothedVelocity
    }
    
    func reset() {
        lastBbox = nil
        lastDistance = nil
        smoothedVelocity = .zero
        poseFilter.reset()
        motionState.reset()
        framesSinceDetection = 0
        lastFilteredBbox = nil
        lastFilteredPose = nil
    }
}

