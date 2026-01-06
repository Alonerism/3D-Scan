//
//  RoomViewerViewController.swift
//  RoomPlanSimple
//
//  Comprehensive viewer for saved rooms - floor plan, 3D model, photos, WiFi data
//

import UIKit
import RoomPlan
import SceneKit

@MainActor
class RoomViewerViewController: UIViewController {

    // MARK: - Types

    private enum ViewMode: Int {
        case floorPlan = 0
        case model3D = 1
        case photos = 2
        case wifiHeatmap = 3
        case dimensions = 4
        case test3D = 5
    }

    // MARK: - Properties

    private let savedRoom: SavedRoom
    private var wifiSamples: [WiFiSample] = []
    private var currentMode: ViewMode = .floorPlan
    private var floorPlanImage: UIImage?

    // UI Components
    private let segmentedControl = UISegmentedControl(items: [
        L10n.Viewer.Mode.floorPlan.localized,
        L10n.Viewer.Mode.model3D.localized,
        L10n.Viewer.Mode.photos.localized,
        L10n.Viewer.Mode.wifi.localized,
        "Dimensions",
        "3D Test"
    ])
    private let containerView = UIView()


    // MARK: - Initialization

    init(savedRoom: SavedRoom) {
        self.savedRoom = savedRoom
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        loadRoomData()
    }

    // MARK: - Setup

