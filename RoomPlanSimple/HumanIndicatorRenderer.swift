/*
 HumanIndicatorRenderer.swift
 RoomPlanSimple

 Abstract:
 Renders human detection indicators including:
 - Bounding boxes with tracking ID
 - Distance display above head
 - Pose skeleton from YOLOv8-pose
 - Motion state (moving = red, stationary = green)

 Defense/Security Demo - Proof of Concept
*/

import UIKit
import SceneKit
import ARKit
import simd

// MARK: - Human Indicator Renderer

final class HumanIndicatorRenderer {

    // MARK: - Configuration

    struct IndicatorStyle {
        var stationaryColor: UIColor = UIColor.systemGreen
        var movingColor: UIColor = UIColor.systemRed
        var skeletonColor: UIColor = UIColor.systemCyan
        var keypointColor: UIColor = UIColor.systemYellow
        var sphereRadius: CGFloat = 0.15
        var verticalOffset: Float = 0.3
        var showLabels: Bool = true
        var showDistance: Bool = true
        var showPoseSkeleton: Bool = true
        var showPulseAnimation: Bool = true
        var opacity: CGFloat = 0.8

        static let `default` = IndicatorStyle()
        static let minimal = IndicatorStyle(showLabels: false, showDistance: false, showPoseSkeleton: false, showPulseAnimation: false)
    }

    // MARK: - Properties

    private var style: IndicatorStyle
    private var indicatorNodes: [String: SCNNode] = [:]
    private var overlayViews: [String: HumanOverlayView] = [:]

    let rootNode: SCNNode
    let overlayContainer: UIView

    var use3DIndicators: Bool = true
    var showDebugOverlay: Bool = false
    var showPoseSkeleton: Bool = false {  // Off by default for cleaner tactical view
        didSet { style.showPoseSkeleton = showPoseSkeleton }
    }
    
    // For coordinate conversion
    var viewSize: CGSize = .zero
    var imageSize: CGSize = .zero

    // MARK: - Initialization

    init(style: IndicatorStyle = .default) {
        self.style = style
        self.rootNode = SCNNode()
        self.rootNode.name = "HumanIndicators"

        self.overlayContainer = UIView()
        self.overlayContainer.isUserInteractionEnabled = false
        self.overlayContainer.backgroundColor = .clear
    }

    // MARK: - Public API

    /// Maximum overlays to prevent memory issues
    private let maxOverlays = 10
    
    func updateIndicators(
        for humans: [DetectedHuman],
        in sceneView: ARSCNView? = nil
    ) {
        let currentIDs = Set(humans.map { $0.trackingID })

        // Remove stale indicators - both by ID and by staleness check
        for trackingID in indicatorNodes.keys where !currentIDs.contains(trackingID) {
            removeIndicator(trackingID: trackingID)
        }
        
        // Remove overlays not in current detection AND stale overlays
        var overlaysToRemove: [String] = []
        for (trackingID, overlay) in overlayViews {
            if !currentIDs.contains(trackingID) || overlay.isStale {
                overlaysToRemove.append(trackingID)
            }
        }
        for trackingID in overlaysToRemove {
            removeOverlay(trackingID: trackingID)
        }

        // Limit number of humans to process (prevent memory explosion)
        let humansToProcess = Array(humans.prefix(maxOverlays))
        
        // Update or create indicators
        for human in humansToProcess {
            if use3DIndicators, let worldPos = human.worldPosition, sceneView != nil {
                update3DIndicator(for: human, at: worldPos)
                removeOverlay(trackingID: human.trackingID)
            } else {
                update2DOverlay(for: human)
                removeIndicator(trackingID: human.trackingID)
            }
        }
        
        // Safety: if we somehow have too many overlays, remove oldest
        while overlayViews.count > maxOverlays {
            if let first = overlayViews.keys.first {
                removeOverlay(trackingID: first)
            }
        }
    }

    func clearAll() {
        for trackingID in indicatorNodes.keys {
            removeIndicator(trackingID: trackingID)
        }
        for trackingID in overlayViews.keys {
            removeOverlay(trackingID: trackingID)
        }
        indicatorNodes.removeAll()
        overlayViews.removeAll()
    }

