/*
 HumanIndicatorRenderer.swift
 RoomPlanSimple

 Abstract:
 Renders human detection indicators as:
 - 3D AR spheres anchored in the room (preferred)
 - 2D overlay fallback when depth is unavailable
 - Distance display above detected humans

 Defense/Security Demo - Proof of Concept

 Visual Design:
 - Green sphere: Stationary/sitting human (low threat)
 - Red sphere: Moving human (active tracking)
 - Pulsing animation for moving targets
 - Distance display above head
 - Debug overlay mode showing raw vs converted rects
*/

import UIKit
import SceneKit
import ARKit
import simd

// MARK: - Human Indicator Renderer

/// Renders human detection indicators in AR space or as 2D overlay
final class HumanIndicatorRenderer {

    // MARK: - Configuration

    struct IndicatorStyle {
        var stationaryColor: UIColor = UIColor.systemGreen
        var movingColor: UIColor = UIColor.systemRed
        var sphereRadius: CGFloat = 0.15
        var verticalOffset: Float = 0.3
        var showLabels: Bool = true
        var showDistance: Bool = true
        var showPulseAnimation: Bool = true
        var opacity: CGFloat = 0.8

        static let `default` = IndicatorStyle()
        static let minimal = IndicatorStyle(showLabels: false, showDistance: false, showPulseAnimation: false)
    }

    // MARK: - Properties

    private let style: IndicatorStyle
    private var indicatorNodes: [String: SCNNode] = [:]
    private var overlayViews: [String: HumanOverlayView] = [:]

    /// Parent node for all 3D indicators (add to ARSCNView.scene.rootNode)
    let rootNode: SCNNode

    /// Container view for 2D overlays (add to view hierarchy)
    let overlayContainer: UIView

    /// Whether to use 3D rendering (false = 2D fallback)
    var use3DIndicators: Bool = true
    
    /// Debug mode: show raw Vision rects alongside converted rects
    var showDebugOverlay: Bool = false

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

    /// Update indicators for detected humans
    /// - Parameters:
    ///   - humans: Array of detected humans
    ///   - sceneView: ARSCNView for 3D rendering (optional)
    func updateIndicators(
        for humans: [DetectedHuman],
        in sceneView: ARSCNView? = nil
    ) {
        if !humans.isEmpty {
            print("🎯 RENDERING \(humans.count) humans | Container: \(overlayContainer.bounds)")
        }
        
        let currentIDs = Set(humans.map { $0.trackingID })

        // Remove stale indicators
        for trackingID in indicatorNodes.keys {
            if !currentIDs.contains(trackingID) {
                removeIndicator(trackingID: trackingID)
            }
        }
        for trackingID in overlayViews.keys {
            if !currentIDs.contains(trackingID) {
                removeOverlay(trackingID: trackingID)
            }
        }

        // Update or create indicators for each human
        for human in humans {
            if use3DIndicators, let worldPos = human.worldPosition, sceneView != nil {
                update3DIndicator(for: human, at: worldPos)
                removeOverlay(trackingID: human.trackingID)
            } else {
                update2DOverlay(for: human)
                removeIndicator(trackingID: human.trackingID)
            }
        }
    }

    /// Clear all indicators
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

    /// Attach to AR scene and view hierarchy
    func attachTo(sceneView: ARSCNView, containerView: UIView) {
        sceneView.scene.rootNode.addChildNode(rootNode)
        overlayContainer.frame = containerView.bounds
        overlayContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.addSubview(overlayContainer)
    }

    /// Detach from scene and view hierarchy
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
        
        // Use smoothed screen coordinates directly from the detection pipeline
        let screenRect = human.smoothedScreenBoundingBox

        let overlay: HumanOverlayView
        if let existingOverlay = overlayViews[trackingID] {
            overlay = existingOverlay
        } else {
            overlay = HumanOverlayView(style: style, showDebug: showDebugOverlay)
            overlayViews[trackingID] = overlay
            overlayContainer.addSubview(overlay)
        }