    private func setupUI() {
        title = savedRoom.name
        view.backgroundColor = .systemBackground

        // Navigation buttons
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(dismissView)
        )

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .action,
            target: self,
            action: #selector(shareRoom)
        )

        // Segmented control
        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segmentedControl)

        // Container view
        containerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(containerView)

        NSLayoutConstraint.activate([
            segmentedControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            segmentedControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            segmentedControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            containerView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 8),
            containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func loadRoomData() {
        // Load WiFi samples if available
        self.wifiSamples = RoomStorageManager.shared.loadWiFiSamples(for: savedRoom)

        // Load floor plan image
        self.floorPlanImage = RoomStorageManager.shared.getFloorPlanImage(for: savedRoom)

        // Show floor plan by default
        showFloorPlan()
    }

    // MARK: - Mode Switching

    @objc private func modeChanged() {
        // Remove current view
        children.forEach { $0.removeFromParent(); $0.view.removeFromSuperview() }

        guard let mode = ViewMode(rawValue: segmentedControl.selectedSegmentIndex) else { return }
        currentMode = mode
        
        switch mode {
        case .floorPlan:
            showFloorPlan()
        case .model3D:
            show3DModel()
        case .photos:
            showPhotos()
        case .wifiHeatmap:
            showWiFiHeatmap()
        case .dimensions:
            showDimensions()
        case .test3D:
            show3DTest()
        }
    }

    private func showFloorPlan() {
        guard let image = floorPlanImage else {
            showMessage(L10n.Viewer.noFloorPlan.localized)
            return
        }

        // Create an interactive image view with pinch/pan gestures
        let scrollView = UIScrollView(frame: containerView.bounds)
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.minimumZoomScale = 0.5
        scrollView.maximumZoomScale = 4.0
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = true

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.frame = scrollView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.tag = 100 // Tag for zoom reference

        scrollView.addSubview(imageView)
        containerView.addSubview(scrollView)

        // Add pinch gesture hint
        let hintLabel = UILabel()
        hintLabel.text = L10n.Viewer.floorPlanHint.localized
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.8)
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            hintLabel.bottomAnchor.constraint(equalTo: scrollView.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            hintLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            hintLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -32)
        ])
    }

    private func show3DModel() {

        let sceneView = SCNView(frame: containerView.bounds)
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.backgroundColor = .systemBackground
        sceneView.allowsCameraControl = true
        sceneView.autoenablesDefaultLighting = true
        sceneView.antialiasingMode = .multisampling4X

        // Create a scene from the room (convert USDZ)
        let usdzURL = RoomStorageManager.shared.getUsdzURL(for: savedRoom)
        if let scene = try? SCNScene(url: usdzURL, options: nil) {
            sceneView.scene = scene

            // Add a camera if none exists
            if scene.rootNode.childNodes(passingTest: { node, _ in node.camera != nil }).isEmpty {
                let cameraNode = SCNNode()
                cameraNode.camera = SCNCamera()
                cameraNode.position = SCNVector3(x: 0, y: 2, z: 5)
                cameraNode.look(at: SCNVector3(x: 0, y: 0, z: 0))
                scene.rootNode.addChildNode(cameraNode)
            }
        }

        let vc = UIViewController()
        vc.view = sceneView
        addChild(vc)
        containerView.addSubview(vc.view)
        vc.didMove(toParent: self)


        // Add instructions overlay
        let instructionsLabel = UILabel()
        instructionsLabel.text = L10n.Viewer.model3DHint.localized
        instructionsLabel.font = .systemFont(ofSize: 12)
        instructionsLabel.textColor = .secondaryLabel
        instructionsLabel.textAlignment = .center
        instructionsLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.8)
        instructionsLabel.translatesAutoresizingMaskIntoConstraints = false
        sceneView.addSubview(instructionsLabel)

        NSLayoutConstraint.activate([
            instructionsLabel.bottomAnchor.constraint(equalTo: sceneView.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            instructionsLabel.centerXAnchor.constraint(equalTo: sceneView.centerXAnchor),
            instructionsLabel.widthAnchor.constraint(lessThanOrEqualTo: sceneView.widthAnchor, constant: -32)
        ])
    }

    private func showPhotos() {
        let photos = RoomStorageManager.shared.loadPhotoMetadata(for: savedRoom)

        if photos.isEmpty {
            showMessage(L10n.Viewer.photosPlaceholder.localized)
            return
        }

        let photosVC = PhotoGalleryViewController(
            savedRoom: savedRoom,
            photos: photos
        )

        addChild(photosVC)
        containerView.addSubview(photosVC.view)
        photosVC.view.frame = containerView.bounds
        photosVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        photosVC.didMove(toParent: self)
    }

    private func showWiFiHeatmap() {
        if wifiSamples.isEmpty {
            showMessage(L10n.Viewer.noWifiData.localized)
            return
        }

        // Load floor plan data to display heatmap on floor plan
        guard let floorPlanData = RoomStorageManager.shared.loadFloorPlanData(for: savedRoom) else {
            showMessage(L10n.Viewer.noFloorPlan.localized)
            return
        }

        // Create WiFi heatmap view controller
        let wifiVC = WiFiHeatmapViewController(
            floorPlanData: floorPlanData,
            wifiSamples: wifiSamples,
            roomName: savedRoom.name
        )

        addChild(wifiVC)
        containerView.addSubview(wifiVC.view)
        wifiVC.view.frame = containerView.bounds
        wifiVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wifiVC.didMove(toParent: self)
    }
    
    private func showDimensions() {
        let floorPlanData = RoomStorageManager.shared.loadFloorPlanData(for: savedRoom)
        let vc = SavedRoomMeasurementsViewController(
            savedRoom: savedRoom,
            floorPlanData: floorPlanData,
            wifiSampleCount: wifiSamples.count
        )

        // Embed in a navigation controller so drill-down pushes work.
        let nav = UINavigationController(rootViewController: vc)
        nav.navigationBar.prefersLargeTitles = false

        addChild(nav)
        containerView.addSubview(nav.view)
        nav.view.frame = containerView.bounds
        nav.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        nav.didMove(toParent: self)
    }
    
    private func show3DTest() {
        // Experimental 3D view with coloring
        let sceneView = SCNView(frame: containerView.bounds)
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.backgroundColor = .systemBackground
        sceneView.allowsCameraControl = true
        sceneView.autoenablesDefaultLighting = true
        sceneView.antialiasingMode = .multisampling4X
        
        let usdzURL = RoomStorageManager.shared.getUsdzURL(for: savedRoom)
        if let scene = try? SCNScene(url: usdzURL, options: nil) {
            // Apply semantic coloring to the scene
            applySemanticColoring(to: scene.rootNode)
            
            sceneView.scene = scene
            
            // Add a camera if none exists
            if scene.rootNode.childNodes(passingTest: { node, _ in node.camera != nil }).isEmpty {
                let cameraNode = SCNNode()
                cameraNode.camera = SCNCamera()
                cameraNode.position = SCNVector3(x: 0, y: 5, z: 8)
                cameraNode.look(at: SCNVector3(x: 0, y: 0, z: 0))
                scene.rootNode.addChildNode(cameraNode)
            }
            
            // Add ambient light for better colors
            let ambientLight = SCNNode()
            ambientLight.light = SCNLight()
            ambientLight.light?.type = .ambient
            ambientLight.light?.intensity = 500
            ambientLight.light?.color = UIColor.white
            scene.rootNode.addChildNode(ambientLight)
        }
        
        let vc = UIViewController()
        vc.view = sceneView
        addChild(vc)
        containerView.addSubview(vc.view)
        vc.didMove(toParent: self)
        
        // Add instructions overlay
        let instructionsLabel = UILabel()
        instructionsLabel.text = "🧪 Experimental: 3D with semantic colors\nDrag to rotate, pinch to zoom"
        instructionsLabel.numberOfLines = 0
        instructionsLabel.font = .systemFont(ofSize: 12)
        instructionsLabel.textColor = .secondaryLabel
        instructionsLabel.textAlignment = .center
        instructionsLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.8)
        instructionsLabel.layer.cornerRadius = 8
        instructionsLabel.clipsToBounds = true
        instructionsLabel.translatesAutoresizingMaskIntoConstraints = false
        sceneView.addSubview(instructionsLabel)
        
        NSLayoutConstraint.activate([
            instructionsLabel.bottomAnchor.constraint(equalTo: sceneView.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            instructionsLabel.centerXAnchor.constraint(equalTo: sceneView.centerXAnchor),
            instructionsLabel.widthAnchor.constraint(lessThanOrEqualTo: sceneView.widthAnchor, constant: -32)
        ])
    }
    
    /// Apply semantic colors to 3D model nodes based on their names
    private func applySemanticColoring(to node: SCNNode) {
        let name = (node.name ?? "").lowercased()
        
        // Try to identify the node type and apply color
        var color: UIColor?
        
        if name.contains("wall") {
            color = UIColor.systemGray.withAlphaComponent(0.8)
        } else if name.contains("floor") {
            color = UIColor.systemBrown.withAlphaComponent(0.6)
        } else if name.contains("ceiling") {
            color = UIColor.white.withAlphaComponent(0.5)
        } else if name.contains("door") {
            color = UIColor.systemBrown
        } else if name.contains("window") {
            color = UIColor.systemBlue.withAlphaComponent(0.4)
        } else if name.contains("bed") || name.contains("sofa") || name.contains("chair") {
            color = UIColor.systemPurple.withAlphaComponent(0.7)
        } else if name.contains("table") {
            color = UIColor.systemBrown.withAlphaComponent(0.8)
        } else if name.contains("storage") || name.contains("cabinet") {
            color = UIColor.systemGray
        } else if name.contains("sink") || name.contains("toilet") || name.contains("bathtub") {
            color = UIColor.systemCyan.withAlphaComponent(0.7)
        } else if name.contains("refrigerator") || name.contains("stove") || name.contains("oven") {
            color = UIColor.systemGray2
        } else if name.contains("tv") || name.contains("television") {
            color = UIColor.systemIndigo
        }
        
        // Apply color to geometry if found
        if let color = color, let geometry = node.geometry {
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .physicallyBased
            material.roughness.contents = 0.5
            geometry.materials = [material]
        }
        
        // Recursively apply to children
        for child in node.childNodes {
            applySemanticColoring(to: child)
        }
    }

    private func showMessage(_ message: String) {
        let label = UILabel()
        label.text = message
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.frame = containerView.bounds
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        let vc = UIViewController()
        vc.view.backgroundColor = .systemBackground
        vc.view.addSubview(label)

        addChild(vc)
        containerView.addSubview(vc.view)
        vc.view.frame = containerView.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vc.didMove(toParent: self)
    }

    // MARK: - Actions

    @objc private func dismissView() {
        dismiss(animated: true)
    }

    @objc private func shareRoom() {
        let alert = UIAlertController(
            title: L10n.Export.title.localized,
            message: L10n.Export.chooseExport.localized,
            preferredStyle: .actionSheet
        )

        alert.addAction(UIAlertAction(title: L10n.Export.usdz.localized, style: .default) { [weak self] _ in
            self?.shareUSDZ()
        })

        alert.addAction(UIAlertAction(title: L10n.Export.obj.localized, style: .default) { [weak self] _ in
            self?.shareOBJ()
        })

        alert.addAction(UIAlertAction(title: L10n.Export.stl.localized, style: .default) { [weak self] _ in
            self?.shareSTL()
        })

        alert.addAction(UIAlertAction(title: L10n.Export.dxf.localized, style: .default) { [weak self] _ in
            self?.shareFloorPlanDXF()
        })

        alert.addAction(UIAlertAction(title: L10n.Export.svg.localized, style: .default) { [weak self] _ in
            self?.shareFloorPlanSVG()
        })

        alert.addAction(UIAlertAction(title: L10n.Export.png.localized, style: .default) { [weak self] _ in
            self?.shareFloorPlanPNG()
        })

        alert.addAction(UIAlertAction(title: L10n.Common.cancel.localized, style: .cancel))

        if let popover = alert.popoverPresentationController {
            popover.barButtonItem = navigationItem.rightBarButtonItem
        }

        present(alert, animated: true)
    }

    private func shareUSDZ() {
        let url = RoomStorageManager.shared.getUsdzURL(for: savedRoom)
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activityVC.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(activityVC, animated: true)
    }

    private func shareOBJ() {
        // TODO: Implementation for sharing OBJ format
        showMessage(L10n.Export.error.localized)
    }

    private func shareSTL() {
        // TODO: Implementation for sharing STL format
        showMessage(L10n.Export.error.localized)
    }

    private func shareFloorPlanDXF() {
        // TODO: Implementation for sharing floor plan DXF
        showMessage(L10n.Export.error.localized)
    }

    private func shareFloorPlanSVG() {
        // TODO: Implementation for sharing floor plan SVG
        showMessage(L10n.Export.error.localized)
    }

    private func shareFloorPlanPNG() {
        // TODO: Implementation for sharing floor plan PNG
        guard let image = floorPlanImage else {
            showMessage(L10n.Viewer.noFloorPlan.localized)
            return
        }
        let activityVC = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        activityVC.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(activityVC, animated: true)
    }
}