    func attachTo(sceneView: ARSCNView, containerView: UIView) {
        sceneView.scene.rootNode.addChildNode(rootNode)
        overlayContainer.frame = containerView.bounds
        overlayContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.addSubview(overlayContainer)
    }

    func detach() {
        rootNode.removeFromParentNode()
        overlayContainer.removeFromSuperview()
        clearAll()
    }

    // MARK: - 3D Indicator Rendering

    private func update3DIndicator(for human: DetectedHuman, at position: SIMD3<Float>) {
        let trackingID = human.trackingID

        let node: SCNNode
        if let existingNode = indicatorNodes[trackingID] {
            node = existingNode
        } else {
            node = createIndicatorNode(for: human)
            indicatorNodes[trackingID] = node
            rootNode.addChildNode(node)
        }

        let indicatorPosition = SCNVector3(
            position.x,
            position.y + style.verticalOffset,
            position.z
        )
        node.position = indicatorPosition
        updateNodeAppearance(node, for: human)
    }

    private func createIndicatorNode(for human: DetectedHuman) -> SCNNode {
        let containerNode = SCNNode()
        containerNode.name = "HumanIndicator_\(human.trackingID)"

        let sphere = SCNSphere(radius: style.sphereRadius)
        sphere.segmentCount = 24

        let material = SCNMaterial()
        material.diffuse.contents = colorForState(human.motionState)
        material.emission.contents = colorForState(human.motionState).withAlphaComponent(0.5)
        material.transparency = style.opacity
        material.isDoubleSided = true
        sphere.materials = [material]

        let sphereNode = SCNNode(geometry: sphere)
        sphereNode.name = "Sphere"
        containerNode.addChildNode(sphereNode)

        if style.showLabels {
            let labelNode = createLabelNode(for: human)
            labelNode.position = SCNVector3(0, Float(style.sphereRadius) + 0.1, 0)
            containerNode.addChildNode(labelNode)
        }

        if style.showPulseAnimation && human.motionState == .moving {
            addPulseAnimation(to: sphereNode)
        }

        return containerNode
    }

    private func createLabelNode(for human: DetectedHuman) -> SCNNode {
        let text = SCNText(string: human.trackingID.suffix(4).uppercased(), extrusionDepth: 0.01)
        text.font = UIFont.boldSystemFont(ofSize: 0.08)
        text.alignmentMode = CATextLayerAlignmentMode.center.rawValue
        text.firstMaterial?.diffuse.contents = UIColor.white
        text.firstMaterial?.isDoubleSided = true

        let textNode = SCNNode(geometry: text)
        textNode.scale = SCNVector3(1, 1, 1)

        let (minBound, maxBound) = text.boundingBox
        textNode.pivot = SCNMatrix4MakeTranslation(
            (maxBound.x - minBound.x) / 2,
            minBound.y,
            0
        )

        let billboardConstraint = SCNBillboardConstraint()
        billboardConstraint.freeAxes = [.Y]
        textNode.constraints = [billboardConstraint]

        return textNode
    }

    private func updateNodeAppearance(_ node: SCNNode, for human: DetectedHuman) {
        guard let sphereNode = node.childNode(withName: "Sphere", recursively: true),
              let sphere = sphereNode.geometry as? SCNSphere,
              let material = sphere.firstMaterial else { return }

        let color = colorForState(human.motionState)
        material.diffuse.contents = color
        material.emission.contents = color.withAlphaComponent(0.5)

        if human.motionState == .moving && style.showPulseAnimation {
            if sphereNode.action(forKey: "pulse") == nil {
                addPulseAnimation(to: sphereNode)
            }
        } else {
            sphereNode.removeAction(forKey: "pulse")
            sphereNode.scale = SCNVector3(1, 1, 1)
        }
    }

    private func addPulseAnimation(to node: SCNNode) {
        let scaleUp = SCNAction.scale(to: 1.3, duration: 0.5)
        let scaleDown = SCNAction.scale(to: 1.0, duration: 0.5)
        scaleUp.timingMode = .easeInEaseOut
        scaleDown.timingMode = .easeInEaseOut

        let pulse = SCNAction.sequence([scaleUp, scaleDown])
        let repeatPulse = SCNAction.repeatForever(pulse)

        node.runAction(repeatPulse, forKey: "pulse")
    }

