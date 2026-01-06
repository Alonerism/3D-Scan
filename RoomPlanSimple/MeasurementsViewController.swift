//
//  MeasurementsViewController.swift
//  RoomPlanSimple
//
//  Displays a clean list of measurements for a live CapturedRoom.
//

import UIKit
import RoomPlan
import simd

// MARK: - Dimension Helper

/// Provides smart dimension display strategies for different element types
struct DimensionHelper {
    
    private let unit: AppSettings.MeasurementUnit
    
    init(unit: AppSettings.MeasurementUnit = AppSettings.shared.measurementUnit) {
        self.unit = unit
    }
    
    /// Returns 2-3 most relevant dimensions for thumbnail display
    func thumbnailDimensions(for type: MeasurementsViewController.ElementType, dimensions d: simd_float3) -> (text: String, label: String) {
        switch type {
        case .wall:
            // Walls: Length × Height (most useful)
            return ("\(fmt(d.x)) × \(fmt(d.y))", "L × H")
            
        case .door, .window, .opening:
            // Vertical openings: Width × Height
            return ("\(fmt(d.x)) × \(fmt(d.y))", "W × H")
            
        case .object(let category):
            return thumbnailForObject(category: category, dimensions: d)
        }
    }
    
    /// Returns all meaningful dimensions for detail view
    func detailDimensions(for type: MeasurementsViewController.ElementType, dimensions d: simd_float3) -> [(name: String, value: String)] {
        switch type {
        case .wall:
            var items: [(String, String)] = [
                ("Length", fmt(d.x)),
                ("Height", fmt(d.y))
            ]
            if d.z > 0.01 { // Only show thickness if meaningful
                items.append(("Thickness", fmt(d.z)))
            }
            let area = d.x * d.y
            if area > 0 {
                items.append(("Wall Area", fmtArea(area)))
            }
            return items
            
        case .door, .window:
            var items: [(String, String)] = [
                ("Width", fmt(d.x)),
                ("Height", fmt(d.y))
            ]
            if d.z > 0.01 {
                items.append(("Depth", fmt(d.z)))
            }
            let area = d.x * d.y
            items.append(("Opening Area", fmtArea(area)))
            return items
            
        case .opening:
            return [
                ("Width", fmt(d.x)),
                ("Height", fmt(d.y))
            ]
            
        case .object(let category):
            return detailForObject(category: category, dimensions: d)
        }
    }
    
    // MARK: - Object-Specific Logic
    
    private func thumbnailForObject(category: String, dimensions d: simd_float3) -> (text: String, label: String) {
        let cat = category.lowercased()
        
        // Flat/horizontal items: Length × Width
        if cat.contains("bed") || cat.contains("sofa") || cat.contains("table") || cat.contains("bathtub") || cat.contains("stairs") {
            let length = max(d.x, d.z)
            let width = min(d.x, d.z)
            return ("\(fmt(length)) × \(fmt(width))", "L × W")
        }
        
        // Screens: just width
        if cat.contains("television") || cat.contains("tv") {
            return (fmt(max(d.x, d.z)), "Width")
        }
        
        // Appliances/Storage: W × D × H
        if cat.contains("storage") || cat.contains("refrigerator") || cat.contains("fridge") ||
           cat.contains("oven") || cat.contains("stove") || cat.contains("dishwasher") || cat.contains("washer") {
            return ("\(fmt(d.x)) × \(fmt(d.z)) × \(fmt(d.y))", "W×D×H")
        }
        
        // Small fixtures: W × D
        if cat.contains("chair") || cat.contains("toilet") || cat.contains("sink") {
            return ("\(fmt(d.x)) × \(fmt(d.z))", "W × D")
        }
        
        // Default: show all three if they're meaningful
        if d.y > 0.05 {
            return ("\(fmt(d.x)) × \(fmt(d.z)) × \(fmt(d.y))", "W×D×H")
        }
        return ("\(fmt(d.x)) × \(fmt(d.z))", "W × D")
    }
    