// MARK: - UIScrollViewDelegate

extension RoomViewerViewController: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return scrollView.viewWithTag(100) // The imageView
    }
}

// MARK: - PhotoGalleryViewController

@MainActor
class PhotoGalleryViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout {

    private let savedRoom: SavedRoom
    private let photos: [PhotoCaptureManager.CapturedPhoto]
    private var collectionView: UICollectionView!
    private let countLabel = UILabel()

    // Thumbnail cache to avoid reloading images
    private var thumbnailCache: [String: UIImage] = [:]

    init(savedRoom: SavedRoom, photos: [PhotoCaptureManager.CapturedPhoto]) {
        self.savedRoom = savedRoom
        self.photos = photos
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        // Collection view layout
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(PhotoCell.self, forCellWithReuseIdentifier: PhotoCell.reuseIdentifier)
        view.addSubview(collectionView)

        // Count label
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.text = "\(photos.count) photo\(photos.count == 1 ? "" : "s") captured during scan"
        countLabel.font = .systemFont(ofSize: 14, weight: .medium)
        countLabel.textColor = .secondaryLabel
        countLabel.textAlignment = .center
        view.addSubview(countLabel)

        NSLayoutConstraint.activate([
            countLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            countLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            countLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            collectionView.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - UICollectionViewDataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        photos.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: PhotoCell.reuseIdentifier, for: indexPath) as! PhotoCell

        let photo = photos[indexPath.item]

        // Check cache first
        if let cachedImage = thumbnailCache[photo.fileName] {
            cell.configure(with: cachedImage, timestamp: photo.formattedTime)
        } else {
            // Load thumbnail asynchronously
            cell.configure(with: nil, timestamp: photo.formattedTime)

            Task { [weak self] in
                guard let self = self else { return }
                if let thumbnail = RoomStorageManager.shared.loadPhotoThumbnail(fileName: photo.fileName, for: self.savedRoom) {
                    self.thumbnailCache[photo.fileName] = thumbnail
                    // Update cell if still visible
                    if let cell = collectionView.cellForItem(at: indexPath) as? PhotoCell {
                        cell.configure(with: thumbnail, timestamp: photo.formattedTime)
                    }
                }
            }
        }

        return cell
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let photo = photos[indexPath.item]
        showFullImage(photo: photo, at: indexPath.item)
    }

    // MARK: - UICollectionViewDelegateFlowLayout

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        // 3 items per row with 4pt spacing
        let spacing: CGFloat = 4
        let inset: CGFloat = 8
        let availableWidth = collectionView.bounds.width - (inset * 2) - (spacing * 2)
        let itemWidth = floor(availableWidth / 3)
        return CGSize(width: itemWidth, height: itemWidth)
    }

