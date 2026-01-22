/*
 ByteTracker.swift
 RoomPlanSimple

 Abstract:
 ByteTrack implementation for consistent tracking IDs across frames.
 Based on the ByteTrack algorithm: https://arxiv.org/abs/2110.06864
 
 Enhanced with:
 - One Euro Filter for smooth, adaptive position filtering
 - Hysteresis-based motion state machine
 - Multi-frame velocity smoothing
 - Detection persistence for dropout handling
 
 ByteTrack associates detections to tracks using:
 1. High-confidence detections matched first via IoU
 2. Low-confidence detections matched to remaining tracks
 3. Unmatched high-confidence detections create new tracks
*/

import Foundation
import CoreGraphics
import Accelerate

// MARK: - Track State

enum TrackState {
    case tracked    // Actively being tracked
    case lost       // Recently lost, can be re-associated
    case removed    // Track has been removed
}

// MARK: - Tracked Object

class TrackedObject {
    let trackID: Int
    var bbox: CGRect                    // Raw detection bbox
    var score: Float
    var classID: Int
    var state: TrackState
    var framesSinceSeen: Int
    var history: [CGRect]
    var velocity: CGPoint               // Raw frame-to-frame velocity
    var pose: [DetectedPoseKeypoint]?   // Raw detection pose
    
    // Filtering system
    private let filters: TrackedObjectFilters
    private var currentTimestamp: Double = 0
    
    // Filtered outputs
    var smoothedBbox: CGRect            // One Euro filtered bbox
    var smoothedPose: [DetectedPoseKeypoint]?  // Filtered pose keypoints
    var smoothedVelocity: CGPoint       // Multi-frame smoothed velocity
    var motionState: HumanMotionState   // Hysteresis-filtered state
    var smoothedDistance: Float?        // Filtered distance estimate
    
    // Age tracking for quality assessment
    var age: Int = 0                    // Total frames tracked
    var hitStreak: Int = 0              // Consecutive detection hits
    
    init(trackID: Int, bbox: CGRect, score: Float, classID: Int, pose: [DetectedPoseKeypoint]? = nil, timestamp: Double = 0) {
        self.trackID = trackID
        self.bbox = bbox
        self.score = score
        self.classID = classID
        self.state = .tracked
        self.framesSinceSeen = 0
        self.history = [bbox]
        self.velocity = .zero
        self.pose = pose
        self.currentTimestamp = timestamp
        
        // Initialize filters
        self.filters = TrackedObjectFilters()
        
        // Initialize filtered values
        self.smoothedBbox = bbox
        self.smoothedPose = pose
        self.smoothedVelocity = .zero
        self.motionState = .stationary
        
        // Initialize filter state
        filters.lastFilteredBbox = bbox
        if let pose = pose {
            _ = filters.poseFilter.filter(pose, timestamp: timestamp)
            filters.lastFilteredPose = pose
        }
    }
    
    func update(bbox: CGRect, score: Float, pose: [DetectedPoseKeypoint]? = nil, timestamp: Double = 0) {
        currentTimestamp = timestamp
        age += 1
        hitStreak += 1
        
        // Calculate raw velocity (before filtering)
        let dx = bbox.midX - self.bbox.midX
        let dy = bbox.midY - self.bbox.midY
        velocity = CGPoint(x: dx, y: dy)
        
        // Update raw state
        self.bbox = bbox
        self.score = score
        self.state = .tracked
        self.framesSinceSeen = 0
        self.pose = pose
        
        // Update history (limit size to save memory)
        history.append(bbox)
        if history.count > 10 {  // Reduced from 30
            history.removeFirst()
        }
        
        // Apply lightweight filter to bounding box
        smoothedBbox = filters.filterBbox(bbox, timestamp: timestamp)
        filters.lastFilteredBbox = smoothedBbox
        
        // Smooth velocity
        smoothedVelocity = filters.smoothVelocity(velocity)
        
        // Update motion state with hysteresis
        let rawSpeed = Float(sqrt(velocity.x * velocity.x + velocity.y * velocity.y))
        motionState = filters.motionState.update(rawSpeed: rawSpeed)
        
        // Filter pose keypoints if available
        if let pose = pose, pose.count >= 17 {
            smoothedPose = filters.poseFilter.filter(pose, timestamp: timestamp)
            filters.lastFilteredPose = smoothedPose
        } else {
            smoothedPose = pose
        }
        
        // Reset dropout counter
        filters.framesSinceDetection = 0
    }
    
