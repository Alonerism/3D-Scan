//
//  SavedMeasurementDetailViewController.swift
//  RoomPlanSimple
//
//  Detail view for a saved element (FloorPlanData-backed), including a muted plan preview
//  with the selected element highlighted.
//

import UIKit

@MainActor
final class SavedMeasurementDetailViewController: UIViewController {

    private let floorPlanData: FloorPlanData
    private let highlightedElementIndex: Int

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private var unit: AppSettings.MeasurementUnit {
        AppSettings.shared.measurementUnit
    }

    init(title: String, floorPlanData: FloorPlanData, highlightedElementIndex: Int) {
        self.floorPlanData = floorPlanData
        self.highlightedElementIndex = highlightedElementIndex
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
        rebuild()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: .settingsDidChange,
            object: nil
        )
    }

    @objc private func settingsChanged() {
        rebuild()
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

    private func rebuild() {
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        // Muted plan preview with highlight
        contentStack.addArrangedSubview(makePlanCard())

        // Dimensions card
        contentStack.addArrangedSubview(makeDimensionsCard())
    }

    private func makePlanCard() -> UIView {
        let container = UIView()
        container.backgroundColor = .secondarySystemGroupedBackground
        container.layer.cornerRadius = 12
        container.clipsToBounds = true

        let label = UILabel()
        label.text = "📍 Location in Room"
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)

        let plan = SavedMiniFloorPlanView(
            floorPlanData: floorPlanData,
            highlightedElementIndex: highlightedElementIndex
        )
        plan.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(plan)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),

            plan.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            plan.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            plan.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            plan.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            plan.heightAnchor.constraint(equalToConstant: 200)
        ])

        return container
    }

    private func makeDimensionsCard() -> UIView {
        let element = floorPlanData.elements[highlightedElementIndex]
        let items = allDimsForDetail(element: element)

        return makeCard(title: "📐 Dimensions", items: items)
    }

    // MARK: - Dimension logic (saved)

    private func allDimsForDetail(element: FloorPlanElement) -> [(String, String)] {
        var out: [(String, String)] = []

        // 3D dims if present (newer saves)
        if let d = element.dimensions3D {
            // Note: For surfaces in RoomPlan: x=length/width, y=height, z=thickness/depth
            switch element.type {
            case .wall:
                out.append(("Length", fmt(d.x)))
                out.append(("Height", fmt(d.y)))
                if d.z > 0.01 { out.append(("Thickness", fmt(d.z))) }
            case .door, .window, .opening:
                out.append(("Width", fmt(d.x)))
                out.append(("Height", fmt(d.y)))
                if d.z > 0.01 { out.append(("Depth", fmt(d.z))) }
            case .object:
                out.append(("Width", fmt(d.x)))
                out.append(("Depth", fmt(d.z)))
                if d.y > 0.01 { out.append(("Height", fmt(d.y))) }
            }
        } else {
            // Fallback to 2D rect (older saves)
            let w = Float(abs(element.rect.width))
            let h = Float(abs(element.rect.height))

            switch element.type {
            case .wall:
                let length = max(w, h)
                let thickness = min(w, h)
                out.append(("Length", fmt(length)))
                if thickness > 0.01 { out.append(("Thickness (2D)", fmt(thickness))) }
                out.append(("Height", "Not saved"))
            case .door, .window, .opening:
                let width = max(w, h)
                out.append(("Width", fmt(width)))
                out.append(("Height", "Not saved"))
            case .object:
                out.append(("Width", fmt(w)))
                out.append(("Depth", fmt(h)))
                out.append(("Height", "Not saved"))
            }
        }

        // Derived
        let footprint = Float(abs(element.rect.width * element.rect.height))
        if footprint > 0.0001, case .object = element.type {
            out.append(("Footprint", fmtArea(footprint)))
        }

        // Metadata
        if let label = element.label, !label.isEmpty {
            out.append(("Label", label))
        }
        out.append(("Rotation", String(format: "%.1f°", element.rotation * 180 / .pi)))

        return out
    }

    // MARK: - UI helpers

    private func makeCard(title: String, items: [(String, String)]) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 12

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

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

        for (idx, item) in items.enumerated() {
            stack.addArrangedSubview(makeRow(label: item.0, value: item.1, isLast: idx == items.count - 1))
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])

        return card
    }

    private func makeRow(label: String, value: String, isLast: Bool) -> UIView {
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

    // MARK: - Formatting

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

// MARK: - Saved 2D preview (muted + highlight)

private final class SavedMiniFloorPlanView: UIView {

    private let data: FloorPlanData
    private let highlightedIndex: Int

    private var scale: CGFloat = 1.0
    private var offset: CGPoint = .zero

    // Cache base layer to keep redraw cheap
    private var cachedBaseImage: UIImage?
    private var cachedBaseKey: String?

    private let mutedFill = UIColor.systemGray5
    private let mutedStroke = UIColor.systemGray3
    private let highlight = UIColor.systemOrange
    private let highlightGlow = UIColor.systemYellow.withAlphaComponent(0.35)

    init(floorPlanData: FloorPlanData, highlightedElementIndex: Int) {
        self.data = floorPlanData
        self.highlightedIndex = highlightedElementIndex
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
        // Invalidate cache if size changed
        cachedBaseImage = nil
        cachedBaseKey = nil
        setNeedsDisplay()
    }

    private func calculateTransform() {
        let bbox = data.boundingBox
        guard bbox.width > 0, bbox.height > 0 else { return }

        let padding: CGFloat = 24
        let availableWidth = bounds.width - padding * 2
        let availableHeight = bounds.height - padding * 2
        guard availableWidth > 0, availableHeight > 0 else { return }

        let scaleX = availableWidth / (bbox.width * FloorPlanConfig.metersToPoints)
        let scaleY = availableHeight / (bbox.height * FloorPlanConfig.metersToPoints)
        scale = min(scaleX, scaleY)

        let scaledWidth = bbox.width * FloorPlanConfig.metersToPoints * scale
        let scaledHeight = bbox.height * FloorPlanConfig.metersToPoints * scale

        offset = CGPoint(
            x: padding + (availableWidth - scaledWidth) / 2 - bbox.minX * FloorPlanConfig.metersToPoints * scale,
            y: padding + (availableHeight - scaledHeight) / 2 - bbox.minY * FloorPlanConfig.metersToPoints * scale
        )
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let key = "\(Int(bounds.width))x\(Int(bounds.height))-\(data.elements.count)-\(data.boundingBox.debugDescription)"
        if cachedBaseImage == nil || cachedBaseKey != key {
            cachedBaseKey = key
            cachedBaseImage = renderBaseLayer()
        }

        cachedBaseImage?.draw(in: bounds)
        drawHighlight(in: ctx)
    }

    private func renderBaseLayer() -> UIImage? {
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        return renderer.image { _ in
            guard let ctx = UIGraphicsGetCurrentContext() else { return }

            for (idx, el) in data.elements.enumerated() {
                if idx == highlightedIndex { continue }
                drawElement(el, in: ctx, fill: mutedFill, stroke: mutedStroke, strokeWidth: 1)
            }
        }
    }

    private func drawHighlight(in ctx: CGContext) {
        guard highlightedIndex >= 0, highlightedIndex < data.elements.count else { return }
        let el = data.elements[highlightedIndex]

        // Glow behind
        drawElement(el, in: ctx, fill: highlightGlow, stroke: highlightGlow, strokeWidth: 10, glowInset: -6)
        // Main
        drawElement(el, in: ctx, fill: highlight.withAlphaComponent(0.6), stroke: highlight, strokeWidth: 3)
    }

    private func drawElement(
        _ el: FloorPlanElement,
        in ctx: CGContext,
        fill: UIColor,
        stroke: UIColor,
        strokeWidth: CGFloat,
        glowInset: CGFloat = 0
    ) {
        let transformedRect = CGRect(
            x: el.rect.origin.x * FloorPlanConfig.metersToPoints * scale + offset.x,
            y: el.rect.origin.y * FloorPlanConfig.metersToPoints * scale + offset.y,
            width: el.rect.width * FloorPlanConfig.metersToPoints * scale,
            height: el.rect.height * FloorPlanConfig.metersToPoints * scale
        )

        ctx.saveGState()

        let center = CGPoint(x: transformedRect.midX, y: transformedRect.midY)
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: el.rotation)
        ctx.translateBy(x: -center.x, y: -center.y)

        var r = transformedRect.insetBy(dx: glowInset, dy: glowInset)

        // Walls look better as lines
        if case .wall = el.type {
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(max(strokeWidth, 4))
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: r.minX, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        // Other elements as rects
        if r.width < 2 { r.size.width = 2 }
        if r.height < 2 { r.size.height = 2 }

        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(strokeWidth)

        let path = UIBezierPath(roundedRect: r, cornerRadius: 4)
        ctx.addPath(path.cgPath)
        ctx.drawPath(using: .fillStroke)

        ctx.restoreGState()
    }
}