    // MARK: - Full Image View

    private func showFullImage(photo: PhotoCaptureManager.CapturedPhoto, at index: Int) {
        let fullImageVC = FullPhotoViewController(
            savedRoom: savedRoom,
            photos: photos,
            currentIndex: index
        )
        let navController = UINavigationController(rootViewController: fullImageVC)
        navController.modalPresentationStyle = .fullScreen
        present(navController, animated: true)
    }
}

// MARK: - PhotoCell

private class PhotoCell: UICollectionViewCell {
    static let reuseIdentifier = "PhotoCell"

    private let imageView = UIImageView()
    private let timestampLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        contentView.backgroundColor = .secondarySystemBackground
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)

        timestampLabel.translatesAutoresizingMaskIntoConstraints = false
        timestampLabel.font = .systemFont(ofSize: 10, weight: .medium)
        timestampLabel.textColor = .white
        timestampLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        timestampLabel.textAlignment = .center
        contentView.addSubview(timestampLabel)

        activityIndicator.translatesAutoresizingMaskIntoConstraints = false
        activityIndicator.hidesWhenStopped = true
        contentView.addSubview(activityIndicator)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            timestampLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            timestampLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            timestampLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            timestampLabel.heightAnchor.constraint(equalToConstant: 18),

            activityIndicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            activityIndicator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    func configure(with image: UIImage?, timestamp: String) {
        timestampLabel.text = " \(timestamp) "

        if let image = image {
            imageView.image = image
            activityIndicator.stopAnimating()
        } else {
            imageView.image = nil
            activityIndicator.startAnimating()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.image = nil
        activityIndicator.stopAnimating()
    }
}