    func markMissed() {
        framesSinceSeen += 1
        hitStreak = 0
        filters.framesSinceDetection += 1
        
        if framesSinceSeen > 3 {  // More tolerance before marking lost
            state = .lost
        }
        
        // Predict position using smoothed velocity
        let predictedBbox = CGRect(
            x: bbox.origin.x + smoothedVelocity.x,
            y: bbox.origin.y + smoothedVelocity.y,
            width: bbox.width,
            height: bbox.height
        )
        bbox = predictedBbox
        
        // Also update smoothed bbox with prediction (but less aggressively)
        let dampedVelocity = CGPoint(
            x: smoothedVelocity.x * 0.8,
            y: smoothedVelocity.y * 0.8
        )
        smoothedBbox = CGRect(
            x: smoothedBbox.origin.x + dampedVelocity.x,
            y: smoothedBbox.origin.y + dampedVelocity.y,
            width: smoothedBbox.width,
            height: smoothedBbox.height
        )
        filters.lastFilteredBbox = smoothedBbox
        
        // Decay velocity during missed frames
        smoothedVelocity = CGPoint(
            x: smoothedVelocity.x * 0.7,
            y: smoothedVelocity.y * 0.7
        )
        
        // Gradually transition to stationary during lost period
        if framesSinceSeen > 5 {
            motionState = .stationary
        }
    }
    
    /// Set distance and filter it
    func updateDistance(_ rawDistance: Float) {
        smoothedDistance = filters.filterDistance(rawDistance, timestamp: currentTimestamp)
    }
    
    /// Speed magnitude from smoothed velocity
    var speed: Float {
        return Float(sqrt(smoothedVelocity.x * smoothedVelocity.x + smoothedVelocity.y * smoothedVelocity.y))
    }
    
    /// Raw instantaneous speed (unfiltered)
    var rawSpeed: Float {
        return Float(sqrt(velocity.x * velocity.x + velocity.y * velocity.y))
    }
    
    /// Quality score for this track (higher = more reliable)
    var trackQuality: Float {
        // Factors: age, hit streak, confidence, state
        var quality: Float = score
        quality *= min(Float(age) / 10.0, 1.0)  // Older tracks are better
        quality *= min(Float(hitStreak) / 5.0, 1.0)  // Consistent tracks are better
        if state == .lost { quality *= 0.5 }
        return quality
    }
    
    /// Frames since this track was last detected
    var framesSinceDetected: Int {
        return filters.framesSinceDetection
    }
}

// MARK: - Detection Input

struct Detection {
    let bbox: CGRect           // Normalized bounding box (0-1)
    let score: Float           // Confidence score
    let classID: Int           // Class ID (0 = person for COCO)
    let pose: [DetectedPoseKeypoint]?  // Optional pose keypoints
    
    init(bbox: CGRect, score: Float, classID: Int = 0, pose: [DetectedPoseKeypoint]? = nil) {
        self.bbox = bbox
        self.score = score
        self.classID = classID
        self.pose = pose
    }
}

// MARK: - ByteTracker

class ByteTracker {
    
    // MARK: - Configuration
    
    struct Config {
        var trackHighThresh: Float = 0.35     // High confidence threshold
        var trackLowThresh: Float = 0.15      // Low confidence threshold  
        var newTrackThresh: Float = 0.25      // **FIX**: Must be <= confidenceThreshold to not miss far detections
        var matchThresh: Float = 0.4          // IoU threshold - relaxed for fast motion
        var trackBuffer: Int = 20             // Frames to keep lost tracks
        var minBoxArea: Float = 0.001         // Min normalized area (for far-away people)
        var persistenceBuffer: Int = 1        // **FIX**: Reduced to prevent duplicates
        