    private func removeIndicator(trackingID: String) {
        if let node = indicatorNodes[trackingID] {
            node.removeAllActions()
            node.removeFromParentNode()
            indicatorNodes.removeValue(forKey: trackingID)
        }
    }

    // MARK: - 2D Overlay Rendering

    private func update2DOverlay(for human: DetectedHuman) {
        let trackingID = human.trackingID
        let screenRect = human.smoothedScreenBoundingBox

        let overlay: HumanOverlayView
        let isNewOverlay: Bool
        
        if let existingOverlay = overlayViews[trackingID] {
            overlay = existingOverlay
            isNewOverlay = false
        } else {
            overlay = HumanOverlayView(style: style)
            overlayViews[trackingID] = overlay
            overlayContainer.addSubview(overlay)
            isNewOverlay = true
        }

        // Use animated frame update (no animation for new overlays)
        overlay.setTargetFrame(screenRect, animated: !isNewOverlay)
        
        overlay.configure(
            for: human,
            showDebug: showDebugOverlay,
            showSkeleton: showPoseSkeleton,
            viewSize: viewSize,
            imageSize: imageSize
        )
    }

    private func removeOverlay(trackingID: String) {
        if let overlay = overlayViews[trackingID] {
            overlay.removeFromSuperview()
            overlayViews.removeValue(forKey: trackingID)
        }
    }

    // MARK: - Helpers

    private func colorForState(_ state: HumanMotionState) -> UIColor {
        switch state {
        case .stationary: return style.stationaryColor
        case .moving: return style.movingColor
        }
    }
}

// MARK: - Human Overlay View (2D)

final class HumanOverlayView: UIView {

    private let style: HumanIndicatorRenderer.IndicatorStyle
    private let borderLayer = CAShapeLayer()
    private let skeletonLayer = CAShapeLayer()
    private let keypointLayers: [CAShapeLayer]
    private let distanceLabel = UILabel()
    private let idLabel = UILabel()
    private let stateIndicator = UIView()
    private let debugRawLayer = CAShapeLayer()
    
    // Animation state
    private var targetFrame: CGRect = .zero
    private var isAnimating: Bool = false
    private var displayLink: CADisplayLink?
    
    // Animation parameters for smooth interpolation
    private let animationSmoothness: CGFloat = 0.25  // Lower = smoother, higher = more responsive

    // Track last update time for stale detection
    private var lastUpdateTime: TimeInterval = 0
    
    init(style: HumanIndicatorRenderer.IndicatorStyle) {
        self.style = style
        self.keypointLayers = (0..<17).map { _ in CAShapeLayer() }
        super.init(frame: .zero)
        setupUI()
        lastUpdateTime = CACurrentMediaTime()
    }
    
    deinit {
        // Clean up any animations
        layer.removeAllAnimations()
        borderLayer.removeAllAnimations()
        skeletonLayer.removeAllAnimations()
    }
    
