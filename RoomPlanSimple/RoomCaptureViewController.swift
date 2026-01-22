/*
See LICENSE folder for this sample's licensing information.

Abstract:
The sample app's main view controller that manages the scanning process.
*/

import UIKit
import RoomPlan
import AudioToolbox
import ARKit

// MARK: - RoomCaptureViewController

@MainActor
class RoomCaptureViewController: UIViewController, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {

    // MARK: - IBOutlets

    @IBOutlet var exportButton: UIButton?
    @IBOutlet var doneButton: UIBarButtonItem?
    @IBOutlet var cancelButton: UIBarButtonItem?

    // MARK: - Private Properties

    private var isScanning: Bool = false
    private var roomCaptureView: RoomCaptureView!
    private var roomCaptureSessionConfig: RoomCaptureSession.Configuration = RoomCaptureSession.Configuration()
    private var finalResults: CapturedRoom?
    private var captureError: Error?

    // Statistics tracking
    private var scanStatistics = ScanStatistics()
    private var lastObjectCount = 0

    // Status UI
    private var statusLabel: UILabel?

    // Debug output panel (temporary)
    private var debugPanel: DebugOutputPanelView?
    private var lastExportedURL: URL?

    // Photo capture
    private let photoCaptureManager = PhotoCaptureManager()
    private var photoButton: UIButton?
    private var photoCountLabel: UILabel?

    // WiFi signal tracking
    private let wifiSignalManager = WiFiSignalManager()
    private var wifiToggleButton: UIButton?
    private var wifiStatusLabel: UILabel?

    // Human detection (Defense/Security PoC)
    private let humanDetectionManager = HumanDetectionManager()
    private var humanOverlayView: HumanDetectionOverlayView?
    private var humanDetectionDisplayLink: CADisplayLink?

    // Export manager (Issue #14 refactoring)
    private lazy var exportManager = RoomExportManager(
        presentingViewController: self,
        sourceView: exportButton
    )

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupRoomCaptureView()
        setupStatusLabel()
        setupDebugPanel()
        setupPhotoButton()
        setupWifiToggle()
        setupHumanDetection()
        HapticFeedbackManager.shared.prepareGenerators()

