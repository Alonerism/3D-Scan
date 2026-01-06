//
//  MeasurementDetailViewController.swift
//  RoomPlanSimple
//
//  Shows detailed dimensions for a single room element with a highlighted mini floor plan.
//

import UIKit
import RoomPlan
import simd

@MainActor
final class MeasurementDetailViewController: UIViewController {

    typealias ElementType = MeasurementsViewController.ElementType
    
    private let room: CapturedRoom
    private let elementType: ElementType
    private let elementIndex: Int
    
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private var miniFloorPlanView: MiniFloorPlanView?
    
    private var unit: AppSettings.MeasurementUnit {
        AppSettings.shared.measurementUnit
    }
    
    private var dimHelper: DimensionHelper {
        DimensionHelper(unit: unit)
    }

    init(room: CapturedRoom, elementType: ElementType, elementIndex: Int, title: String) {
        self.room = room
        self.elementType = elementType
        self.elementIndex = elementIndex
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        
        setupUI()
        populateContent()
        
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: .settingsDidChange, object: nil
        )
    }
    
    @objc private func settingsChanged() {
        populateContent()
    }
    
    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        
        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -16),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32)
        ])
    }
    
    private func populateContent() {
        // Clear existing content
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        
        // Add mini floor plan with highlighted element (shown first for visual context)
        let planContainer = createMiniPlanView()
        contentStack.addArrangedSubview(planContainer)
        
        // Add all relevant dimensions using the dimension helper
        addDimensionsCard()
        
        // Add position card for applicable types
        addPositionCard()
    }
    
    private func createMiniPlanView() -> UIView {
        let container = UIView()
        container.backgroundColor = .secondarySystemGroupedBackground
        container.layer.cornerRadius = 12
        container.clipsToBounds = true
        
        let miniPlan = MiniFloorPlanView(room: room, highlightedType: elementType, highlightedIndex: elementIndex)
        miniPlan.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(miniPlan)
        
        let label = UILabel()
        label.text = "📍 Location in Room"
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            
            miniPlan.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            miniPlan.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            miniPlan.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            miniPlan.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            miniPlan.heightAnchor.constraint(equalToConstant: 180)
        ])
        
        self.miniFloorPlanView = miniPlan
        return container
    }
    
    private func addDimensionsCard() {
        let dimensions: simd_float3
        
        switch elementType {
        case .wall:
            guard elementIndex < room.walls.count else { return }
            dimensions = room.walls[elementIndex].dimensions
        case .door:
            guard elementIndex < room.doors.count else { return }
            dimensions = room.doors[elementIndex].dimensions
        case .window:
            guard elementIndex < room.windows.count else { return }
            dimensions = room.windows[elementIndex].dimensions
        case .opening:
            guard elementIndex < room.openings.count else { return }
            dimensions = room.openings[elementIndex].dimensions
        case .object:
            guard elementIndex < room.objects.count else { return }
            dimensions = room.objects[elementIndex].dimensions
        }
        
        let items = dimHelper.detailDimensions(for: elementType, dimensions: dimensions)
        addDimensionCard(title: "📐 Dimensions", items: items)
    }
    
    private func addPositionCard() {
        let transform: simd_float4x4
        let showPosition: Bool
        
        switch elementType {
        case .wall:
            guard elementIndex < room.walls.count else { return }
            transform = room.walls[elementIndex].transform
            showPosition = true
        case .door:
            guard elementIndex < room.doors.count else { return }
            transform = room.doors[elementIndex].transform
            showPosition = true
        case .window:
            guard elementIndex < room.windows.count else { return }
            transform = room.windows[elementIndex].transform
            showPosition = true
        case .opening:
            guard elementIndex < room.openings.count else { return }
            transform = room.openings[elementIndex].transform
            showPosition = false // Less useful for simple openings
        case .object:
            guard elementIndex < room.objects.count else { return }
            transform = room.objects[elementIndex].transform
            showPosition = true
        }
        
        guard showPosition else { return }
        
        let pos = transform.columns.3
        addDimensionCard(title: "🧭 Position", items: [
            ("X (horizontal)", fmt(pos.x)),
            ("Y (from floor)", fmt(pos.y)),
            ("Z (depth)", fmt(pos.z))
        ])
    }
    
    private func addDimensionCard(title: String, items: [(String, String)]) {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 12
        
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        
        // Header
        let header = UILabel()
        header.text = title
        header.font = .systemFont(ofSize: 14, weight: .semibold)
        header.textColor = .secondaryLabel
        
        let headerContainer = UIView()
        headerContainer.addSubview(header)
        header.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            header.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8)
        ])
        stack.addArrangedSubview(headerContainer)
        
        // Rows
        for (index, item) in items.enumerated() {
            let row = createDimensionRow(label: item.0, value: item.1, isLast: index == items.count - 1)
            stack.addArrangedSubview(row)
        }
        
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        
        contentStack.addArrangedSubview(card)
    }
    
    private func createDimensionRow(label: String, value: String, isLast: Bool) -> UIView {
        let container = UIView()
        
        let labelView = UILabel()
        labelView.text = label
        labelView.font = .systemFont(ofSize: 16)
        labelView.textColor = .label
        labelView.translatesAutoresizingMaskIntoConstraints = false
        
        let valueView = UILabel()
        valueView.text = value
        valueView.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        valueView.textColor = .systemBlue
        valueView.textAlignment = .right
        valueView.translatesAutoresizingMaskIntoConstraints = false
        
        container.addSubview(labelView)
        container.addSubview(valueView)
        
        if !isLast {
            let separator = UIView()
            separator.backgroundColor = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(separator)
            
            NSLayoutConstraint.activate([
                separator.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                separator.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                separator.heightAnchor.constraint(equalToConstant: 0.5)
            ])
        }
        
        NSLayoutConstraint.activate([
            labelView.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            labelView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            labelView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            
            valueView.centerYAnchor.constraint(equalTo: labelView.centerYAnchor),
            valueView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            valueView.leadingAnchor.constraint(greaterThanOrEqualTo: labelView.trailingAnchor, constant: 16)
        ])
        
        return container
    }
    
    private func fmt(_ meters: Float) -> String {
        unit.format(meters: meters)
    }
    
    private func fmtArea(_ sqMeters: Float) -> String {
        switch unit {
        case .meters:
            return String(format: "%.2f m²", sqMeters)
        case .feet:
            return String(format: "%.2f ft²", sqMeters * 10.7639)
        }
    }
}