// MARK: - FullPhotoViewController

@MainActor
class FullPhotoViewController: UIViewController, UIScrollViewDelegate {

    private let savedRoom: SavedRoom
    private let photos: [PhotoCaptureManager.CapturedPhoto]
    private var currentIndex: Int

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let pageControl = UIPageControl()
    private let infoLabel = UILabel()

    init(savedRoom: SavedRoom, photos: [PhotoCaptureManager.CapturedPhoto], currentIndex: Int) {
        self.savedRoom = savedRoom
        self.photos = photos
        self.currentIndex = currentIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        loadCurrentPhoto()
        setupGestures()
    }

    private func setupUI() {
        view.backgroundColor = .black
        title = "Photo \(currentIndex + 1) of \(photos.count)"

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(dismissView)
        )

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .action,
            target: self,
            action: #selector(sharePhoto)
        )

        // Scroll view for zoom
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        view.addSubview(scrollView)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        // Page control
        pageControl.translatesAutoresizingMaskIntoConstraints = false
        pageControl.numberOfPages = photos.count
        pageControl.currentPage = currentIndex
        pageControl.pageIndicatorTintColor = .gray
        pageControl.currentPageIndicatorTintColor = .white
        pageControl.addTarget(self, action: #selector(pageControlChanged), for: .valueChanged)
        view.addSubview(pageControl)

        // Info label
        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.font = .systemFont(ofSize: 13)
        infoLabel.textColor = .white
        infoLabel.textAlignment = .center
        infoLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        infoLabel.layer.cornerRadius = 8
        infoLabel.clipsToBounds = true
        view.addSubview(infoLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: pageControl.topAnchor, constant: -8),

            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            pageControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pageControl.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),

            infoLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            infoLabel.bottomAnchor.constraint(equalTo: pageControl.topAnchor, constant: -16),
            infoLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32)
        ])
    }

    private func setupGestures() {
        // Double tap to zoom
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        // Swipe gestures for navigation
        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        view.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        view.addGestureRecognizer(swipeRight)
    }

    private func loadCurrentPhoto() {
        guard currentIndex >= 0 && currentIndex < photos.count else { return }

        let photo = photos[currentIndex]
        title = "Photo \(currentIndex + 1) of \(photos.count)"
        pageControl.currentPage = currentIndex
        infoLabel.text = "  \(photo.formattedTime)  "

        // Load full-size image
        if let image = RoomStorageManager.shared.loadPhoto(fileName: photo.fileName, for: savedRoom) {
            imageView.image = image
        } else {
            imageView.image = UIImage(systemName: "photo")
        }

        // Reset zoom
        scrollView.zoomScale = 1.0
    }

    @objc private func dismissView() {
        dismiss(animated: true)
    }

    @objc private func sharePhoto() {
        let photo = photos[currentIndex]
        if let image = RoomStorageManager.shared.loadPhoto(fileName: photo.fileName, for: savedRoom) {
            let activityVC = UIActivityViewController(activityItems: [image], applicationActivities: nil)
            activityVC.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            present(activityVC, animated: true)
        }
    }

    @objc private func pageControlChanged() {
        currentIndex = pageControl.currentPage
        loadCurrentPhoto()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.0 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let rect = CGRect(x: point.x - 50, y: point.y - 50, width: 100, height: 100)
            scrollView.zoom(to: rect, animated: true)
        }
    }

    @objc private func handleSwipeLeft() {
        if currentIndex < photos.count - 1 {
            currentIndex += 1
            loadCurrentPhoto()
        }
    }

    @objc private func handleSwipeRight() {
        if currentIndex > 0 {
            currentIndex -= 1
            loadCurrentPhoto()
        }
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }
}