        // Listen for WiFi permission granted notification
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(wifiTrackingDidEnable),
            name: .wifiTrackingDidEnable,
            object: nil
        )

        #if DEBUG
        // Only log on significant events, not continuously (reduces debug slowdown)
        MemoryMonitor.shared.checkpoint("RoomCaptureViewController loaded")
        #endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        
        #if DEBUG
        let detHasCompiled = Bundle.main.url(forResource: "yolov8n", withExtension: "mlmodelc") != nil
        let poseHasCompiled = Bundle.main.url(forResource: "yolov8n-pose", withExtension: "mlmodelc") != nil
        print("🔎 [ScanScreen] YOLO bundle check (compiled): yolov8n.mlmodelc=\(detHasCompiled) yolov8n-pose.mlmodelc=\(poseHasCompiled)")
        #endif
        
        startSession()
    }

    override func viewWillDisappear(_ flag: Bool) {
        super.viewWillDisappear(flag)
        stopSession()
        cleanupResources()

        // Clear delegates to prevent retain cycles (Issue #15)
        if isBeingDismissed || isMovingFromParent {
            roomCaptureView?.captureSession.delegate = nil
            roomCaptureView?.delegate = nil
        }
    }

    // MARK: - Setup

    private func setupRoomCaptureView() {
        roomCaptureView = RoomCaptureView(frame: view.bounds)
        roomCaptureView.captureSession.delegate = self
        roomCaptureView.delegate = self
        roomCaptureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        view.insertSubview(roomCaptureView, at: 0)
    }

    private func setupStatusLabel() {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: AppConstants.UI.statusLabelFontSize, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        label.backgroundColor = AppConstants.Colors.overlayBackground
        label.layer.cornerRadius = AppConstants.UI.cornerRadius
        label.clipsToBounds = true
        label.isHidden = true

        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AppConstants.UI.statusLabelTopOffset),
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.heightAnchor.constraint(greaterThanOrEqualToConstant: AppConstants.UI.statusLabelMinHeight)
        ])

        statusLabel = label
    }

    private func setupDebugPanel() {
        #if DEBUG
        let panel = DebugOutputPanelView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.onShareTapped = { [weak self] in
            guard let self else { return }
            guard let url = self.lastExportedURL else { return }
            let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activityVC.modalPresentationStyle = .popover
            if let popover = activityVC.popoverPresentationController {
                popover.sourceView = panel
                popover.sourceRect = panel.bounds
            }
            self.present(activityVC, animated: true)
        }

        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            panel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            panel.heightAnchor.constraint(equalToConstant: 210)
        ])

        debugPanel = panel
        debugPanel?.append("Debug panel attached")
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            debugPanel?.append("Documents: \(docs.path)")
        }
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            debugPanel?.append("App Support: \(appSupport.path)")
        }
        #endif
    }

    private func setupPhotoButton() {
        // Camera button for capturing reference photos
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(UIImage(systemName: "camera.fill"), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        button.layer.cornerRadius = 30
        button.addTarget(self, action: #selector(capturePhoto), for: .touchUpInside)

        view.addSubview(button)

        // Photo count badge
        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 12, weight: .bold)
        countLabel.textColor = .white
        countLabel.backgroundColor = .systemBlue
        countLabel.textAlignment = .center
        countLabel.layer.cornerRadius = 10
        countLabel.clipsToBounds = true
        countLabel.isHidden = true

        view.addSubview(countLabel)

        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 60),
            button.heightAnchor.constraint(equalToConstant: 60),

            countLabel.topAnchor.constraint(equalTo: button.topAnchor, constant: -5),
            countLabel.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: 5),
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
            countLabel.heightAnchor.constraint(equalToConstant: 20)
        ])

        photoButton = button
        photoCountLabel = countLabel
    }

    private func setupWifiToggle() {
        // WiFi toggle button (left side)
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(UIImage(systemName: "wifi"), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        button.layer.cornerRadius = 25
        button.addTarget(self, action: #selector(toggleWifi), for: .touchUpInside)

        view.addSubview(button)

        // WiFi status label (shows signal/sample count)
        let statusLabel = UILabel()
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        statusLabel.textAlignment = .center
        statusLabel.layer.cornerRadius = 8
        statusLabel.clipsToBounds = true
        statusLabel.isHidden = true

        view.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 50),
            button.heightAnchor.constraint(equalToConstant: 50),

            statusLabel.topAnchor.constraint(equalTo: button.bottomAnchor, constant: 8),
            statusLabel.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            statusLabel.heightAnchor.constraint(equalToConstant: 20)
        ])

        wifiToggleButton = button
        wifiStatusLabel = statusLabel
        updateWifiButtonState()
    }

    @objc private func toggleWifi() {
        if !wifiSignalManager.isAuthorized {
            // Request permission first
            showWifiPermissionAlert()
            return
        }

        wifiSignalManager.isEnabled.toggle()
        updateWifiButtonState()

        if wifiSignalManager.isEnabled && isScanning {
            wifiSignalManager.startSampling()
        } else {
            wifiSignalManager.stopSampling()
        }

        HapticFeedbackManager.shared.objectDetected()
    }

    private func showWifiPermissionAlert() {
        let alert = UIAlertController(
            title: "WiFi Signal Tracking",
            message: "To track WiFi signal strength during scanning, this app needs location permission. This data is stored locally and not shared.",
            preferredStyle: .alert
        )

        alert.addAction(UIAlertAction(title: "Enable", style: .default) { [weak self] _ in
            self?.wifiSignalManager.requestPermission()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))

        present(alert, animated: true)
    }

    private func updateWifiButtonState() {
        let isOn = wifiSignalManager.isEnabled && wifiSignalManager.isAuthorized

        UIView.animate(withDuration: 0.2) { [weak self] in
            self?.wifiToggleButton?.backgroundColor = isOn
                ? UIColor.systemBlue.withAlphaComponent(0.8)
                : UIColor.black.withAlphaComponent(0.5)
            self?.wifiToggleButton?.setImage(
                UIImage(systemName: isOn ? "wifi" : "wifi.slash"),
                for: .normal
            )
        }

        wifiStatusLabel?.isHidden = !isOn
    }

    private func updateWifiStatus() {
        guard wifiSignalManager.isEnabled else { return }

        let count = wifiSignalManager.sampleCount
        if let rssi = wifiSignalManager.currentRSSI {
            wifiStatusLabel?.text = " \(rssi)dB (\(count)) "
        } else {
            wifiStatusLabel?.text = " \(count) samples "
        }
        wifiStatusLabel?.isHidden = false
    }

    @objc private func wifiTrackingDidEnable() {
        // WiFi permission was granted and tracking is now enabled
        updateWifiButtonState()
        HapticFeedbackManager.shared.scanComplete()

        // Start sampling if we're already scanning
        if isScanning {
            wifiSignalManager.startSampling()
        }
    }

    // MARK: - Human Detection Setup (Defense/Security PoC)

    private func setupHumanDetection() {
        // Create overlay view for human detection indicators
        let overlay = HumanDetectionOverlayView()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        view.bringSubviewToFront(overlay)
        
        #if DEBUG
        print("👁️ setupHumanDetection(): HumanDetectionOverlayView added to RoomCaptureViewController.view")
        #endif

        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        humanOverlayView = overlay

        // Configure toggle callback
        overlay.onToggle = { [weak self] in
            self?.toggleHumanDetection()
        }
        
        // Configure debug toggle callback
        overlay.onDebugToggle = { [weak self] in
            self?.humanDetectionManager.toggleDebugOverlay()
        }
        
        // Configure pose toggle callback
        overlay.onPoseToggle = { [weak self] in
            self?.humanDetectionManager.togglePoseSkeleton()
        }

        // Configure human detection manager callback
        humanDetectionManager.onHumansUpdated = { [weak self] humans in
            guard let self = self else { return }
            // Get image size from current AR frame if available
            var imageSize = CGSize(width: 1920, height: 1080) // Default
            if let arSession = self.roomCaptureView?.captureSession.arSession,
               let frame = arSession.currentFrame {
                let width = CVPixelBufferGetWidth(frame.capturedImage)
                let height = CVPixelBufferGetHeight(frame.capturedImage)
                imageSize = CGSize(width: width, height: height)
            }
            
            self.humanOverlayView?.updateIndicators(
                for: humans,
                in: nil,
                viewSize: self.view.bounds.size,
                imageSize: imageSize
            )
            self.humanOverlayView?.updateStatus(self.humanDetectionManager.summary)
        }
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        humanDetectionManager.setViewSize(view.bounds.size)
    }

    @objc private func toggleHumanDetection() {
        humanDetectionManager.toggle()
        humanOverlayView?.isEnabled = humanDetectionManager.isEnabled

        if humanDetectionManager.isEnabled && isScanning {
            startHumanDetectionLoop()
        } else {
            stopHumanDetectionLoop()
            humanOverlayView?.clearIndicators()
        }

        HapticFeedbackManager.shared.objectDetected()

        #if DEBUG
        debugPanel?.append("Human Detection: \(humanDetectionManager.isEnabled ? "ON" : "OFF")")
        #endif
    }

    /// Start the display link that feeds camera frames to human detection
    private func startHumanDetectionLoop() {
        guard humanDetectionDisplayLink == nil else { return }

        let displayLink = CADisplayLink(target: self, selector: #selector(humanDetectionFrameTick))
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 15)
        displayLink.add(to: .main, forMode: .common)
        humanDetectionDisplayLink = displayLink
    }

    /// Stop the display link
    private func stopHumanDetectionLoop() {
        humanDetectionDisplayLink?.invalidate()
        humanDetectionDisplayLink = nil
    }

    /// Called by display link to process current AR frame
    @objc private func humanDetectionFrameTick() {
        guard humanDetectionManager.isEnabled,
              isScanning else { return }
        
        guard let arSession = roomCaptureView?.captureSession.arSession else {
            print("⚠️ No AR session available")
            return
        }
        
        guard let frame = arSession.currentFrame else {
            print("⚠️ No current frame available")
            return
        }

        humanDetectionManager.processARFrame(frame)
    }

    private func cleanupResources() {
        finalResults = nil
        captureError = nil
        scanStatistics = ScanStatistics()
        lastObjectCount = 0
        photoCaptureManager.clearPhotos()
        photoCaptureManager.stopSession()
        wifiSignalManager.stopSampling()
        wifiSignalManager.clearSamples()

        // Clean up human detection
        stopHumanDetectionLoop()
        humanDetectionManager.stopDetection()
        humanOverlayView?.clearIndicators()
    }

    private func updatePhotoCount() {
        let count = photoCaptureManager.photoCount
        if count > 0 {
            photoCountLabel?.text = " \(count) "
            photoCountLabel?.isHidden = false
        } else {
            photoCountLabel?.isHidden = true
        }
    }

    deinit {
        #if DEBUG
        Task { @MainActor in
            MemoryMonitor.shared.checkpoint("RoomCaptureViewController deinit")
            _ = MemoryMonitor.shared.checkForLeaks(threshold: 20_000_000)
        }
        print("RoomCaptureViewController deallocated")
        #endif
    }

    // MARK: - Status Label

    private func updateStatusLabel(_ text: String, isError: Bool = false) {
        statusLabel?.text = "  \(text)  "
        statusLabel?.backgroundColor = isError
            ? AppConstants.Colors.errorBackground
            : AppConstants.Colors.overlayBackground
        statusLabel?.isHidden = false
    }

    private func hideStatusLabel() {
        UIView.animate(withDuration: AppConstants.UI.animationDuration) { [weak self] in
            self?.statusLabel?.alpha = 0
        } completion: { [weak self] _ in
            self?.statusLabel?.isHidden = true
            self?.statusLabel?.alpha = 1
        }
    }

    // MARK: - Session Management

    private func startSession() {
        isScanning = true
        captureError = nil
        debugPanel?.append("Scan: startSession()")
        roomCaptureView?.captureSession.run(configuration: roomCaptureSessionConfig)
        photoCaptureManager.startSession()

        // Apply default WiFi tracking setting
        if AppSettings.shared.defaultWifiTracking && wifiSignalManager.isAuthorized {
            wifiSignalManager.isEnabled = true
            updateWifiButtonState()
        }

        // Start WiFi sampling if enabled
        if wifiSignalManager.isEnabled && wifiSignalManager.isAuthorized {
            wifiSignalManager.startSampling()
        }

        // Start human detection if enabled
        if humanDetectionManager.isEnabled {
            startHumanDetectionLoop()
        }

        updateNavBar(isScanning: true)
    }

    private func stopSession() {
        isScanning = false
        debugPanel?.append("Scan: stopSession()")
        roomCaptureView?.captureSession.stop()
        photoCaptureManager.stopSession()
        wifiSignalManager.stopSampling()

        // Stop human detection
        stopHumanDetectionLoop()

        updateNavBar(isScanning: false)
    }

    // MARK: - RoomCaptureViewDelegate

    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error = error {
            Task { @MainActor in
                self.captureError = error
            }
        }
        return true
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in
            if let error = error {
                self.captureError = error
                self.showError(RoomCaptureError.processingFailed(underlying: error))
                HapticFeedbackManager.shared.scanError()
                self.debugPanel?.append("Scan: processing failed: \(error.localizedDescription)")
            } else {
                HapticFeedbackManager.shared.scanComplete()
                self.debugPanel?.append("Scan: processing finished (final results received)")
            }
            self.finalResults = processedResult
            self.scanStatistics = ScanStatistics.from(processedResult)
            self.debugPanel?.append(self.debugSummary(for: processedResult, prefix: "Final"))

            // Auto-save if enabled in settings
            if AppSettings.shared.autoSaveScans && error == nil {
                self.performAutoSave(processedResult)
            }
        }
    }

    private func performAutoSave(_ room: CapturedRoom) {
        do {
            let wifiSamples = wifiSignalManager.isEnabled ? wifiSignalManager.collectedSamples : nil
            let savedRoom = try RoomStorageManager.shared.saveRoom(
                room,
                photoManager: photoCaptureManager,
                wifiSamples: wifiSamples
            )
            showAutoSaveConfirmation(savedRoom)
        } catch {
            // Don't show error for auto-save - just log it
            print("Auto-save failed: \(error)")
        }
    }

    private func showAutoSaveConfirmation(_ savedRoom: SavedRoom) {
        let toast = UILabel()
        toast.text = "  Saved: \(savedRoom.name)  "
        toast.font = .systemFont(ofSize: 14, weight: .medium)
        toast.textColor = .white
        toast.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.9)
        toast.layer.cornerRadius = 16
        toast.clipsToBounds = true
        toast.textAlignment = .center
        toast.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toast)

        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 60),
            toast.heightAnchor.constraint(equalToConstant: 32)
        ])

        toast.alpha = 0
        UIView.animate(withDuration: 0.3, animations: {
            toast.alpha = 1
        }) { _ in
            UIView.animate(withDuration: 0.3, delay: 2.0, options: [], animations: {
                toast.alpha = 0
            }) { _ in
                toast.removeFromSuperview()
            }
        }
    }

    // MARK: - RoomCaptureSessionDelegate

    nonisolated func captureSession(_ session: RoomCaptureSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.captureError = error
            HapticFeedbackManager.shared.scanError()
            self.showError(RoomCaptureError.sessionFailed(underlying: error))
            self.updateStatusLabel(AppConstants.Strings.scanningFailed, isError: true)
            self.debugPanel?.append("Scan: session failed: \(error.localizedDescription)")
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let totalObjects = room.walls.count + room.doors.count + room.windows.count + room.objects.count
        let stats = ScanStatistics.from(room)

        // Get approximate position from room center (device is likely near edges during scan)
        let roomCenter = RoomGeometry.getRoomCenter(from: room)

        Task { @MainActor in
            // Haptic feedback when new objects detected
            if totalObjects > self.lastObjectCount {
                HapticFeedbackManager.shared.objectDetected()
                self.lastObjectCount = totalObjects
            }
            self.scanStatistics = stats
            self.debugPanel?.updateLiveCounts(walls: room.walls.count, doors: room.doors.count, windows: room.windows.count, objects: room.objects.count)

            // Update WiFi position tracking (use room center as reference)
            if let center = roomCenter {
                self.wifiSignalManager.updatePosition(center)
            }
            self.updateWifiStatus()
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        Task { @MainActor in
            self.updateStatusLabel(AppConstants.Strings.scanningStarted)
            self.debugPanel?.append("Scan: captureSession didStartWith configuration")
            try? await Task.sleep(nanoseconds: UInt64(AppConstants.UI.statusLabelAutoHideDelay * 1_000_000_000))
            self.hideStatusLabel()
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        Task { @MainActor in
            if let error = error {
                self.captureError = error
                HapticFeedbackManager.shared.scanError()
                self.updateStatusLabel(AppConstants.Strings.scanEndedWithError, isError: true)
                self.debugPanel?.append("Scan: captureSession didEndWith error: \(error.localizedDescription)")
            } else {
                HapticFeedbackManager.shared.scanComplete()
                self.hideStatusLabel()
                self.debugPanel?.append("Scan: captureSession didEndWith (no error)")
            }
        }
    }

    // MARK: - Actions

    @IBAction func doneScanning(_ sender: UIBarButtonItem) {
        if isScanning {
            stopSession()
        } else {
            cancelScanning(sender)
        }
    }

    @IBAction func cancelScanning(_ sender: UIBarButtonItem) {
        navigationController?.dismiss(animated: true)
    }

    @objc private func capturePhoto() {
        guard isScanning, let captureView = roomCaptureView else { return }

        // Visual feedback - flash effect
        photoButton?.alpha = 0.5
        HapticFeedbackManager.shared.objectDetected()

        // Play shutter sound
        AudioServicesPlaySystemSound(1108)  // Camera shutter sound

        // Create flash effect
        let flashView = UIView(frame: view.bounds)
        flashView.backgroundColor = .white
        flashView.alpha = 0
        view.addSubview(flashView)

        UIView.animate(withDuration: 0.1, animations: {
            flashView.alpha = 0.8
        }) { _ in
            UIView.animate(withDuration: 0.2, animations: {
                flashView.alpha = 0
            }) { _ in
                flashView.removeFromSuperview()
            }
        }

        // Capture screenshot of the RoomCaptureView (includes camera + AR overlay)
        let renderer = UIGraphicsImageRenderer(bounds: captureView.bounds)
        let image = renderer.image { context in
            captureView.drawHierarchy(in: captureView.bounds, afterScreenUpdates: false)
        }

        // Save the captured image
        photoCaptureManager.addPhoto(image)

        UIView.animate(withDuration: 0.2) {
            self.photoButton?.alpha = 1.0
        }

        updatePhotoCount()
        showPhotoCapturedFeedback()
    }

    private func showPhotoCapturedFeedback() {
        let feedbackLabel = UILabel()
        feedbackLabel.text = "Photo captured"
        feedbackLabel.font = .systemFont(ofSize: 14, weight: .medium)
        feedbackLabel.textColor = .white
        feedbackLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        feedbackLabel.textAlignment = .center
        feedbackLabel.layer.cornerRadius = 8
        feedbackLabel.clipsToBounds = true
        feedbackLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(feedbackLabel)
        NSLayoutConstraint.activate([
            feedbackLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            feedbackLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -100),
            feedbackLabel.widthAnchor.constraint(equalToConstant: 140),
            feedbackLabel.heightAnchor.constraint(equalToConstant: 32)
        ])

        UIView.animate(withDuration: 0.3, delay: 1.0, options: [], animations: {
            feedbackLabel.alpha = 0
        }) { _ in
            feedbackLabel.removeFromSuperview()
        }
    }

    @IBAction func exportResults(_ sender: UIButton) {
        guard let results = finalResults else {
            showError(RoomCaptureError.noScanData)
            return
        }

        debugPanel?.append("Export: exportResults tapped")
        exportManager.showExportOptions(
            statistics: scanStatistics,
            onFloorPlan: { [weak self] in self?.showFloorPlan() },
            onSave: { [weak self] in self?.saveRoom(results) },
            onExport: { [weak self] format in
                guard let self = self else { return }
                self.debugPanel?.append("Export: selected format \(format.rawValue)")
                self.exportManager.performExport(
                    results: results,
                    format: format,
                    onSuccess: { [weak self] url in
                        guard let self else { return }
                        self.lastExportedURL = url
                        self.debugPanel?.setLastExportPath(url.path)
                        self.debugPanel?.append("Export: wrote file: \(url.path)")
                    },
                    onError: { self.showError($0) }
                )
            }
        )
    }

    // MARK: - Save Room

    private func saveRoom(_ room: CapturedRoom) {
        do {
            let wifiSamples = wifiSignalManager.isEnabled ? wifiSignalManager.collectedSamples : nil
            let savedRoom = try RoomStorageManager.shared.saveRoom(
                room,
                photoManager: photoCaptureManager,
                wifiSamples: wifiSamples
            )
            showSaveSuccess(savedRoom)
            HapticFeedbackManager.shared.scanComplete()
        } catch {
            showError(RoomCaptureError.exportFailed(underlying: error))
        }
    }

    private func showSaveSuccess(_ savedRoom: SavedRoom) {
        let alert = UIAlertController(
            title: "Room Saved",
            message: "\"\(savedRoom.name)\" saved successfully.\n\n\(savedRoom.summary)",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: AppConstants.Strings.okButton, style: .default))
        present(alert, animated: true)
    }

    // MARK: - Floor Plan

    private func showFloorPlan() {
        guard let room = finalResults else {
            showError(RoomCaptureError.noScanData)
            return
        }

        let samples = wifiSignalManager.collectedSamples
        let floorPlanVC = FloorPlanViewController(room: room, wifiSamples: samples)
        let navController = UINavigationController(rootViewController: floorPlanVC)
        navController.modalPresentationStyle = .fullScreen
        present(navController, animated: true)
    }

    private func debugSummary(for room: CapturedRoom, prefix: String) -> String {
        "\(prefix): walls=\(room.walls.count), doors=\(room.doors.count), windows=\(room.windows.count), objects=\(room.objects.count)"
    }

    // MARK: - Error Handling

    private func showError(_ error: RoomCaptureError) {
        let message = [error.errorDescription, error.recoverySuggestion]
            .compactMap { $0 }
            .joined(separator: "\n\n")

        let alert = UIAlertController(title: AppConstants.Strings.errorTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: AppConstants.Strings.okButton, style: .default))

        if case .exportFailed = error {
            alert.addAction(UIAlertAction(title: AppConstants.Strings.tryAgainButton, style: .default) { [weak self] _ in
                if let button = self?.exportButton { self?.exportResults(button) }
            })
        }
        present(alert, animated: true)
    }

    // MARK: - UI State Management

    private func updateNavBar(isScanning: Bool) {
        let tintColor = isScanning ? AppConstants.Colors.activeNavBarTint : AppConstants.Colors.completeNavBarTint
        exportButton?.isHidden = isScanning

        UIView.animate(withDuration: AppConstants.UI.animationDuration) { [weak self] in
            self?.cancelButton?.tintColor = tintColor
            self?.doneButton?.tintColor = tintColor
            self?.exportButton?.alpha = isScanning ? 0.0 : 1.0
        }
    }
}