        static let `default` = Config()
        
        // More aggressive tracking for fast-moving subjects
        static let responsive = Config(
            trackHighThresh: 0.3,
            newTrackThresh: 0.2,
            matchThresh: 0.35,
            trackBuffer: 30
        )
    }
    
    // MARK: - Properties
    
    private var config: Config
    private var trackedObjects: [TrackedObject] = []
    private var lostObjects: [TrackedObject] = []
    private var removedObjects: [TrackedObject] = []
    private var frameCount: Int = 0
    private var nextTrackID: Int = 1
    private var currentTimestamp: Double = 0
    
    // MARK: - Initialization
    
    init(config: Config = .default) {
        self.config = config
    }
    
    // MARK: - Public API
    
    /// Update tracker with new detections
    /// - Parameters:
    ///   - detections: Array of detections from YOLOv8
    ///   - timestamp: Current timestamp for filtering
    /// - Returns: Array of tracked objects with consistent IDs
    func update(detections: [Detection], timestamp: Double = 0) -> [TrackedObject] {
        frameCount += 1
        currentTimestamp = timestamp == 0 ? Double(frameCount) / 30.0 : timestamp
        
        // Filter detections by class (person = 0 in COCO)
        let personDetections = detections.filter { $0.classID == 0 }
        
        // Separate high and low confidence detections
        let highConfDetections = personDetections.filter { $0.score >= config.trackHighThresh }
        let lowConfDetections = personDetections.filter { 
            $0.score >= config.trackLowThresh && $0.score < config.trackHighThresh 
        }
        
        // Get active tracks (tracked + lost)
        var activeTracks = trackedObjects + lostObjects
        
        // Step 1: Match high confidence detections to active tracks
        var unmatchedTracks: [TrackedObject] = []
        var unmatchedDetections: [Detection] = []
        
        if !activeTracks.isEmpty && !highConfDetections.isEmpty {
            let (matches, unmatched_t, unmatched_d) = linearAssignment(
                tracks: activeTracks,
                detections: highConfDetections,
                threshold: config.matchThresh
            )
            
            // Update matched tracks
            for (trackIdx, detIdx) in matches {
                let track = activeTracks[trackIdx]
                let det = highConfDetections[detIdx]
                track.update(bbox: det.bbox, score: det.score, pose: det.pose, timestamp: currentTimestamp)
            }
            
            unmatchedTracks = unmatched_t.map { activeTracks[$0] }
            unmatchedDetections = unmatched_d.map { highConfDetections[$0] }
        } else {
            unmatchedTracks = activeTracks
            unmatchedDetections = highConfDetections
        }
        
        // Step 2: Match low confidence detections to remaining tracked (not lost) tracks
        let remainingTracks = unmatchedTracks.filter { $0.state == .tracked }
        
        if !remainingTracks.isEmpty && !lowConfDetections.isEmpty {
            let (matches, _, _) = linearAssignment(
                tracks: remainingTracks,
                detections: lowConfDetections,
                threshold: 0.5
            )
            
            for (trackIdx, detIdx) in matches {
                let track = remainingTracks[trackIdx]
                let det = lowConfDetections[detIdx]
                track.update(bbox: det.bbox, score: det.score, pose: det.pose, timestamp: currentTimestamp)
                unmatchedTracks.removeAll { $0.trackID == track.trackID }
            }
        }
        
        // Step 3: Mark unmatched tracks as missed
        for track in unmatchedTracks {
            track.markMissed()
        }
        
        // Step 4: Create new tracks from unmatched high-confidence detections
        for det in unmatchedDetections {
            if det.score >= config.newTrackThresh {
                let newTrack = TrackedObject(
                    trackID: nextTrackID,
                    bbox: det.bbox,
                    score: det.score,
                    classID: det.classID,
                    pose: det.pose,
                    timestamp: currentTimestamp
                )
                nextTrackID += 1
                trackedObjects.append(newTrack)
            }
        }
        
        // Step 5: Update track lists
        var newTracked: [TrackedObject] = []
        var newLost: [TrackedObject] = []
        
        for track in trackedObjects + lostObjects {
            if track.state == .tracked {
                newTracked.append(track)
            } else if track.state == .lost && track.framesSinceSeen <= config.trackBuffer {
                newLost.append(track)
            }
            // Tracks exceeding buffer are implicitly removed
        }
        
        trackedObjects = newTracked
        lostObjects = newLost
        
        // Return active tracks + recently lost tracks (for UI persistence)
        // Include lost tracks within persistence buffer for smooth UI
        let persistentTracks = lostObjects.filter { 
            $0.framesSinceSeen <= config.persistenceBuffer 
        }
        
        return trackedObjects + persistentTracks
    }
    