    private func detailForObject(category: String, dimensions d: simd_float3) -> [(String, String)] {
        let cat = category.lowercased()
        var items: [(String, String)] = []
        
        // Orientation-aware naming
        let isFlat = cat.contains("bed") || cat.contains("sofa") || cat.contains("table") || cat.contains("bathtub") || cat.contains("stairs")
        
        if isFlat {
            let length = max(d.x, d.z)
            let width = min(d.x, d.z)
            items.append(("Length", fmt(length)))
            items.append(("Width", fmt(width)))
        } else {
            items.append(("Width", fmt(d.x)))
            items.append(("Depth", fmt(d.z)))
        }
        
        if d.y > 0.01 {
            items.append(("Height", fmt(d.y)))
        }
        
        // Derived measurements
        let footprint = d.x * d.z
        if footprint > 0.01 {
            items.append(("Footprint", fmtArea(footprint)))
        }
        
        let volume = d.x * d.y * d.z
        if volume > 0.001 {
            items.append(("Volume", fmtVolume(volume)))
        }
        
        return items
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
    
    private func fmtVolume(_ cubicMeters: Float) -> String {
        switch unit {
        case .meters:
            return String(format: "%.2f m³", cubicMeters)
        case .feet:
            return String(format: "%.2f ft³", cubicMeters * 35.3147)
        }
    }
}

// MARK: - MeasurementsViewController

@MainActor
final class MeasurementsViewController: UITableViewController {

    /// Element type for identifying items in the room (shared with MeasurementDetailViewController)
    enum ElementType: Equatable {
        case wall, door, window, opening, object(String)
    }

    private enum Section: Int, CaseIterable {
        case room
        case walls
        case openings
        case objects

        var title: String {
            switch self {
            case .room: return "Room Overview"
            case .walls: return "Walls"
            case .openings: return "Doors & Windows"
            case .objects: return "Furniture & Objects"
            }
        }
    }

    private struct Row {
        let title: String
        let detail: String
        let subtitle: String?
        let elementIndex: Int?
        let elementType: ElementType?
    }

    private let room: CapturedRoom
    private let wifiSampleCount: Int?
    private var rowsBySection: [Section: [Row]] = [:]
    
    private var unit: AppSettings.MeasurementUnit {
        AppSettings.shared.measurementUnit
    }
    
    private var dimHelper: DimensionHelper {
        DimensionHelper(unit: unit)
    }

    init(room: CapturedRoom, wifiSampleCount: Int? = nil) {
        self.room = room
        self.wifiSampleCount = wifiSampleCount
        super.init(style: .insetGrouped)
        self.title = "Dimensions"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(dismissSelf)
        )

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: .settingsDidChange, object: nil
        )
        