// MARK: - Mini Floor Plan View with Muted Background + Highlighted Item

private class MiniFloorPlanView: UIView {
    
    typealias ElementType = MeasurementsViewController.ElementType
    
    private let room: CapturedRoom
    private let highlightedType: ElementType
    private let highlightedIndex: Int
    
    private var scale: CGFloat = 1.0
    private var offset: CGPoint = .zero
    
    // Colors: muted grays for background, bright accent for highlighted
    private let mutedWallColor = UIColor.systemGray3
    private let mutedFillColor = UIColor.systemGray5
    private let mutedStrokeColor = UIColor.systemGray4
    private let highlightColor = UIColor.systemOrange  // Strong accent
    private let highlightGlowColor = UIColor.systemYellow.withAlphaComponent(0.4)
    
    init(room: CapturedRoom, highlightedType: ElementType, highlightedIndex: Int) {
        self.room = room
        self.highlightedType = highlightedType
        self.highlightedIndex = highlightedIndex
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemGroupedBackground
        layer.cornerRadius = 8
        clipsToBounds = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        calculateTransform()
        setNeedsDisplay()
    }
    
    private func calculateTransform() {
        let bbox = calculateBoundingBox()
        guard bbox.width > 0, bbox.height > 0 else { return }
        
        let padding: CGFloat = 24
        let availableWidth = bounds.width - padding * 2
        let availableHeight = bounds.height - padding * 2
        
        let scaleX = availableWidth / bbox.width
        let scaleY = availableHeight / bbox.height
        scale = min(scaleX, scaleY)
        
        let scaledWidth = bbox.width * scale
        let scaledHeight = bbox.height * scale
        
        offset = CGPoint(
            x: padding + (availableWidth - scaledWidth) / 2 - bbox.minX * scale,
            y: padding + (availableHeight - scaledHeight) / 2 - bbox.minY * scale
        )
    }
    
