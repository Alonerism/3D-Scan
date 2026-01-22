/*
 TrackingMetrics.swift
 RoomPlanSimple

 Abstract:
 Lightweight instrumentation for human tracking pipeline.
 Tracks FPS, inference latency, tracker metrics, and ID switches.
*/

import Foundation
import QuartzCore  // For CACurrentMediaTime()

// MARK: - Tracking Metrics

final class TrackingMetrics {
    
    static let shared = TrackingMetrics()
    
    // MARK: - Frame Timing
    
    private var frameTimestamps: [CFTimeInterval] = []
    private var inferenceLatencies: [TimeInterval] = []
    private let maxSamples = 30
    
    private var lastFrameTime: CFTimeInterval = 0
    private var inferenceStartTime: CFTimeInterval = 0
    
    // MARK: - Tracker Metrics
    
    private(set) var totalDetections: Int = 0
    private(set) var totalTracks: Int = 0
    private(set) var droppedDetections: Int = 0
    private(set) var idSwitches: Int = 0
    
    private var lastTrackIDs: Set<Int> = []
    private var trackIDHistory: [Int: Int] = [:]  // trackID -> consecutive frames seen
    
    // MARK: - Public API
    
    /// Call at start of frame processing
    func frameStart() {
        let now = CACurrentMediaTime()
        
        // Track FPS
        frameTimestamps.append(now)
        if frameTimestamps.count > maxSamples {
            frameTimestamps.removeFirst()
        }
        
        lastFrameTime = now
    }
    
    /// Call at start of inference
    func inferenceStart() {
        inferenceStartTime = CACurrentMediaTime()
    }
    
    /// Call at end of inference
    func inferenceEnd() {
        let latency = CACurrentMediaTime() - inferenceStartTime
        inferenceLatencies.append(latency)
        if inferenceLatencies.count > maxSamples {
            inferenceLatencies.removeFirst()
        }
    }
    
    /// Call after tracker update with detection and track counts
    func updateTrackerMetrics(detectionCount: Int, trackIDs: [Int]) {
        totalDetections += detectionCount
        totalTracks = trackIDs.count
        
        let currentIDs = Set(trackIDs)
        
        // Count dropped detections (detections that didn't become tracks)
        // This is approximate - tracks that existed but weren't matched
        let lostTracks = lastTrackIDs.subtracting(currentIDs)
        let newTracks = currentIDs.subtracting(lastTrackIDs)
        
        // ID switch detection: if a track disappeared and a new one appeared nearby
        // (simplified: just count when track count changes unexpectedly)
        if !lostTracks.isEmpty && !newTracks.isEmpty {
            // Potential ID switch - track disappeared and new one appeared same frame
            idSwitches += min(lostTracks.count, newTracks.count)
        }
        
        // Update history
        for id in trackIDs {
            trackIDHistory[id, default: 0] += 1
        }
        
        // Prune old IDs from history
        for id in lostTracks {
            if let frames = trackIDHistory[id], frames < 3 {
                droppedDetections += 1  // Track existed < 3 frames = likely false positive
            }
            trackIDHistory.removeValue(forKey: id)
        }
        
        lastTrackIDs = currentIDs
    }
    
    // MARK: - Computed Metrics
    
    /// Frames per second (rolling average)
    var fps: Double {
        guard frameTimestamps.count >= 2 else { return 0 }
        let duration = frameTimestamps.last! - frameTimestamps.first!
        guard duration > 0 else { return 0 }
        return Double(frameTimestamps.count - 1) / duration
    }
    
    /// Average inference latency in milliseconds
    var avgInferenceMs: Double {
        guard !inferenceLatencies.isEmpty else { return 0 }
        return (inferenceLatencies.reduce(0, +) / Double(inferenceLatencies.count)) * 1000
    }
    
    /// Max inference latency in milliseconds (worst case)
    var maxInferenceMs: Double {
        return (inferenceLatencies.max() ?? 0) * 1000
    }
    
    /// Time since last frame in milliseconds
    var frameDeltaMs: Double {
        guard lastFrameTime > 0 else { return 0 }
        return (CACurrentMediaTime() - lastFrameTime) * 1000
    }
    
    /// Average track age (frames)
    var avgTrackAge: Double {
        guard !trackIDHistory.isEmpty else { return 0 }
        return Double(trackIDHistory.values.reduce(0, +)) / Double(trackIDHistory.count)
    }
    
    /// Summary string for display
    var summary: String {
        return String(format: "FPS: %.1f | Inf: %.0fms | Tracks: %d | IDsw: %d",
                      fps, avgInferenceMs, totalTracks, idSwitches)
    }
    
    /// Detailed summary for debugging
    var detailedSummary: String {
        return """
        📊 Tracking Metrics:
        ├─ FPS: \(String(format: "%.1f", fps))
        ├─ Inference: avg=\(String(format: "%.1f", avgInferenceMs))ms max=\(String(format: "%.1f", maxInferenceMs))ms
        ├─ Active Tracks: \(totalTracks)
        ├─ Avg Track Age: \(String(format: "%.1f", avgTrackAge)) frames
        ├─ ID Switches: \(idSwitches)
        └─ Dropped (short-lived): \(droppedDetections)
        """
    }
    
    /// Reset all metrics
    func reset() {
        frameTimestamps.removeAll()
        inferenceLatencies.removeAll()
        lastFrameTime = 0
        inferenceStartTime = 0
        totalDetections = 0
        totalTracks = 0
        droppedDetections = 0
        idSwitches = 0
        lastTrackIDs.removeAll()
        trackIDHistory.removeAll()
    }
}

// MARK: - Latency Tracker

/// Tracks end-to-end latency from frame capture to display
final class LatencyTracker {
    
    private var captureTime: CFTimeInterval = 0
    private var inferenceEndTime: CFTimeInterval = 0
    private var displayTime: CFTimeInterval = 0
    
    private var latencies: [TimeInterval] = []
    private let maxSamples = 30
    
    /// Call when AR frame is captured
    func markCapture() {
        captureTime = CACurrentMediaTime()
    }
    
    /// Call when inference completes
    func markInferenceComplete() {
        inferenceEndTime = CACurrentMediaTime()
    }
    
    /// Call when UI is updated
    func markDisplay() {
        displayTime = CACurrentMediaTime()
        
        if captureTime > 0 {
            let totalLatency = displayTime - captureTime
            latencies.append(totalLatency)
            if latencies.count > maxSamples {
                latencies.removeFirst()
            }
        }
        
        captureTime = 0  // Reset for next frame
    }
    
    /// Average end-to-end latency in milliseconds
    var avgLatencyMs: Double {
        guard !latencies.isEmpty else { return 0 }
        return (latencies.reduce(0, +) / Double(latencies.count)) * 1000
    }
    
    /// Inference portion of latency
    var inferenceLatencyMs: Double {
        guard inferenceEndTime > captureTime && captureTime > 0 else { return 0 }
        return (inferenceEndTime - captureTime) * 1000
    }
}