    /// Set target frame with simple interpolation (no display link to reduce memory)
    func setTargetFrame(_ newFrame: CGRect, animated: Bool = true) {
        lastUpdateTime = CACurrentMediaTime()
        
        if !animated || frame.isEmpty || !bounds.intersects(newFrame) {
            // No animation for first frame, if disabled, or if too far away
            frame = newFrame
        } else {
            // Simple UIView animation (more efficient than CADisplayLink)
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.frame = newFrame
            }
        }
    }
    
    /// Check if this overlay is stale (hasn't been updated recently)
    /// **FIX**: Reduced from 500ms to 150ms to prevent ghost duplicates
    var isStale: Bool {
        return CACurrentMediaTime() - lastUpdateTime > 0.15  // 150ms timeout
    }
    
    override var frame: CGRect {
        didSet {
            // Update layers when frame changes
            setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundColor = .clear
        clipsToBounds = false

        // Border layer
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 3
        layer.addSublayer(borderLayer)
        
        // Skeleton layer (for pose lines)
        skeletonLayer.fillColor = UIColor.clear.cgColor
        skeletonLayer.strokeColor = style.skeletonColor.cgColor
        skeletonLayer.lineWidth = 2
        skeletonLayer.lineCap = .round
        skeletonLayer.isHidden = true
        layer.addSublayer(skeletonLayer)
        
        // Keypoint layers
        for kpLayer in keypointLayers {
            kpLayer.fillColor = style.keypointColor.cgColor
            kpLayer.isHidden = true
            layer.addSublayer(kpLayer)
        }
        
        // Debug layer
        debugRawLayer.fillColor = UIColor.clear.cgColor
        debugRawLayer.strokeColor = UIColor.yellow.cgColor
        debugRawLayer.lineWidth = 2
        debugRawLayer.lineDashPattern = [4, 4]
        debugRawLayer.isHidden = true
        layer.addSublayer(debugRawLayer)

        // State indicator
        stateIndicator.layer.cornerRadius = 10
        stateIndicator.layer.borderWidth = 2
        stateIndicator.layer.borderColor = UIColor.white.cgColor
        stateIndicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stateIndicator)

        // Distance label
        distanceLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        distanceLabel.textColor = .white
        distanceLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        distanceLabel.textAlignment = .center
        distanceLabel.layer.cornerRadius = 6
        distanceLabel.clipsToBounds = true
        distanceLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(distanceLabel)

        // ID label
        idLabel.font = .boldSystemFont(ofSize: 12)
        idLabel.textColor = .white
        idLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        idLabel.textAlignment = .center
        idLabel.layer.cornerRadius = 4
        idLabel.clipsToBounds = true
        idLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(idLabel)

        NSLayoutConstraint.activate([
            stateIndicator.topAnchor.constraint(equalTo: topAnchor, constant: -10),
            stateIndicator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 10),
            stateIndicator.widthAnchor.constraint(equalToConstant: 20),
            stateIndicator.heightAnchor.constraint(equalToConstant: 20),

            distanceLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            distanceLabel.bottomAnchor.constraint(equalTo: topAnchor, constant: -8),
            distanceLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 60),
            distanceLabel.heightAnchor.constraint(equalToConstant: 28),

            idLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            idLabel.topAnchor.constraint(equalTo: bottomAnchor, constant: 4),
            idLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 50)
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.frame = bounds
        let path = UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 8)
        borderLayer.path = path.cgPath
    }

    func configure(
        for human: DetectedHuman,
        showDebug: Bool = false,
        showSkeleton: Bool = true,
        viewSize: CGSize,
        imageSize: CGSize
    ) {
        // Use threat-based coloring instead of just motion
        let color: UIColor = colorForThreatLevel(human.threatLevel)
        
        borderLayer.strokeColor = color.cgColor
        borderLayer.lineWidth = human.threatLevel == .critical ? 4 : 3
        stateIndicator.backgroundColor = color
        
        // Show tactical summary instead of just distance
        let distanceStr = human.formattedDistance ?? ""
        let tacticalInfo = human.tacticalSummary
        distanceLabel.text = "  \(tacticalInfo) \(distanceStr)  "
        distanceLabel.isHidden = false
        
        // Color the label based on threat
        distanceLabel.backgroundColor = color.withAlphaComponent(0.85)
        
        // Show posture + tracking ID
        let postureEmoji = human.tacticalPosture.emoji
        idLabel.text = " \(postureEmoji) #\(human.trackingID.suffix(3).uppercased()) "
        idLabel.backgroundColor = color.withAlphaComponent(0.7)

        // Critical threat pulse animation
        if human.threatLevel >= .high {
            if layer.animation(forKey: "pulse") == nil {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 1.0
                animation.toValue = 0.5
                animation.duration = human.threatLevel == .critical ? 0.3 : 0.5
                animation.autoreverses = true
                animation.repeatCount = .infinity
                layer.add(animation, forKey: "pulse")
            }
        } else {
            layer.removeAnimation(forKey: "pulse")
            layer.opacity = 1.0
        }
        
        // Debug layer
        debugRawLayer.isHidden = !showDebug
        
        // Pose skeleton - only show if explicitly enabled
        if showSkeleton && style.showPoseSkeleton, let keypoints = human.poseKeypoints {
            drawSkeleton(keypoints: keypoints, viewSize: viewSize, imageSize: imageSize)
        } else {
            skeletonLayer.isHidden = true
            keypointLayers.forEach { $0.isHidden = true }
        }
    }
    
    private func colorForThreatLevel(_ level: ThreatLevel) -> UIColor {
        switch level {
        case .low:
            return UIColor.systemGreen
        case .medium:
            return UIColor.systemYellow
        case .high:
            return UIColor.systemOrange
        case .critical:
            return UIColor.systemRed
        }
    }
    
    private func drawSkeleton(keypoints: [DetectedPoseKeypoint], viewSize: CGSize, imageSize: CGSize) {
        guard keypoints.count >= 17 else {
            hideSkeleton()
            return
        }
        
        // Use targetFrame for coordinate calculation if we're animating
        let currentFrame = targetFrame.isEmpty ? frame : targetFrame
        
        // Convert keypoints to local coordinates
        let localPoints: [CGPoint] = keypoints.map { kp in
            let screenPoint = VisionCoordinateConverter.convertKeypointToScreen(
                keypoint: kp,
                viewSize: viewSize,
                imageSize: imageSize
            )
            // Convert to local coordinates (relative to this view's frame)
            return CGPoint(
                x: screenPoint.x - currentFrame.origin.x,
                y: screenPoint.y - currentFrame.origin.y
            )
        }
        
        // Draw skeleton lines with varying opacity based on confidence
        let skeletonPath = UIBezierPath()
        var visibleBones = 0
        
        for (i, j) in DetectedPoseKeypoint.skeleton {
            guard i < keypoints.count && j < keypoints.count else { continue }
            let kp1 = keypoints[i]
            let kp2 = keypoints[j]
            
            // Use a lower threshold for "visible" to show more skeleton
            let minConf: Float = 0.3
            guard kp1.confidence > minConf && kp2.confidence > minConf else { continue }
            
            let p1 = localPoints[i]
            let p2 = localPoints[j]
            
            skeletonPath.move(to: p1)
            skeletonPath.addLine(to: p2)
            visibleBones += 1
        }
        
        if visibleBones > 0 {
            // Animate path change for smoother transitions
            let animation = CABasicAnimation(keyPath: "path")
            animation.duration = 0.08  // Fast but smooth
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.fromValue = skeletonLayer.path
            animation.toValue = skeletonPath.cgPath
            skeletonLayer.add(animation, forKey: "pathAnimation")
            
            skeletonLayer.path = skeletonPath.cgPath
            skeletonLayer.isHidden = false
        } else {
            hideSkeleton()
        }
        
        // Draw keypoints with size based on confidence
        for (i, kp) in keypoints.enumerated() where i < keypointLayers.count {
            let kpLayer = keypointLayers[i]
            
            if kp.confidence > 0.25 {
                let point = localPoints[i]
                // Size varies with confidence (4-8 based on 0.25-1.0 confidence)
                let size: CGFloat = CGFloat(4 + (kp.confidence - 0.25) * 5)
                let rect = CGRect(x: point.x - size/2, y: point.y - size/2, width: size, height: size)
                
                // Fade keypoints smoothly
                let newPath = UIBezierPath(ovalIn: rect).cgPath
                if kpLayer.path != nil && !kpLayer.isHidden {
                    let anim = CABasicAnimation(keyPath: "path")
                    anim.duration = 0.08
                    anim.fromValue = kpLayer.path
                    anim.toValue = newPath
                    kpLayer.add(anim, forKey: "keypointAnim")
                }
                kpLayer.path = newPath
                
                // Opacity based on confidence
                kpLayer.opacity = Float(max(0.5, min(1.0, kp.confidence)))
                kpLayer.isHidden = false
            } else {
                kpLayer.isHidden = true
            }
        }
    }
    
    private func hideSkeleton() {
        // Fade out rather than instant hide
        if !skeletonLayer.isHidden {
            let fadeOut = CABasicAnimation(keyPath: "opacity")
            fadeOut.duration = 0.15
            fadeOut.fromValue = 1.0
            fadeOut.toValue = 0.0
            fadeOut.fillMode = .forwards
            fadeOut.isRemovedOnCompletion = false
            skeletonLayer.add(fadeOut, forKey: "fadeOut")
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.skeletonLayer.isHidden = true
                self?.skeletonLayer.opacity = 1.0
            }
        }
        
        keypointLayers.forEach { $0.isHidden = true }
    }
}

