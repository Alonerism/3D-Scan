/*
 YOLOv8DetectionProvider.swift
 RoomPlanSimple

 Abstract:
 YOLOv8-based human detection using CoreML.
 Supports detection (yolov8n) and pose estimation (yolov8n-pose).
 Uses ByteTrack for consistent tracking IDs.
 
 Setup:
 1. Export models from Ultralytics:
    - yolo export model=yolov8n.pt format=coreml nms
    - yolo export model=yolov8n-pose.pt format=coreml
 2. Add .mlmodel files to Xcode project
 3. Models are auto-compiled at build time
*/

import Foundation
import CoreML
import Vision
import CoreVideo
import CoreGraphics
import simd
import UIKit

// MARK: - YOLOv8 Detection Provider

final class YOLOv8DetectionProvider: HumanDetectionProvider {
    
    // MARK: - Provider Protocol
    
    let providerName = "YOLOv8 (Ultralytics)"
    private(set) var isActive: Bool = false
    weak var delegate: HumanDetectionDelegate?
    
    // MARK: - Configuration
    
    struct YOLOConfig {
        var inputSize: CGSize = CGSize(width: 640, height: 640)
        var confidenceThreshold: Float = 0.15     // **FIX**: Lowered to catch far-away people
        var iouThreshold: Float = 0.5             // NMS threshold (higher = more detections pass)
        var usePoseModel: Bool = true
        var maxDetections: Int = 20               // Allow more detections
        
        static let `default` = YOLOConfig()
        static let fast = YOLOConfig(inputSize: CGSize(width: 320, height: 320), confidenceThreshold: 0.35)
        
        // Tactical config for riot shield - high recall
        static let tactical = YOLOConfig(
            confidenceThreshold: 0.15,            // Low - catches far-away people
            iouThreshold: 0.5,                    // Higher NMS = more detections survive
            maxDetections: 20
        )
    }
    
    // MARK: - Properties
    
    private var config: YOLOConfig
    private var detectionConfig: HumanDetectionConfiguration
    private let processingQueue = DispatchQueue(label: "com.sentinel.yolov8", qos: .userInteractive)
    
    // CoreML models
    private var detectionModel: VNCoreMLModel?
    private var poseModel: VNCoreMLModel?
    private var modelLoaded: Bool = false
    private var hasAttemptedModelLoad: Bool = false
    private var isLoadingModels: Bool = false
    private let modelLoadQueue = DispatchQueue(label: "com.sentinel.yolov8.modelLoad", qos: .userInitiated)
    
    // Tracking
    private let tracker = ByteTracker()
    
    // View/image sizes for coordinate conversion
    private var viewSize: CGSize = CGSize(width: 390, height: 844)
    private var imageSize: CGSize = .zero
    
    // Frame counter
    private var frameCounter: Int = 0
    
    // MARK: - Initialization
    
    init(config: YOLOConfig = .tactical, detectionConfig: HumanDetectionConfiguration = .default) {
        self.config = config
        self.detectionConfig = detectionConfig
    }
    
    // MARK: - Model Loading
    
    /// Track which detection method is currently active for debugging
    private(set) var activeDetectionMethod: String = "Not Started"
    