        rebuildRows()
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }
    
    @objc private func settingsChanged() {
        rebuildRows()
    }

    private func rebuildRows() {
        var map: [Section: [Row]] = [:]

        // Room summary
        let bbox = RoomGeometry.getBoundingBox(from: room)
        var roomRows: [Row] = []
        
        if bbox.width > 0 && bbox.depth > 0 {
            let dimText = "\(fmt(bbox.width)) × \(fmt(bbox.depth))"
            let heightText = bbox.height > 0 ? "Height: \(fmt(bbox.height))" : nil
            roomRows.append(Row(
                title: "Room Size",
                detail: dimText,
                subtitle: heightText,
                elementIndex: nil,
                elementType: nil
            ))
        }

        let stats = ScanStatistics.from(room)
        if stats.floorArea > 0 {
            roomRows.append(Row(
                title: "Floor Area",
                detail: fmtArea(stats.floorArea),
                subtitle: nil,
                elementIndex: nil,
                elementType: nil
            ))
        }
        
        // Counts
        var countsText = "\(room.walls.count) walls"
        if !room.doors.isEmpty { countsText += ", \(room.doors.count) doors" }
        if !room.windows.isEmpty { countsText += ", \(room.windows.count) windows" }
        if !room.objects.isEmpty { countsText += ", \(room.objects.count) objects" }
        roomRows.append(Row(
            title: "Elements",
            detail: countsText,
            subtitle: nil,
            elementIndex: nil,
            elementType: nil
        ))
        
        map[.room] = roomRows

        // Walls - use dimension helper
        map[.walls] = room.walls.enumerated().map { idx, wall in
            let thumb = dimHelper.thumbnailDimensions(for: .wall, dimensions: wall.dimensions)
            return Row(
                title: "Wall \(idx + 1)",
                detail: thumb.text,
                subtitle: thumb.label,
                elementIndex: idx,
                elementType: .wall
            )
        }

        // Openings (doors, windows, openings)
        var openingRows: [Row] = []
        
        for (idx, door) in room.doors.enumerated() {
            let thumb = dimHelper.thumbnailDimensions(for: .door, dimensions: door.dimensions)
            openingRows.append(Row(
                title: "Door \(idx + 1)",
                detail: thumb.text,
                subtitle: thumb.label,
                elementIndex: idx,
                elementType: .door
            ))
        }
        
        for (idx, window) in room.windows.enumerated() {
            let thumb = dimHelper.thumbnailDimensions(for: .window, dimensions: window.dimensions)
            openingRows.append(Row(
                title: "Window \(idx + 1)",
                detail: thumb.text,
                subtitle: thumb.label,
                elementIndex: idx,
                elementType: .window
            ))
        }
        
        for (idx, opening) in room.openings.enumerated() {
            let thumb = dimHelper.thumbnailDimensions(for: .opening, dimensions: opening.dimensions)
            openingRows.append(Row(
                title: "Opening \(idx + 1)",
                detail: thumb.text,
                subtitle: thumb.label,
                elementIndex: idx,
                elementType: .opening
            ))
        }
        
        map[.openings] = openingRows

        // Objects - use dimension helper
        map[.objects] = room.objects.enumerated().map { idx, obj in
            let name = labelFor(category: obj.category)
            let elementType = ElementType.object(String(describing: obj.category))
            let thumb = dimHelper.thumbnailDimensions(for: elementType, dimensions: obj.dimensions)
            
            return Row(
                title: "\(name) \(idx + 1)",
                detail: thumb.text,
                subtitle: thumb.label,
                elementIndex: idx,
                elementType: elementType
            )
        }

        rowsBySection = map
        tableView.reloadData()
    }
    
    private func labelFor(category: CapturedRoom.Object.Category) -> String {
        switch category {
        case .storage: return "Storage"
        case .refrigerator: return "Fridge"
        case .stove: return "Stove"
        case .bed: return "Bed"
        case .sink: return "Sink"
        case .washerDryer: return "Washer"
        case .toilet: return "Toilet"
        case .bathtub: return "Bathtub"
        case .oven: return "Oven"
        case .dishwasher: return "Dishwasher"
        case .table: return "Table"
        case .sofa: return "Sofa"
        case .chair: return "Chair"
        case .fireplace: return "Fireplace"
        case .television: return "TV"
        case .stairs: return "Stairs"
        @unknown default: return "Object"
        }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let section = Section(rawValue: section)!
        return rowsBySection[section]?.count ?? 0
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let s = Section(rawValue: section)!
        let count = rowsBySection[s]?.count ?? 0
        return count > 0 ? s.title : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        
        let section = Section(rawValue: indexPath.section)!
        let row = rowsBySection[section]![indexPath.row]

        var content = cell.defaultContentConfiguration()
        content.text = row.title
        content.secondaryText = row.subtitle
        content.secondaryTextProperties.color = .tertiaryLabel
        content.secondaryTextProperties.font = .systemFont(ofSize: 12)
        cell.contentConfiguration = content

        // Right side detail
        let detailLabel = UILabel()
        detailLabel.text = row.detail
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        detailLabel.textColor = .label
        detailLabel.sizeToFit()
        
        if row.elementIndex != nil {
            // Has detail view - add chevron
            let stack = UIStackView(arrangedSubviews: [detailLabel])
            stack.axis = .horizontal
            stack.spacing = 8
            
            let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
            chevron.tintColor = .tertiaryLabel
            stack.addArrangedSubview(chevron)
            
            cell.accessoryView = stack
            cell.selectionStyle = .default
        } else {
            cell.accessoryView = detailLabel
            cell.selectionStyle = .none
        }
        
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        
        let section = Section(rawValue: indexPath.section)!
        let row = rowsBySection[section]![indexPath.row]
        
        guard let elementIndex = row.elementIndex, let elementType = row.elementType else { return }
        
        let detailVC = MeasurementDetailViewController(
            room: room,
            elementType: elementType,
            elementIndex: elementIndex,
            title: row.title
        )
        navigationController?.pushViewController(detailVC, animated: true)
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