    /// Get all currently tracked objects (excluding lost)
    var activeTrackedObjects: [TrackedObject] {
        return trackedObjects
    }
    
    /// Get lost but recoverable tracks
    var lostTrackedObjects: [TrackedObject] {
        return lostObjects
    }
    
    /// Reset tracker state
    func reset() {
        trackedObjects.removeAll()
        lostObjects.removeAll()
        removedObjects.removeAll()
        frameCount = 0
        nextTrackID = 1
        currentTimestamp = 0
    }
    
    // MARK: - Private Methods
    
    /// Compute IoU between two bounding boxes
    private func computeIoU(_ box1: CGRect, _ box2: CGRect) -> Float {
        let intersection = box1.intersection(box2)
        guard !intersection.isNull else { return 0 }
        
        let intersectionArea = intersection.width * intersection.height
        let unionArea = box1.width * box1.height + box2.width * box2.height - intersectionArea
        
        guard unionArea > 0 else { return 0 }
        return Float(intersectionArea / unionArea)
    }
    
    /// Linear assignment using greedy matching (simplified Hungarian)
    private func linearAssignment(
        tracks: [TrackedObject],
        detections: [Detection],
        threshold: Float
    ) -> (matches: [(Int, Int)], unmatchedTracks: [Int], unmatchedDetections: [Int]) {
        
        guard !tracks.isEmpty && !detections.isEmpty else {
            return ([], Array(0..<tracks.count), Array(0..<detections.count))
        }
        
        // Compute cost matrix (1 - IoU)
        var costMatrix: [[Float]] = []
        for track in tracks {
            var row: [Float] = []
            for det in detections {
                let iou = computeIoU(track.bbox, det.bbox)
                row.append(1.0 - iou)
            }
            costMatrix.append(row)
        }
        
        // Greedy matching
        var matches: [(Int, Int)] = []
        var matchedTracks = Set<Int>()
        var matchedDetections = Set<Int>()
        
        // Sort by cost and greedily assign
        var assignments: [(cost: Float, trackIdx: Int, detIdx: Int)] = []
        for (i, row) in costMatrix.enumerated() {
            for (j, cost) in row.enumerated() {
                if cost < (1.0 - threshold) {
                    assignments.append((cost, i, j))
                }
            }
        }
        
        assignments.sort { $0.cost < $1.cost }
        
        for (_, trackIdx, detIdx) in assignments {
            if !matchedTracks.contains(trackIdx) && !matchedDetections.contains(detIdx) {
                matches.append((trackIdx, detIdx))
                matchedTracks.insert(trackIdx)
                matchedDetections.insert(detIdx)
            }
        }
        
        let unmatchedTracks = Array(0..<tracks.count).filter { !matchedTracks.contains($0) }
        let unmatchedDetections = Array(0..<detections.count).filter { !matchedDetections.contains($0) }
        
        return (matches, unmatchedTracks, unmatchedDetections)
    }
}