    /// Loads models lazily (only when detection is enabled) to avoid heavy work during view/controller init.
    private func ensureModelsLoadedIfNeeded() {
        guard !hasAttemptedModelLoad, !isLoadingModels else { return }
        isLoadingModels = true
        hasAttemptedModelLoad = true
        
        // Comprehensive bundle check for debugging
        print("🔎 ========== YOLOv8 MODEL BUNDLE CHECK ==========")
        let detHasCompiled = Bundle.main.url(forResource: "yolov8n", withExtension: "mlmodelc")
        let detHasSource = Bundle.main.url(forResource: "yolov8n", withExtension: "mlmodel")
        let detHasPackage = Bundle.main.url(forResource: "yolov8n", withExtension: "mlpackage")
        let poseHasCompiled = Bundle.main.url(forResource: "yolov8n-pose", withExtension: "mlmodelc")
        let poseHasSource = Bundle.main.url(forResource: "yolov8n-pose", withExtension: "mlmodel")
        let poseHasPackage = Bundle.main.url(forResource: "yolov8n-pose", withExtension: "mlpackage")
        
        print("🔎 yolov8n: mlmodelc=\(detHasCompiled != nil) mlmodel=\(detHasSource != nil) mlpackage=\(detHasPackage != nil)")
        print("🔎 yolov8n-pose: mlmodelc=\(poseHasCompiled != nil) mlmodel=\(poseHasSource != nil) mlpackage=\(poseHasPackage != nil)")
        
        if let compiledPath = detHasCompiled { print("🔎 Detection model path: \(compiledPath.path)") }
        if let posePath = poseHasCompiled { print("🔎 Pose model path: \(posePath.path)") }
        
        // List all mlmodel resources in bundle for debugging
        if let resourcePath = Bundle.main.resourcePath {
            let fileManager = FileManager.default
            if let contents = try? fileManager.contentsOfDirectory(atPath: resourcePath) {
                let mlFiles = contents.filter { $0.contains("yolo") || $0.contains("mlmodel") || $0.contains("mlpackage") }
                if !mlFiles.isEmpty {
                    print("🔎 ML-related files in bundle: \(mlFiles)")
                }
            }
        }
        print("🔎 ================================================")
        
        modelLoadQueue.async { [weak self] in
            guard let self else { return }
            autoreleasepool {
                let group = DispatchGroup()
                
                // Detection model
                group.enter()
                self.loadModel(named: "yolov8n") { [weak self] model in
                    self?.detectionModel = model
                    group.leave()
                }
                
                // Pose model (optional)
                if self.config.usePoseModel {
                    group.enter()
                    self.loadModel(named: "yolov8n-pose") { [weak self] model in
                        self?.poseModel = model
                        group.leave()
                    }
                }
                
                group.wait()
                
                let detectionLoaded = self.detectionModel != nil
                let poseLoaded = self.poseModel != nil
                self.modelLoaded = detectionLoaded || poseLoaded
                
                DispatchQueue.main.async {
                    self.isLoadingModels = false
                    
                    // Set active detection method for UI feedback
                    if poseLoaded {
                        self.activeDetectionMethod = "YOLOv8n-pose"
                        print("✅✅✅ YOLOv8n-pose model LOADED - Using YOLO for detection + pose! ✅✅✅")
                    } else if detectionLoaded {
                        self.activeDetectionMethod = "YOLOv8n"
                        print("✅✅ YOLOv8n detection model LOADED - Using YOLO for detection! ✅✅")
                    } else {
                        self.activeDetectionMethod = "Vision Fallback"
                        print("⚠️⚠️⚠️ YOLOv8 models NOT LOADED - Using Vision framework fallback (VNDetectHumanRectanglesRequest) ⚠️⚠️⚠️")
                        print("⚠️ To enable YOLO: Add yolov8n.mlpackage and yolov8n-pose.mlpackage to the target's Build Phases > Copy Bundle Resources")
                        print("⚠️ Make sure the file type in Xcode is set to 'Core ML Model' not 'folder'")
                    }
                }
            }
        }
    }
    
    private func loadModel(named name: String, completion: @escaping (VNCoreMLModel?) -> Void) {
        print("🔄 Attempting to load model: \(name)")
        
        // Try compiled model first (.mlmodelc)
        if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
            print("📦 Found \(name).mlmodelc at: \(url.path)")
            do {
                let mlModel = try MLModel(contentsOf: url)
                let vnModel = try VNCoreMLModel(for: mlModel)
                print("✅ Successfully loaded \(name).mlmodelc")
                completion(vnModel)
                return
            } catch {
                print("⚠️ Failed to load \(name).mlmodelc: \(error.localizedDescription)")
            }
        }
        