// MARK: - Human Detection Overlay View (Main Container)

final class HumanDetectionOverlayView: UIView {

    private let renderer: HumanIndicatorRenderer
    private let statusLabel = UILabel()
    private let toggleButton = UIButton(type: .system)
    private let debugButton = UIButton(type: .system)
    private let poseButton = UIButton(type: .system)
    private let alertBanner = UIView()
    private let alertLabel = UILabel()
    private var currentHumanCount: Int = 0

    var onToggle: (() -> Void)?
    var onDebugToggle: (() -> Void)?
    var onPoseToggle: (() -> Void)?
    
    var isEnabled: Bool = false {
        didSet { updateToggleAppearance() }
    }
    
    var debugMode: Bool = false {
        didSet {
            renderer.showDebugOverlay = debugMode
            debugButton.backgroundColor = debugMode ? .systemOrange : UIColor.black.withAlphaComponent(0.5)
        }
    }
    
    var showPose: Bool = false {  // Off by default for cleaner tactical view
        didSet {
            renderer.showPoseSkeleton = showPose
            poseButton.backgroundColor = showPose ? .systemCyan : UIColor.black.withAlphaComponent(0.5)
        }
    }

    init(renderer: HumanIndicatorRenderer = HumanIndicatorRenderer()) {
        self.renderer = renderer
        super.init(frame: .zero)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        isUserInteractionEnabled = true
        backgroundColor = .clear
        
        #if DEBUG
        print("👁️ HumanDetectionOverlayView.setupUI()")
        #endif

        renderer.overlayContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(renderer.overlayContainer)

        // Alert banner
        alertBanner.translatesAutoresizingMaskIntoConstraints = false
        alertBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.9)
        alertBanner.layer.cornerRadius = 12
        alertBanner.isHidden = true
        addSubview(alertBanner)
        