        // Update overlay with smoothed rect
        overlay.frame = screenRect
        overlay.configure(for: human, showDebug: showDebugOverlay)
        
        // Debug: show raw rect as well
        if showDebugOverlay {
            overlay.setDebugRects(
                raw: human.screenBoundingBox,
                smoothed: human.smoothedScreenBoundingBox
            )
        }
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

/// 2D overlay view for detected humans with distance display
final class HumanOverlayView: UIView {

    private let style: HumanIndicatorRenderer.IndicatorStyle
    private let borderLayer = CAShapeLayer()
    private let distanceLabel = UILabel()
    private let idLabel = UILabel()
    private let stateIndicator = UIView()
    
    // Debug layers
    private let debugRawLayer = CAShapeLayer()
    private var showDebug: Bool = false

    init(style: HumanIndicatorRenderer.IndicatorStyle, showDebug: Bool = false) {
        self.style = style
        self.showDebug = showDebug
        super.init(frame: .zero)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        backgroundColor = .clear
        clipsToBounds = false

        // Main border
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.lineWidth = 3
        layer.addSublayer(borderLayer)
        
        // Debug raw rect (yellow dashed)
        debugRawLayer.fillColor = UIColor.clear.cgColor
        debugRawLayer.strokeColor = UIColor.yellow.cgColor
        debugRawLayer.lineWidth = 2
        debugRawLayer.lineDashPattern = [4, 4]
        debugRawLayer.isHidden = true
        layer.addSublayer(debugRawLayer)

        // State indicator (corner dot)
        stateIndicator.layer.cornerRadius = 10
        stateIndicator.layer.borderWidth = 2
        stateIndicator.layer.borderColor = UIColor.white.cgColor
        stateIndicator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stateIndicator)

        // Distance label (above the box)
        distanceLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        distanceLabel.textColor = .white
        distanceLabel.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        distanceLabel.textAlignment = .center
        distanceLabel.layer.cornerRadius = 6
        distanceLabel.clipsToBounds = true
        distanceLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(distanceLabel)

        // ID label (bottom)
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

    func configure(for human: DetectedHuman, showDebug: Bool = false) {
        let color: UIColor = human.motionState == .moving ? style.movingColor : style.stationaryColor

        borderLayer.strokeColor = color.cgColor
        stateIndicator.backgroundColor = color
        
        // Update distance label
        if style.showDistance, let distanceStr = human.formattedDistance {
            distanceLabel.text = "  \(distanceStr)  "
            distanceLabel.isHidden = false
        } else {
            distanceLabel.isHidden = true
        }
        
        // Update ID label
        idLabel.text = " \(human.trackingID.suffix(4).uppercased()) "

        // Pulse animation for moving targets
        if human.motionState == .moving && style.showPulseAnimation {
            if layer.animation(forKey: "pulse") == nil {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 1.0
                animation.toValue = 0.6
                animation.duration = 0.5
                animation.autoreverses = true
                animation.repeatCount = .infinity
                layer.add(animation, forKey: "pulse")
            }
        } else {
            layer.removeAnimation(forKey: "pulse")
            layer.opacity = 1.0
        }
        
        debugRawLayer.isHidden = !showDebug
    }
    
    func setDebugRects(raw: CGRect, smoothed: CGRect) {
        // Raw rect is in absolute coordinates, need to convert to local
        let localRaw = CGRect(
            x: raw.origin.x - smoothed.origin.x,
            y: raw.origin.y - smoothed.origin.y,
            width: raw.width,
            height: raw.height
        )
        debugRawLayer.frame = bounds
        let rawPath = UIBezierPath(roundedRect: localRaw.insetBy(dx: 1, dy: 1), cornerRadius: 8)
        debugRawLayer.path = rawPath.cgPath
        debugRawLayer.isHidden = false
    }
}

// MARK: - Human Detection Overlay View

/// Main overlay view that contains the renderer and status display
final class HumanDetectionOverlayView: UIView {

    // MARK: - Properties