        // Try uncompiled model (.mlmodel)
        if let url = Bundle.main.url(forResource: name, withExtension: "mlmodel") {
            print("📦 Found \(name).mlmodel at: \(url.path)")
            do {
                let compiledURL = try MLModel.compileModel(at: url)
                let mlModel = try MLModel(contentsOf: compiledURL)
                let vnModel = try VNCoreMLModel(for: mlModel)
                print("✅ Successfully compiled and loaded \(name).mlmodel")
                completion(vnModel)
                return
            } catch {
                print("⚠️ Failed to compile \(name).mlmodel: \(error.localizedDescription)")
            }
        }
        
        // Try mlpackage (Xcode should compile these to mlmodelc, but try direct access)
        if let url = Bundle.main.url(forResource: name, withExtension: "mlpackage") {
            print("📦 Found \(name).mlpackage at: \(url.path)")
            // Try the nested model.mlmodel inside the package
            let nestedModelURL = url.appendingPathComponent("Data/com.apple.CoreML/model.mlmodel")
            if FileManager.default.fileExists(atPath: nestedModelURL.path) {
                print("📦 Found nested model at: \(nestedModelURL.path)")
                do {
                    let compiledURL = try MLModel.compileModel(at: nestedModelURL)
                    let mlModel = try MLModel(contentsOf: compiledURL)
                    let vnModel = try VNCoreMLModel(for: mlModel)
                    print("✅ Successfully compiled and loaded \(name) from mlpackage")
                    completion(vnModel)
                    return
                } catch {
                    print("⚠️ Failed to compile nested model from \(name).mlpackage: \(error.localizedDescription)")
                }
            }
        }
        
