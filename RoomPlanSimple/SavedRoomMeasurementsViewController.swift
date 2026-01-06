//
//  SavedRoomMeasurementsViewController.swift
//  RoomPlanSimple
//
//  Measurements view for saved rooms using stored FloorPlanData + SavedRoom metadata.
//

import UIKit

@MainActor
final class SavedRoomMeasurementsViewController: UITableViewController {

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
        let elementGlobalIndex: Int?
    }

    private let savedRoom: SavedRoom
    private let floorPlanData: FloorPlanData?
    private let wifiSampleCount: Int?

    private var rowsBySection: [Section: [Row]] = [:]
    
    private var unit: AppSettings.MeasurementUnit {
        AppSettings.shared.measurementUnit
    }

    init(savedRoom: SavedRoom, floorPlanData: FloorPlanData?, wifiSampleCount: Int? = nil) {
        self.savedRoom = savedRoom
        self.floorPlanData = floorPlanData
        self.wifiSampleCount = wifiSampleCount
        super.init(style: .insetGrouped)
        self.title = "Dimensions"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: .settingsDidChange, object: nil
        )
        
        rebuildRows()
    }
    
    @objc private func settingsChanged() {
        rebuildRows()
    }

    private func rebuildRows() {
        var map: [Section: [Row]] = [:]

        // Room summary from metadata
        var roomRows: [Row] = []
        
        if savedRoom.roomWidth > 0 && savedRoom.roomDepth > 0 {
            let dimText = "\(fmt(savedRoom.roomWidth)) × \(fmt(savedRoom.roomDepth))"
            let heightText = savedRoom.roomHeight > 0 ? "Height: \(fmt(savedRoom.roomHeight))" : nil
            roomRows.append(Row(
                title: "Room Size",
                detail: dimText,
                subtitle: heightText,
                elementGlobalIndex: nil
            ))
        }
        
        if savedRoom.floorArea > 0 {
            roomRows.append(Row(
                title: "Floor Area",
                detail: fmtArea(savedRoom.floorArea),
                subtitle: nil,
                elementGlobalIndex: nil
            ))
        }
        
        // Counts
        var countsText = "\(savedRoom.wallCount) walls"
        if savedRoom.doorCount > 0 { countsText += ", \(savedRoom.doorCount) doors" }
        if savedRoom.windowCount > 0 { countsText += ", \(savedRoom.windowCount) windows" }
        if savedRoom.objectCount > 0 { countsText += ", \(savedRoom.objectCount) objects" }
        roomRows.append(Row(
            title: "Elements",
            detail: countsText,
            subtitle: nil,
            elementGlobalIndex: nil
        ))
        
        if wifiSampleCount ?? 0 > 0 {
            roomRows.append(Row(
                title: "WiFi Samples",
                detail: "\(wifiSampleCount ?? 0)",
                subtitle: nil,
                elementGlobalIndex: nil
            ))
        }
        
        map[.room] = roomRows

        // Use FloorPlanData if available
        guard let data = floorPlanData else {
            map[.walls] = []
            map[.openings] = []
            map[.objects] = []
            rowsBySection = map
            tableView.reloadData()
            return
        }

        // Helper to get length from rect
        func lengthAndThickness(from rect: CGRect) -> (length: CGFloat, thickness: CGFloat) {
            let a = abs(rect.width)
            let b = abs(rect.height)
            return (max(a, b), min(a, b))
        }

        // Walls
        let wallPairs: [(global: Int, el: FloorPlanElement)] = data.elements.enumerated().compactMap { (global, el) in
            if case .wall = el.type { return (global: global, el: el) }
            return nil
        }
        map[.walls] = wallPairs.enumerated().map { idx, pair in
            let globalIndex = pair.global
            let w = pair.el
            let lt = lengthAndThickness(from: w.rect)
            let length = Float(lt.length)
            
            return Row(
                title: "Wall \(idx + 1)",
                detail: fmt(length),
                subtitle: "Length",
                elementGlobalIndex: globalIndex
            )
        }

        // Openings
        let openingPairs: [(global: Int, el: FloorPlanElement)] = data.elements.enumerated().compactMap { (global, el) in
            switch el.type {
            case .door, .window, .opening:
                return (global: global, el: el)
            default:
                return nil
            }
        }
        map[.openings] = openingPairs.enumerated().map { idx, pair in
            let globalIndex = pair.global
            let o = pair.el
            let kind: String = {
                switch o.type {
                case .door: return "Door"
                case .window: return "Window"
                case .opening: return "Opening"
                default: return "Opening"
                }
            }()
            
            let lt = lengthAndThickness(from: o.rect)
            let width = Float(lt.length)
            
            return Row(
                title: "\(kind) \(idx + 1)",
                detail: fmt(width),
                subtitle: "Width",
                elementGlobalIndex: globalIndex
            )
        }

        // Objects
        let objects = data.elements.enumerated().compactMap { (globalIndex, e) -> (Int, FloorPlanElement, String)? in
            if case let .object(category) = e.type { return (globalIndex, e, category) }
            return nil
        }
        map[.objects] = objects.enumerated().map { idx, triple in
            let globalIndex = triple.0
            let el = triple.1
            let rect = el.rect
            let category = triple.2
            let label = el.label ?? category.capitalized
            
            let width = Float(abs(rect.width))
            let depth = Float(abs(rect.height))
            
            return Row(
                title: "\(label) \(idx + 1)",
                detail: "\(fmt(width)) × \(fmt(depth))",
                subtitle: "Footprint (W × D)",
                elementGlobalIndex: globalIndex
            )
        }

        rowsBySection = map
        tableView.reloadData()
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

        let detailLabel = UILabel()
        detailLabel.text = row.detail
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        detailLabel.textColor = .label
        detailLabel.sizeToFit()
        if let _ = row.elementGlobalIndex {
            // Drill-down available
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

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        guard let data = floorPlanData else { return }
        let section = Section(rawValue: indexPath.section)!
        let row = rowsBySection[section]![indexPath.row]
        guard let globalIndex = row.elementGlobalIndex else { return }
        guard globalIndex >= 0 && globalIndex < data.elements.count else { return }

        let detailVC = SavedMeasurementDetailViewController(
            title: row.title,
            floorPlanData: data,
            highlightedElementIndex: globalIndex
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