// MARK: - WiFiHeatmapViewController

@MainActor
class WiFiHeatmapViewController: UIViewController {

    private let floorPlanView = FloorPlanView()
    private let statsLabel = UILabel()
    private let legendView = UIView()

    private let floorPlanData: FloorPlanData
    private let wifiSamples: [WiFiSample]
    private let roomName: String

    init(floorPlanData: FloorPlanData, wifiSamples: [WiFiSample], roomName: String) {
        self.floorPlanData = floorPlanData
        self.wifiSamples = wifiSamples
        self.roomName = roomName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        configureFloorPlan()
    }

    private func setupUI() {
        view.backgroundColor = .systemBackground

        // Floor plan view
        floorPlanView.translatesAutoresizingMaskIntoConstraints = false
        floorPlanView.showDimensions = false
        floorPlanView.showLabels = false
        floorPlanView.showWifiHeatmap = true
        floorPlanView.showItemLabels = false
        view.addSubview(floorPlanView)

        // Stats label
        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.font = .systemFont(ofSize: 14, weight: .medium)
        statsLabel.textColor = .secondaryLabel
        statsLabel.textAlignment = .center
        statsLabel.numberOfLines = 0
        view.addSubview(statsLabel)

        // Hint label
        let hintLabel = UILabel()
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.text = "Pinch to zoom • Drag to pan • Rotate with two fingers"
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.textAlignment = .center
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            floorPlanView.topAnchor.constraint(equalTo: view.topAnchor),
            floorPlanView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            floorPlanView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            floorPlanView.bottomAnchor.constraint(equalTo: statsLabel.topAnchor, constant: -8),

            statsLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            statsLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            statsLabel.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -8),

            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
    }

    private func configureFloorPlan() {
        // Configure floor plan view with WiFi samples
        floorPlanView.setWifiSamples(wifiSamples)

        // We need to create a dummy CapturedRoom or configure FloorPlanView differently
        // For now, we'll use the floor plan data directly by setting up the view
        // This requires modifying FloorPlanView to accept FloorPlanData directly

        // Update stats
        let summary = wifiSamples.summary
        let qualityDist = wifiSamples.qualityDistribution
        var statsText = "\(roomName)\n\(wifiSamples.count) WiFi measurements\n\(summary)"

        if !qualityDist.isEmpty {
            let excellent = qualityDist[.excellent] ?? 0
            let good = qualityDist[.good] ?? 0
            let fair = qualityDist[.fair] ?? 0
            let poor = qualityDist[.poor] ?? 0
            statsText += "\n🟢 \(excellent) 🟡 \(good) 🟠 \(fair) 🔴 \(poor)"
        }

        statsLabel.text = statsText

        // Configure using FloorPlanData
        configureFloorPlanWithData()
    }

    private func configureFloorPlanWithData() {
        // Configure the floor plan view with the data
        // We need to expose a method to configure FloorPlanView with FloorPlanData
        floorPlanView.configureWithData(floorPlanData, wifiSamples: wifiSamples)
    }
}