        print("❌ Could not load model: \(name) - no valid model file found in bundle")
        completion(nil)
    }
    
    // MARK: - HumanDetectionProvider Protocol
    
    func setViewSize(_ size: CGSize) {
        viewSize = size
    }
    
    func startDetection() {
        // Load models lazily so scan UI can appear even if models are large.
        ensureModelsLoadedIfNeeded()
        isActive = true
        frameCounter = 0
        tracker.reset()
        print("🟢 YOLOv8 Detection Started (model loaded: \(modelLoaded))")
    }
    
    func stopDetection() {
        isActive = false
        tracker.reset()
        print("🔴 YOLOv8 Detection Stopped")
    }

    /// Enable/disable pose model loading at runtime. If enabled while detection is active,
    /// the pose model will be loaded lazily (if not already loaded).
    func setUsePoseModel(_ enabled: Bool) {
        config.usePoseModel = enabled
        if enabled, poseModel == nil {
            // Allow a future load attempt for pose by resetting the "attempted" flag only if detection model is already loaded.
            // This keeps detection stable and avoids repeatedly trying to load missing models.
            hasAttemptedModelLoad = false
            ensureModelsLoadedIfNeeded()
        }
    }
    
    func processFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        guard isActive else { return }
        
        imageSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        
        frameCounter += 1
        
        processingQueue.async { [weak self] in
            self?.runInference(
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                cameraTransform: cameraTransform
            )
        }
    }
    
    // MARK: - Inference
    
    private func runInference(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        cameraTransform: simd_float4x4?
    ) {
        // Start metrics
        TrackingMetrics.shared.frameStart()
        TrackingMetrics.shared.inferenceStart()
        
        var detections: [Detection] = []
        
        // Run YOLOv8 if available
        if let model = poseModel ?? detectionModel {
            let isPose = poseModel != nil
            detections = runYOLOv8(model: model, pixelBuffer: pixelBuffer, isPose: isPose)
            
            // Log first detection to confirm YOLO is working
            if frameCounter == 1 {
                print("🎯 YOLO ACTIVE: Using \(isPose ? "YOLOv8n-pose" : "YOLOv8n") for human detection")
            }
        } else {
            // Fallback to Vision framework
            detections = runVisionFallback(pixelBuffer: pixelBuffer)
            
            // Log warning that fallback is being used
            if frameCounter == 1 {
                print("⚠️ FALLBACK ACTIVE: Using Vision framework (VNDetectHumanRectanglesRequest) - YOLO models not loaded!")
            }
        }
        
        TrackingMetrics.shared.inferenceEnd()
        
        // Update ByteTracker with timestamp for proper filtering
        let trackedObjects = tracker.update(detections: detections, timestamp: timestamp)
        
        // Update tracker metrics
        TrackingMetrics.shared.updateTrackerMetrics(
            detectionCount: detections.count,
            trackIDs: trackedObjects.map { $0.trackID }
        )
        
        // Estimate display latency for prediction (typically 1-2 frames ≈ 33-66ms at 30fps)
        let predictionFrames: CGFloat = 1.5  // Compensate for ~1.5 frame delay
        
        // Convert to DetectedHuman using SMOOTHED + PREDICTED values
        let humans = trackedObjects.map { track -> DetectedHuman in
            // **FIX**: Apply velocity prediction to compensate for display latency
            // Predict where the person will be when this frame is displayed
            let predictedBbox = CGRect(
                x: track.smoothedBbox.origin.x + track.smoothedVelocity.x * predictionFrames,
                y: track.smoothedBbox.origin.y + track.smoothedVelocity.y * predictionFrames,
                width: track.smoothedBbox.width,
                height: track.smoothedBbox.height
            )
            
            // Use raw bbox for coordinate conversion reference
            let screenBox = VisionCoordinateConverter.convertToScreen(
                normalizedRect: track.bbox,
                viewSize: viewSize,
                imageSize: imageSize
            )
            
            // Use PREDICTED bbox for actual display to reduce perceived lag
            let smoothedScreenBox = VisionCoordinateConverter.convertToScreen(
                normalizedRect: predictedBbox,
                viewSize: viewSize,
                imageSize: imageSize
            )
            
            // Calculate and filter distance
            let rawDistance = estimateDistance(from: track.smoothedBbox)
            track.updateDistance(rawDistance)
            let smoothedDistance = track.smoothedDistance ?? rawDistance
            
            // Use the tracker's hysteresis-filtered motion state
            let motionState = track.motionState
            
            // Use SMOOTHED pose keypoints if available
            let poseKeypoints = track.smoothedPose ?? track.pose
            
            return DetectedHuman(
                timestamp: Date(),
                worldPosition: nil,
                normalizedBoundingBox: track.smoothedBbox,  // Use smoothed for consistency
                screenBoundingBox: screenBox,
                smoothedScreenBoundingBox: smoothedScreenBox,
                motionState: motionState,
                confidence: track.score,
                trackingID: "yolo_\(track.trackID)",
                distanceMeters: rawDistance,
                smoothedDistanceMeters: smoothedDistance,
                poseKeypoints: poseKeypoints
            )
        }
        
        // Log metrics periodically
        if frameCounter % 60 == 0 {
            print(TrackingMetrics.shared.detailedSummary)
        }
        
        // Notify delegate on main thread
        Task { @MainActor in
            self.delegate?.humanDetectionDidUpdate(humans: humans)
        }
    }
    
    // MARK: - YOLOv8 Inference
    
    private func runYOLOv8(
        model: VNCoreMLModel,
        pixelBuffer: CVPixelBuffer,
        isPose: Bool
    ) -> [Detection] {
        
        var detections: [Detection] = []
        let semaphore = DispatchSemaphore(value: 0)
        
        let request = VNCoreMLRequest(model: model) { [weak self] request, error in
            defer { semaphore.signal() }
            
            guard let self = self, error == nil else {
                print("⚠️ YOLOv8 error: \(error?.localizedDescription ?? "unknown")")
                return
            }
            
            detections = self.parseResults(request.results, isPose: isPose)
        }
        
        request.imageCropAndScaleOption = .scaleFill
        
        // Use .up - we'll handle the landscape->portrait coordinate transformation ourselves
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        
        do {
            try handler.perform([request])
            semaphore.wait()
        } catch {
            print("⚠️ Failed to perform YOLOv8 request: \(error)")
        }
        
        return detections
    }
    
    private func parseResults(_ results: [Any]?, isPose: Bool) -> [Detection] {
        guard let results = results else { return [] }
        
        var detections: [Detection] = []
        
        // Debug: log what we're getting
        if frameCounter == 1 {
            print("🔍 parseResults: received \(results.count) result objects")
            for (i, result) in results.enumerated() {
                print("🔍 Result[\(i)]: \(type(of: result))")
            }
        }
        
        // Handle VNRecognizedObjectObservation (post-NMS output from model exported with nms=True)
        if let observations = results as? [VNRecognizedObjectObservation] {
            if frameCounter == 1 {
                print("✅ Got VNRecognizedObjectObservation (model has built-in NMS)")
            }
            for obs in observations {
                let isPerson = obs.labels.contains { 
                    $0.identifier.lowercased() == "person" || $0.identifier == "0"
                } || obs.labels.isEmpty
                
                guard isPerson && obs.confidence >= config.confidenceThreshold else { continue }
                
                detections.append(Detection(
                    bbox: obs.boundingBox,
                    score: obs.confidence,
                    classID: 0,
                    pose: nil
                ))
            }
            return Array(detections.prefix(config.maxDetections))
        }
        
        // Handle raw MLMultiArray output (model without built-in NMS)
        if let featureValues = results as? [VNCoreMLFeatureValueObservation] {
            if frameCounter == 1 {
                print("📊 Got VNCoreMLFeatureValueObservation (raw MLMultiArray - need manual NMS)")
            }
            for fv in featureValues {
                if let multiArray = fv.featureValue.multiArrayValue {
                    let parsed = parseMultiArrayTransposed(multiArray, isPose: isPose)
                    detections.append(contentsOf: parsed)
                }
            }
        }
        
        // Apply NMS since we got raw detections
        if detections.count > 1 {
            detections = applyNMS(detections: detections, iouThreshold: config.iouThreshold)
        }
        
        return Array(detections.prefix(config.maxDetections))
    }
    
    /// Parse MLMultiArray with CORRECT transposed shape handling
    /// YOLOv8 CoreML output shape: [1, numFeatures, numPredictions] (e.g., [1, 84, 8400] or [1, 56, 8400])
    /// Data is stored in column-major order, so feature F of prediction P is at: data[F * numPredictions + P]
    private func parseMultiArrayTransposed(_ multiArray: MLMultiArray, isPose: Bool) -> [Detection] {
        var detections: [Detection] = []
        
        let shape = multiArray.shape.map { $0.intValue }
        
        // Debug shape on first frame
        if frameCounter == 1 {
            print("🔍 MLMultiArray shape: \(shape)")
            print("🔍 MLMultiArray dataType: \(multiArray.dataType.rawValue)")
            print("🔍 MLMultiArray strides: \(multiArray.strides)")
        }
        
        // YOLOv8 output shapes:
        // Detection: [1, 84, 8400] - 84 features (4 bbox + 80 classes), 8400 predictions
        // Pose: [1, 56, 8400] - 56 features (4 bbox + 1 conf + 51 keypoints), 8400 predictions
        
        guard shape.count >= 2 else { 
            print("⚠️ Unexpected shape count: \(shape.count)")
            return [] 
        }
        
        // Determine dimensions based on shape
        let numFeatures: Int
        let numPredictions: Int
        
        if shape.count == 3 {
            // Shape: [1, features, predictions]
            numFeatures = shape[1]
            numPredictions = shape[2]
        } else if shape.count == 2 {
            // Shape: [features, predictions]
            numFeatures = shape[0]
            numPredictions = shape[1]
        } else {
            print("⚠️ Cannot handle shape: \(shape)")
            return []
        }
        
        if frameCounter == 1 {
            print("🔍 Parsed: numFeatures=\(numFeatures), numPredictions=\(numPredictions)")
            print("🔍 isPose=\(isPose), expected features: \(isPose ? "56 (pose)" : "84 (detection)")")
        }
        
        guard numFeatures >= 5, numPredictions > 0 else { 
            print("⚠️ Invalid dimensions: features=\(numFeatures), predictions=\(numPredictions)")
            return [] 
        }
        
        // Access data - CoreML uses column-major storage
        // For shape [1, F, P], element at [0, f, p] = data[f * P + p]
        let ptr = multiArray.dataPointer.bindMemory(to: Float.self, capacity: multiArray.count)
        
        var debuggedFirst = false
        
        for predIdx in 0..<min(numPredictions, 8400) {
            // CORRECT indexing for transposed format:
            // Feature F of prediction P is at: ptr[F * numPredictions + predIdx]
            
            // Get bbox (center format, values are in pixels relative to 640x640 input)
            let cx = ptr[0 * numPredictions + predIdx]
            let cy = ptr[1 * numPredictions + predIdx]
            let bw = ptr[2 * numPredictions + predIdx]
            let bh = ptr[3 * numPredictions + predIdx]
            
            // Normalize to 0-1 range
            let cxNorm = cx / Float(config.inputSize.width)
            let cyNorm = cy / Float(config.inputSize.height)
            let wNorm = bw / Float(config.inputSize.width)
            let hNorm = bh / Float(config.inputSize.height)
            
            // Skip invalid boxes early
            guard wNorm > 0.01 && hNorm > 0.01 && wNorm < 1.5 && hNorm < 1.5 else { continue }
            
            // Get confidence based on model type
            var confidence: Float = 0
            var classID: Int = 0
            
            if isPose {
                // Pose model: feature 4 is objectness/confidence
                confidence = ptr[4 * numPredictions + predIdx]
                classID = 0  // Pose models only detect persons
            } else if numFeatures >= 84 {
                // Detection model: features 4-83 are class scores (80 COCO classes)
                // Person is class 0
                for c in 0..<min(80, numFeatures - 4) {
                    let score = ptr[(4 + c) * numPredictions + predIdx]
                    if score > confidence {
                        confidence = score
                        classID = c
                    }
                }
            } else {
                // Fallback: feature 4 as confidence
                confidence = ptr[4 * numPredictions + predIdx]
            }
            
            // Debug first few high-confidence detections
            if !debuggedFirst && confidence > 0.3 && frameCounter == 1 {
                print("🔍 Sample detection: cx=\(cx), cy=\(cy), w=\(bw), h=\(bh), conf=\(confidence), class=\(classID)")
                debuggedFirst = true
            }
            
            // Filter by confidence and class (person only = class 0)
            guard confidence >= config.confidenceThreshold else { continue }
            guard classID == 0 else { continue }
            
            // Convert center format (cx, cy, w, h) to corner format (x, y, w, h)
            let x = cxNorm - wNorm / 2
            let y = cyNorm - hNorm / 2
            
            // Clamp to valid range
            let bbox = CGRect(
                x: CGFloat(max(0, min(1, x))),
                y: CGFloat(max(0, min(1, y))),
                width: CGFloat(max(0.01, min(1, wNorm))),
                height: CGFloat(max(0.01, min(1, hNorm)))
            )
            
            // Parse pose keypoints if available
            var pose: [DetectedPoseKeypoint]? = nil
            if isPose && numFeatures >= 56 {
                pose = parseKeypointsTransposed(ptr: ptr, numPredictions: numPredictions, predIdx: predIdx)
            }
            
            detections.append(Detection(
                bbox: bbox,
                score: confidence,
                classID: classID,
                pose: pose
            ))
        }
        
        if frameCounter == 1 {
            print("🔍 Raw detections before NMS: \(detections.count)")
        }
        
        return detections
    }
    
    /// Parse keypoints with CORRECT transposed indexing
    private func parseKeypointsTransposed(ptr: UnsafePointer<Float>, numPredictions: Int, predIdx: Int) -> [DetectedPoseKeypoint] {
        var keypoints: [DetectedPoseKeypoint] = []
        
        // Keypoints start at feature index 5
        // 17 keypoints, each with (x, y, confidence) = 51 values
        // Feature layout: 5=kp0_x, 6=kp0_y, 7=kp0_conf, 8=kp1_x, ...
        
        for kp in 0..<17 {
            let xFeatureIdx = 5 + kp * 3
            let yFeatureIdx = 5 + kp * 3 + 1
            let confFeatureIdx = 5 + kp * 3 + 2
            
            let x = ptr[xFeatureIdx * numPredictions + predIdx] / Float(config.inputSize.width)
            let y = ptr[yFeatureIdx * numPredictions + predIdx] / Float(config.inputSize.height)
            let conf = ptr[confFeatureIdx * numPredictions + predIdx]
            
            let name = kp < DetectedPoseKeypoint.keypointNames.count 
                ? DetectedPoseKeypoint.keypointNames[kp] 
                : "keypoint_\(kp)"
            
            keypoints.append(DetectedPoseKeypoint(name: name, x: x, y: y, confidence: conf))
        }
        
        return keypoints
    }
    
    // MARK: - Non-Maximum Suppression
    
    private func applyNMS(detections: [Detection], iouThreshold: Float) -> [Detection] {
        guard !detections.isEmpty else { return [] }
        
        // Sort by confidence (highest first)
        var sorted = detections.sorted { $0.score > $1.score }
        var results: [Detection] = []
        
        while !sorted.isEmpty {
            let best = sorted.removeFirst()
            results.append(best)
            
            // Remove all detections that overlap significantly with the best one
            sorted = sorted.filter { det in
                let iou = computeIoU(best.bbox, det.bbox)
                return iou < iouThreshold
            }
        }
        
        if frameCounter == 1 {
            print("🔍 NMS: \(detections.count) → \(results.count) detections (iouThreshold=\(iouThreshold))")
        }
        
        return results
    }
    
    private func computeIoU(_ box1: CGRect, _ box2: CGRect) -> Float {
        let intersection = box1.intersection(box2)
        guard !intersection.isNull else { return 0 }
        
        let intersectionArea = intersection.width * intersection.height
        let unionArea = box1.width * box1.height + box2.width * box2.height - intersectionArea
        
        return unionArea > 0 ? Float(intersectionArea / unionArea) : 0
    }
    
    // MARK: - Vision Fallback
    
    private func runVisionFallback(pixelBuffer: CVPixelBuffer) -> [Detection] {
        var detections: [Detection] = []
        let semaphore = DispatchSemaphore(value: 0)
        
        let request = VNDetectHumanRectanglesRequest { request, error in
            defer { semaphore.signal() }
            
            guard error == nil, let results = request.results as? [VNHumanObservation] else { return }
            
            for obs in results where obs.confidence >= self.config.confidenceThreshold {
                detections.append(Detection(
                    bbox: obs.boundingBox,
                    score: obs.confidence,
                    classID: 0,
                    pose: nil
                ))
            }
        }
        
        request.upperBodyOnly = false
        
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        try? handler.perform([request])
        semaphore.wait()
        
        return detections
    }
    
    // MARK: - Distance Estimation
    
    /// Estimate distance from bounding box size
    /// Uses a calibrated inverse relationship: larger bbox = closer person
    private func estimateDistance(from bbox: CGRect) -> Float {
        let bboxHeight = Float(bbox.height)
        guard bboxHeight > 0.02 else { return 15.0 }
        
        // Improved distance estimation based on normalized bbox height
        // Using multiple reference points for better accuracy:
        // - bbox height 0.8 = ~1.5m (very close, person fills most of frame)
        // - bbox height 0.4 = ~2.5m
        // - bbox height 0.2 = ~4m
        // - bbox height 0.1 = ~8m
        // 
        // This follows an inverse relationship: distance ≈ k / height
        // With k calibrated for average human height (~1.7m) and camera FOV
        
        let k: Float = 1.1  // Calibration constant
        let rawDistance = k / bboxHeight
        
        // Apply non-linear correction for extreme distances
        let correctedDistance: Float
        if rawDistance < 2.0 {
            // Very close - slight reduction to account for perspective
            correctedDistance = rawDistance * 0.9
        } else if rawDistance > 8.0 {
            // Far away - bbox height gets unreliable, cap growth
            correctedDistance = 8.0 + (rawDistance - 8.0) * 0.5
        } else {
            correctedDistance = rawDistance
        }
        
        return min(max(correctedDistance, 0.5), 15.0)
    }
    
    /// Estimate distance using ARKit depth data (more accurate when available)
    /// Samples depth at the center of the bounding box
    func estimateDistanceWithDepth(
        bbox: CGRect,
        depthMap: CVPixelBuffer?,
        confidenceMap: CVPixelBuffer?
    ) -> Float? {
        guard let depthMap = depthMap else { return nil }
        
        // Get depth map dimensions
        let depthWidth = CVPixelBufferGetWidth(depthMap)
        let depthHeight = CVPixelBufferGetHeight(depthMap)
        
        // Calculate center point of bbox in depth map coordinates
        // Note: depth map may have different dimensions than camera image
        let centerX = Int(bbox.midX * CGFloat(depthWidth))
        let centerY = Int(bbox.midY * CGFloat(depthHeight))
        
        // Ensure coordinates are within bounds
        let x = max(0, min(depthWidth - 1, centerX))
        let y = max(0, min(depthHeight - 1, centerY))
        
        // Lock and read depth value
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        
        guard let baseAddress = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        
        let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
        let pixelFormat = CVPixelBufferGetPixelFormatType(depthMap)
        
        // Read depth value based on pixel format
        let distance: Float
        if pixelFormat == kCVPixelFormatType_DepthFloat32 {
            // 32-bit float depth
            let ptr = baseAddress.assumingMemoryBound(to: Float.self)
            let index = y * (bytesPerRow / MemoryLayout<Float>.size) + x
            distance = ptr[index]
        } else if pixelFormat == kCVPixelFormatType_DepthFloat16 {
            // 16-bit float depth - need to convert
            let ptr = baseAddress.assumingMemoryBound(to: UInt16.self)
            let index = y * (bytesPerRow / MemoryLayout<UInt16>.size) + x
            let float16 = ptr[index]
            // Convert float16 to float32
            var float32: Float = 0
            withUnsafeBytes(of: float16) { bytes in
                var temp: UInt32 = 0
                // Simple float16 to float32 conversion
                let sign = UInt32(bytes[1] & 0x80) << 24
                let exp = UInt32(bytes[1] & 0x7C) >> 2
                let mant = (UInt32(bytes[1] & 0x03) << 8) | UInt32(bytes[0])
                
                if exp == 0 {
                    temp = sign // Zero or denormalized
                } else if exp == 31 {
                    temp = sign | 0x7F800000 | (mant << 13) // Inf or NaN
                } else {
                    temp = sign | ((exp + 112) << 23) | (mant << 13)
                }
                float32 = Float(bitPattern: temp)
            }
            distance = float32
        } else {
            return nil
        }
        
        // Validate depth reading
        guard distance > 0.1 && distance < 20.0 && !distance.isNaN && !distance.isInfinite else {
            return nil
        }
        
        return distance
    }
}