        alertLabel.translatesAutoresizingMaskIntoConstraints = false
        alertLabel.font = .systemFont(ofSize: 20, weight: .bold)
        alertLabel.textColor = .white
        alertLabel.textAlignment = .center
        alertBanner.addSubview(alertLabel)

        // Status label
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        statusLabel.textAlignment = .center
        statusLabel.layer.cornerRadius = 10
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true
        addSubview(statusLabel)

        // Toggle button
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.setImage(UIImage(systemName: "person.fill.viewfinder"), for: .normal)
        toggleButton.tintColor = .white
        toggleButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        toggleButton.layer.cornerRadius = 30
        toggleButton.layer.borderWidth = 2
        toggleButton.layer.borderColor = UIColor.white.cgColor
        toggleButton.addTarget(self, action: #selector(toggleTapped), for: .touchUpInside)
        addSubview(toggleButton)
        
        // Debug button
        debugButton.translatesAutoresizingMaskIntoConstraints = false
        debugButton.setImage(UIImage(systemName: "ladybug"), for: .normal)
        debugButton.tintColor = .white
        debugButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        debugButton.layer.cornerRadius = 20
        debugButton.addTarget(self, action: #selector(debugTapped), for: .touchUpInside)
        addSubview(debugButton)
        
        // Pose button (off by default for cleaner tactical view)
        poseButton.translatesAutoresizingMaskIntoConstraints = false
        poseButton.setImage(UIImage(systemName: "figure.stand"), for: .normal)
        poseButton.tintColor = .white
        poseButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)  // Off by default
        poseButton.layer.cornerRadius = 20
        poseButton.addTarget(self, action: #selector(poseTapped), for: .touchUpInside)
        addSubview(poseButton)

        NSLayoutConstraint.activate([
            renderer.overlayContainer.topAnchor.constraint(equalTo: topAnchor),
            renderer.overlayContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            renderer.overlayContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            renderer.overlayContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            
            alertBanner.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            alertBanner.centerXAnchor.constraint(equalTo: centerXAnchor),
            alertBanner.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.9),
            alertBanner.heightAnchor.constraint(equalToConstant: 52),
            
            alertLabel.centerXAnchor.constraint(equalTo: alertBanner.centerXAnchor),
            alertLabel.centerYAnchor.constraint(equalTo: alertBanner.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: alertBanner.bottomAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.heightAnchor.constraint(equalToConstant: 30),

            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            toggleButton.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -100),
            toggleButton.widthAnchor.constraint(equalToConstant: 60),
            toggleButton.heightAnchor.constraint(equalToConstant: 60),
            
            debugButton.leadingAnchor.constraint(equalTo: toggleButton.trailingAnchor, constant: 10),
            debugButton.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),
            debugButton.widthAnchor.constraint(equalToConstant: 40),
            debugButton.heightAnchor.constraint(equalToConstant: 40),
            
            poseButton.leadingAnchor.constraint(equalTo: debugButton.trailingAnchor, constant: 10),
            poseButton.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),
            poseButton.widthAnchor.constraint(equalToConstant: 40),
            poseButton.heightAnchor.constraint(equalToConstant: 40)
        ])

        updateToggleAppearance()
    }

    @objc private func toggleTapped() { onToggle?() }
    @objc private func debugTapped() { 
        debugMode.toggle()
        onDebugToggle?() 
    }
    @objc private func poseTapped() { 
        showPose.toggle()
        onPoseToggle?() 
    }

    private func updateToggleAppearance() {
        let color: UIColor = isEnabled ? .systemGreen : UIColor.black.withAlphaComponent(0.5)
        toggleButton.backgroundColor = color
        statusLabel.isHidden = !isEnabled
        debugButton.isHidden = !isEnabled
        poseButton.isHidden = !isEnabled
    }

    func updateStatus(_ text: String) {
        // Append metrics summary if debug mode is on
        let metricsStr = debugMode ? " | \(TrackingMetrics.shared.summary)" : ""
        statusLabel.text = "  \(text)\(metricsStr)  "
        statusLabel.isHidden = !isEnabled
    }

    func updateIndicators(for humans: [DetectedHuman], in sceneView: ARSCNView?, viewSize: CGSize, imageSize: CGSize) {
        renderer.viewSize = viewSize
        renderer.imageSize = imageSize
        renderer.updateIndicators(for: humans, in: sceneView)
        
        let humanCount = humans.count
        if humanCount != currentHumanCount {
            currentHumanCount = humanCount
            updateAlertBanner(humans: humans)
        }
    }
    
    private func updateAlertBanner(humans: [DetectedHuman]) {
        if humans.isEmpty {
            UIView.animate(withDuration: 0.3) {
                self.alertBanner.alpha = 0
            } completion: { _ in
                self.alertBanner.isHidden = true
            }
        } else {
            // Tactical summary
            let criticalCount = humans.filter { $0.threatLevel == .critical }.count
            let highCount = humans.filter { $0.threatLevel == .high }.count
            let weaponCount = humans.filter { $0.weaponPosture == .possibleRifle }.count
            let standingCount = humans.filter { $0.tacticalPosture == .standing }.count
            let sittingCount = humans.filter { $0.tacticalPosture == .sitting }.count
            
            // Determine banner color based on highest threat
            let maxThreat = humans.map { $0.threatLevel }.max() ?? .low
            
            switch maxThreat {
            case .critical:
                alertBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.95)
            case .high:
                alertBanner.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.95)
            case .medium:
                alertBanner.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.9)
            case .low:
                alertBanner.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.9)
            }
            
            // Build tactical text
            var parts: [String] = []
            parts.append("👤 \(humans.count)")
            
            if criticalCount > 0 {
                parts.append("🔴 \(criticalCount) CRIT")
            }
            if highCount > 0 {
                parts.append("🟠 \(highCount) HIGH")
            }
            if weaponCount > 0 {
                parts.append("⚠️🔫 \(weaponCount)")
            }
            if standingCount > 0 {
                parts.append("🧍 \(standingCount)")
            }
            if sittingCount > 0 {
                parts.append("🪑 \(sittingCount)")
            }
            
            alertLabel.text = parts.joined(separator: " | ")
            
            alertBanner.isHidden = false
            alertBanner.alpha = 0
            UIView.animate(withDuration: 0.3) {
                self.alertBanner.alpha = 1
            }
        }
    }

    func clearIndicators() {
        renderer.clearAll()
        currentHumanCount = 0
        alertBanner.isHidden = true
    }

    var indicatorRootNode: SCNNode {
        renderer.rootNode
    }
}