    private func calculateBoundingBox() -> CGRect {
        var minX: CGFloat = .greatestFiniteMagnitude
        var maxX: CGFloat = -.greatestFiniteMagnitude
        var minY: CGFloat = .greatestFiniteMagnitude
        var maxY: CGFloat = -.greatestFiniteMagnitude
        
        for wall in room.walls {
            let pos = wall.transform.columns.3
            let dim = wall.dimensions
            minX = min(minX, CGFloat(pos.x - dim.x/2))
            maxX = max(maxX, CGFloat(pos.x + dim.x/2))
            minY = min(minY, CGFloat(pos.z - dim.z/2))
            maxY = max(maxY, CGFloat(pos.z + dim.z/2))
        }
        
        for obj in room.objects {
            let pos = obj.transform.columns.3
            let dim = obj.dimensions
            minX = min(minX, CGFloat(pos.x - dim.x/2))
            maxX = max(maxX, CGFloat(pos.x + dim.x/2))
            minY = min(minY, CGFloat(pos.z - dim.z/2))
            maxY = max(maxY, CGFloat(pos.z + dim.z/2))
        }
        
        guard minX != .greatestFiniteMagnitude else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
    
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        
        // PASS 1: Draw everything in muted gray tones (background layer)
        drawMutedFloorPlan(in: context)
        
        // PASS 2: Draw the highlighted item on top with accent color
        drawHighlightedItem(in: context)
    }
    
    private func drawMutedFloorPlan(in context: CGContext) {
        // Walls (muted)
        for (idx, wall) in room.walls.enumerated() {
            if !(highlightedType == .wall && idx == highlightedIndex) {
                drawWallMuted(wall, in: context)
            }
        }
        
        // Doors (muted)
        for (idx, door) in room.doors.enumerated() {
            if !(highlightedType == .door && idx == highlightedIndex) {
                drawSurfaceMuted(door, in: context)
            }
        }
        
        // Windows (muted)
        for (idx, window) in room.windows.enumerated() {
            if !(highlightedType == .window && idx == highlightedIndex) {
                drawSurfaceMuted(window, in: context)
            }
        }
        
        // Openings (muted)
        for (idx, opening) in room.openings.enumerated() {
            if !(highlightedType == .opening && idx == highlightedIndex) {
                drawSurfaceMuted(opening, in: context)
            }
        }
        
        // Objects (muted)
        for (idx, obj) in room.objects.enumerated() {
            let isHighlighted: Bool
            if case .object = highlightedType {
                isHighlighted = idx == highlightedIndex
            } else {
                isHighlighted = false
            }
            if !isHighlighted {
                drawObjectMuted(obj, in: context)
            }
        }
    }
    
    private func drawHighlightedItem(in context: CGContext) {
        switch highlightedType {
        case .wall:
            guard highlightedIndex < room.walls.count else { return }
            drawWallHighlighted(room.walls[highlightedIndex], in: context)
            
        case .door:
            guard highlightedIndex < room.doors.count else { return }
            drawSurfaceHighlighted(room.doors[highlightedIndex], in: context)
            
        case .window:
            guard highlightedIndex < room.windows.count else { return }
            drawSurfaceHighlighted(room.windows[highlightedIndex], in: context)
            
        case .opening:
            guard highlightedIndex < room.openings.count else { return }
            drawSurfaceHighlighted(room.openings[highlightedIndex], in: context)
            
        case .object:
            guard highlightedIndex < room.objects.count else { return }
            drawObjectHighlighted(room.objects[highlightedIndex], in: context)
        }
    }
    
    // MARK: - Muted Drawing (Gray)
    