    private let renderer: HumanIndicatorRenderer
    private let statusLabel = UILabel()
    private let toggleButton = UIButton(type: .system)
    private let debugButton = UIButton(type: .system)
    private let alertBanner = UIView()
    private let alertLabel = UILabel()
    private var currentHumanCount: Int = 0

    var onToggle: (() -> Void)?
    var onDebugToggle: (() -> Void)?
    var isEnabled: Bool = false {
        didSet { updateToggleAppearance() }
    }
    var debugMode: Bool = false {
        didSet {
            renderer.showDebugOverlay = debugMode
            debugButton.backgroundColor = debugMode ? .systemOrange : UIColor.black.withAlphaComponent(0.5)
        }
    }

    // MARK: - Initialization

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

        // Add overlay container from renderer
        renderer.overlayContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(renderer.overlayContainer)

        // Alert banner at top
        alertBanner.translatesAutoresizingMaskIntoConstraints = false
        alertBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.9)
        alertBanner.layer.cornerRadius = 12
        alertBanner.isHidden = true
        addSubview(alertBanner)
        
        alertLabel.translatesAutoresizingMaskIntoConstraints = false
        alertLabel.font = .systemFont(ofSize: 22, weight: .bold)
        alertLabel.textColor = .white
        alertLabel.textAlignment = .center
        alertBanner.addSubview(alertLabel)

        // Status label
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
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

        NSLayoutConstraint.activate([
            renderer.overlayContainer.topAnchor.constraint(equalTo: topAnchor),
            renderer.overlayContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            renderer.overlayContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            renderer.overlayContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            
            alertBanner.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 10),
            alertBanner.centerXAnchor.constraint(equalTo: centerXAnchor),
            alertBanner.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.9),
            alertBanner.heightAnchor.constraint(equalToConstant: 56),
            
            alertLabel.centerXAnchor.constraint(equalTo: alertBanner.centerXAnchor),
            alertLabel.centerYAnchor.constraint(equalTo: alertBanner.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: alertBanner.bottomAnchor, constant: 10),
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.heightAnchor.constraint(equalToConstant: 32),

            toggleButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            toggleButton.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -100),
            toggleButton.widthAnchor.constraint(equalToConstant: 60),
            toggleButton.heightAnchor.constraint(equalToConstant: 60),
            
            debugButton.leadingAnchor.constraint(equalTo: toggleButton.trailingAnchor, constant: 10),
            debugButton.centerYAnchor.constraint(equalTo: toggleButton.centerYAnchor),
            debugButton.widthAnchor.constraint(equalToConstant: 40),
            debugButton.heightAnchor.constraint(equalToConstant: 40)
        ])

        updateToggleAppearance()
    }

    @objc private func toggleTapped() {
        onToggle?()
    }
    
    @objc private func debugTapped() {
        debugMode.toggle()
        onDebugToggle?()
    }

    private func updateToggleAppearance() {
        let color: UIColor = isEnabled ? .systemGreen : UIColor.black.withAlphaComponent(0.5)
        toggleButton.backgroundColor = color
        statusLabel.isHidden = !isEnabled
        debugButton.isHidden = !isEnabled
    }

    // MARK: - Public API

    func updateStatus(_ text: String) {
        statusLabel.text = "  \(text)  "
        statusLabel.isHidden = !isEnabled
    }

    func updateIndicators(for humans: [DetectedHuman], in sceneView: ARSCNView?) {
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
                self.alertBanner.isHidden = true
                self.alertBanner.alpha = 0
            }
        } else {
            let movingCount = humans.filter { $0.motionState == .moving }.count
            
            if movingCount > 0 {
                alertBanner.backgroundColor = UIColor.systemRed.withAlphaComponent(0.9)
                alertLabel.text = "⚠️ \(humans.count) HUMAN\(humans.count > 1 ? "S" : "") DETECTED"
            } else {
                alertBanner.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.9)
                alertLabel.text = "👤 \(humans.count) HUMAN\(humans.count > 1 ? "S" : "") (STATIONARY)"
            }
            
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
