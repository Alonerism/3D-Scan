# YOLOv8 Setup for Sentinel Human Detection

This app uses **YOLOv8** (Ultralytics) for human detection and pose estimation, with **ByteTrack** for consistent tracking IDs.

## Features

- **YOLOv8n Detection**: Fast person detection (~20ms on iPhone)
- **YOLOv8n-Pose**: Full body pose with 17 COCO keypoints
- **ByteTrack**: Consistent tracking IDs across frames
- **Fallback**: If no YOLOv8 models are found, Vision framework is used

## Quick Setup

### Option 1: Automatic (With Models in Bundle)

1. Download YOLOv8 CoreML models from Ultralytics:
   ```bash
   pip install ultralytics
   yolo export model=yolov8n.pt format=coreml nms
   yolo export model=yolov8n-pose.pt format=coreml
   ```

2. Add the exported `.mlpackage` files to Xcode:
   - Drag `yolov8n.mlpackage` into Xcode project
   - Drag `yolov8n-pose.mlpackage` into Xcode project
   - Make sure "Copy items if needed" is checked
   - Ensure they're added to the target

3. Build and run!

### Option 2: Vision Framework Fallback (No Models Required)

The app automatically falls back to Apple's Vision framework if YOLOv8 models aren't found:
- `VNDetectHumanRectanglesRequest` for person detection
- Works out of the box but less accurate than YOLOv8

## Model Details

### yolov8n.pt (Detection)
- Input: 640x640 RGB image
- Output: Bounding boxes with confidence scores
- Classes: 80 COCO classes (person = class 0)
- Speed: ~15-25ms on iPhone 12+

### yolov8n-pose.pt (Pose Estimation)
- Input: 640x640 RGB image  
- Output: Bounding boxes + 17 keypoints per person
- Keypoints: COCO format (nose, eyes, ears, shoulders, elbows, wrists, hips, knees, ankles)
- Speed: ~20-30ms on iPhone 12+

## Keypoint Indices (COCO Format)

```
0: nose
1: left_eye
2: right_eye
3: left_ear
4: right_ear
5: left_shoulder
6: right_shoulder
7: left_elbow
8: right_elbow
9: left_wrist
10: right_wrist
11: left_hip
12: right_hip
13: left_knee
14: right_knee
15: left_ankle
16: right_ankle
```

## Skeleton Connections

The pose skeleton is drawn with these bone connections:
- Face: nose-eyes, eyes-ears
- Arms: shoulder-elbow-wrist
- Torso: shoulders, hips, shoulder-hip
- Legs: hip-knee-ankle

## ByteTrack Configuration

ByteTrack settings can be adjusted in `ByteTracker.swift`:

```swift
struct Config {
    var trackHighThresh: Float = 0.5      // High confidence threshold
    var trackLowThresh: Float = 0.1       // Low confidence threshold  
    var newTrackThresh: Float = 0.6       // Threshold to create new track
    var matchThresh: Float = 0.8          // IoU threshold for matching
    var trackBuffer: Int = 30             // Frames to keep lost tracks
}
```

## UI Controls

- **Person Button** (bottom left): Toggle detection on/off
- **Bug Button**: Toggle debug overlay (shows raw vs smoothed boxes)
- **Figure Button**: Toggle pose skeleton display

## API Usage

```swift
// Get detected humans with pose
let humans = humanDetectionManager.detectedHumans

for human in humans {
    // Basic info
    print("ID: \(human.trackingID)")
    print("Distance: \(human.formattedDistance ?? "N/A")")
    print("Motion: \(human.motionState)")
    
    // Pose analysis
    if let keypoints = human.poseKeypoints {
        // Check specific keypoint
        if let nose = human.keypoint(named: "nose"), nose.isVisible {
            print("Nose at: \(nose.point)")
        }
        
        // Posture analysis
        if human.isSitting { print("Person is sitting") }
        if human.hasRaisedHands { print("Hands raised!") }
    }
}
```

## Performance Tips

1. **Use yolov8n** (nano) for real-time on mobile
2. **Input size 640x640** is optimal for accuracy/speed balance
3. **Confidence threshold 0.25-0.35** works well for most scenarios
4. **ByteTrack buffer 30 frames** handles brief occlusions

## Troubleshooting

### Models not loading
- Check console for "✅ YOLOv8n..." messages
- Ensure models are in the app bundle (Build Phases > Copy Bundle Resources)
- Try both `.mlpackage` and `.mlmodelc` extensions

### Slow performance
- Reduce input size to 320x320 in `YOLOConfig.fast`
- Increase confidence threshold
- Disable pose estimation if only detection needed

### Tracking ID instability
- Increase `matchThresh` in ByteTracker config
- Increase `trackBuffer` for longer persistence

## Files

- `YOLOv8DetectionProvider.swift` - CoreML inference and output parsing
- `ByteTracker.swift` - Multi-object tracking with ID persistence
- `HumanDetectionConfig.swift` - Data models and configuration
- `HumanDetectionManager.swift` - Main detection coordinator
- `HumanIndicatorRenderer.swift` - UI rendering for boxes and skeleton