    private func drawWallMuted(_ wall: CapturedRoom.Surface, in context: CGContext) {
        let pos = wall.transform.columns.3
        let dim = wall.dimensions
        let length = CGFloat(dim.x) * scale
        let centerX = CGFloat(pos.x) * scale + offset.x
        let centerY = CGFloat(pos.z) * scale + offset.y
        let rotation = atan2(wall.transform.columns.0.z, wall.transform.columns.0.x)
        
        context.saveGState()
        context.translateBy(x: centerX, y: centerY)
        context.rotate(by: CGFloat(rotation))
        
        context.setStrokeColor(mutedWallColor.cgColor)
        context.setLineWidth(3)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: -length/2, y: 0))
        context.addLine(to: CGPoint(x: length/2, y: 0))
        context.strokePath()
        
        context.restoreGState()
    }
    
    private func drawSurfaceMuted(_ surface: CapturedRoom.Surface, in context: CGContext) {
        let pos = surface.transform.columns.3
        let dim = surface.dimensions
        
        let rect = CGRect(
            x: CGFloat(pos.x - dim.x/2) * scale + offset.x,
            y: CGFloat(pos.z - dim.z/2) * scale + offset.y,
            width: CGFloat(dim.x) * scale,
            height: max(CGFloat(dim.z) * scale, 3)
        )
        
        context.setFillColor(mutedFillColor.cgColor)
        context.fill(rect)
        context.setStrokeColor(mutedStrokeColor.cgColor)
        context.setLineWidth(1)
        context.stroke(rect)
    }
    
    private func drawObjectMuted(_ obj: CapturedRoom.Object, in context: CGContext) {
        let pos = obj.transform.columns.3
        let dim = obj.dimensions
        
        let rect = CGRect(
            x: CGFloat(pos.x - dim.x/2) * scale + offset.x,
            y: CGFloat(pos.z - dim.z/2) * scale + offset.y,
            width: CGFloat(dim.x) * scale,
            height: CGFloat(dim.z) * scale
        )
        
        context.setFillColor(mutedFillColor.cgColor)
        context.setStrokeColor(mutedStrokeColor.cgColor)
        context.setLineWidth(1)
        
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 3)
        context.addPath(path.cgPath)
        context.drawPath(using: .fillStroke)
    }
    
    // MARK: - Highlighted Drawing (Accent Orange)
    
    private func drawWallHighlighted(_ wall: CapturedRoom.Surface, in context: CGContext) {
        let pos = wall.transform.columns.3
        let dim = wall.dimensions
        let length = CGFloat(dim.x) * scale
        let centerX = CGFloat(pos.x) * scale + offset.x
        let centerY = CGFloat(pos.z) * scale + offset.y
        let rotation = atan2(wall.transform.columns.0.z, wall.transform.columns.0.x)
        
        context.saveGState()
        context.translateBy(x: centerX, y: centerY)
        context.rotate(by: CGFloat(rotation))
        
        // Glow effect first
        context.setStrokeColor(highlightGlowColor.cgColor)
        context.setLineWidth(14)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: -length/2, y: 0))
        context.addLine(to: CGPoint(x: length/2, y: 0))
        context.strokePath()
        
        // Main highlight
        context.setStrokeColor(highlightColor.cgColor)
        context.setLineWidth(6)
        context.move(to: CGPoint(x: -length/2, y: 0))
        context.addLine(to: CGPoint(x: length/2, y: 0))
        context.strokePath()
        
        context.restoreGState()
    }
    
    private func drawSurfaceHighlighted(_ surface: CapturedRoom.Surface, in context: CGContext) {
        let pos = surface.transform.columns.3
        let dim = surface.dimensions
        
        let rect = CGRect(
            x: CGFloat(pos.x - dim.x/2) * scale + offset.x,
            y: CGFloat(pos.z - dim.z/2) * scale + offset.y,
            width: CGFloat(dim.x) * scale,
            height: max(CGFloat(dim.z) * scale, 6)
        )
        
        // Glow
        context.setFillColor(highlightGlowColor.cgColor)
        context.fill(rect.insetBy(dx: -6, dy: -6))
        
        // Fill
        context.setFillColor(highlightColor.withAlphaComponent(0.7).cgColor)
        context.fill(rect)
        
        // Border
        context.setStrokeColor(highlightColor.cgColor)
        context.setLineWidth(2)
        context.stroke(rect)
    }
    
    private func drawObjectHighlighted(_ obj: CapturedRoom.Object, in context: CGContext) {
        let pos = obj.transform.columns.3
        let dim = obj.dimensions
        
        let rect = CGRect(
            x: CGFloat(pos.x - dim.x/2) * scale + offset.x,
            y: CGFloat(pos.z - dim.z/2) * scale + offset.y,
            width: CGFloat(dim.x) * scale,
            height: CGFloat(dim.z) * scale
        )
        
        // Glow
        context.setFillColor(highlightGlowColor.cgColor)
        let glowPath = UIBezierPath(roundedRect: rect.insetBy(dx: -8, dy: -8), cornerRadius: 8)
        context.addPath(glowPath.cgPath)
        context.fillPath()
        
        // Fill
        context.setFillColor(highlightColor.withAlphaComponent(0.6).cgColor)
        context.setStrokeColor(highlightColor.cgColor)
        context.setLineWidth(3)
        
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 4)
        context.addPath(path.cgPath)
        context.drawPath(using: .fillStroke)
    }
}