// MARK: - Debug Output Panel (temporary)

@MainActor
private final class DebugOutputPanelView: UIView {

    var onShareTapped: (() -> Void)?

    private let titleLabel = UILabel()
    private let liveCountsLabel = UILabel()
    private let lastExportPathLabel = UILabel()
    private let textView = UITextView()
    private let shareButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = UIColor.black.withAlphaComponent(0.65)
        layer.cornerRadius = 12
        clipsToBounds = true

        titleLabel.text = "Debug Output (TEMP)"
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .white

        liveCountsLabel.text = "Live: walls=0 doors=0 windows=0 objects=0"
        liveCountsLabel.font = .systemFont(ofSize: 12, weight: .medium)
        liveCountsLabel.textColor = .white

        lastExportPathLabel.text = "Last export: (none)"
        lastExportPathLabel.font = .systemFont(ofSize: 12)
        lastExportPathLabel.textColor = .white
        lastExportPathLabel.numberOfLines = 2

        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        textView.textColor = .white
        textView.font = .systemFont(ofSize: 11)
        textView.text = ""
        textView.layer.cornerRadius = 8
        textView.clipsToBounds = true

        shareButton.setTitle("Share last export", for: .normal)
        shareButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        shareButton.tintColor = .white
        shareButton.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.8)
        shareButton.layer.cornerRadius = 8
        shareButton.isEnabled = false
        shareButton.alpha = 0.5
        shareButton.addTarget(self, action: #selector(didTapShare), for: .touchUpInside)

        clearButton.setTitle("Clear", for: .normal)
        clearButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        clearButton.tintColor = .white
        clearButton.backgroundColor = UIColor.systemGray.withAlphaComponent(0.8)
        clearButton.layer.cornerRadius = 8
        clearButton.addTarget(self, action: #selector(didTapClear), for: .touchUpInside)

        let buttons = UIStackView(arrangedSubviews: [shareButton, clearButton])
        buttons.axis = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually

        let header = UIStackView(arrangedSubviews: [titleLabel, liveCountsLabel, lastExportPathLabel, buttons])
        header.axis = .vertical
        header.spacing = 6

        let root = UIStackView(arrangedSubviews: [header, textView])
        root.axis = .vertical
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false

        addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
    }

    func append(_ message: String) {
        let ts = Self.timestamp()
        let line = "[\(ts)] \(message)\n"
        textView.text = (textView.text ?? "") + line
        let bottom = NSRange(location: max(0, (textView.text as NSString).length - 1), length: 1)
        textView.scrollRangeToVisible(bottom)
    }

    func updateLiveCounts(walls: Int, doors: Int, windows: Int, objects: Int) {
        liveCountsLabel.text = "Live: walls=\(walls) doors=\(doors) windows=\(windows) objects=\(objects)"
    }

    func setLastExportPath(_ path: String) {
        lastExportPathLabel.text = "Last export: \(path)"
        shareButton.isEnabled = true
        shareButton.alpha = 1.0
    }

    @objc private func didTapShare() {
        onShareTapped?()
    }

    @objc private func didTapClear() {
        textView.text = ""
        append("Cleared")
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }
}
