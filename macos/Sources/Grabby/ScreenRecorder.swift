import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Captures a selected display region to H.264 MP4 via ScreenCaptureKit + AVAssetWriter,
/// and optionally converts the finished clip to a looping GIF using native ImageIO.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private var audioSession: AVCaptureSession?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var tempMP4URL: URL?

    private let writerQueue = DispatchQueue(label: "com.kylegrealis.grabby.recorder")
    private var sessionStarted = false
    private var isStopping = false
    private var frameCount = 0

    func start(
        display: FrozenDisplay,
        viewRect: CGRect,
        includeCursor: Bool,
        recordAudio: Bool,
        microphoneID: String? = nil
    ) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == display.displayID }) else {
            throw NSError(domain: "Grabby", code: 10, userInfo: [NSLocalizedDescriptionKey: "Display not found"])
        }

        // Request mic permission only when audio recording is enabled
        var micEnabled = false
        if recordAudio {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .authorized {
                micEnabled = true
            } else if status == .notDetermined {
                micEnabled = await AVCaptureDevice.requestAccess(for: .audio)
            }
        }

        // Exclude Grabby's own windows so the border frame and floating HUD never appear in the recording
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

        // Convert AppKit display-local rect (bottom-left origin, points) to Quartz display-local rect (top-left origin, points)
        let screenH = display.screen.frame.height
        let quartzRect = CGRect(
            x: viewRect.minX.rounded(),
            y: (screenH - viewRect.maxY).rounded(),
            width: viewRect.width.rounded(),
            height: viewRect.height.rounded()
        )

        let scale = min(display.screen.backingScaleFactor, 2.0)
        // H.264 requires even pixel dimensions
        let pixelW = max(16, (Int((quartzRect.width * scale).rounded()) / 2) * 2)
        let pixelH = max(16, (Int((quartzRect.height * scale).rounded()) / 2) * 2)

        // Resolve selected microphone (or system default) for AVCaptureSession.
        // ScreenCaptureKit's .microphone output caused clipping static on mono
        // USB mics (e.g., Shure MV7+), so audio capture uses AVCaptureSession.
        let selectedMic: AVCaptureDevice? = {
            guard micEnabled else { return nil }
            let devices = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external],
                mediaType: .audio,
                position: .unspecified
            ).devices
            if let microphoneID, !microphoneID.isEmpty,
               let match = devices.first(where: { $0.uniqueID == microphoneID }) {
                return match
            }
            return AVCaptureDevice.default(for: .audio)
        }()

        let config = SCStreamConfiguration()
        config.sourceRect = quartzRect
        config.width = pixelW
        config.height = pixelH
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = includeCursor
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 5
        config.scalesToFit = true

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-rec-\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: tempURL)
        self.tempMP4URL = tempURL

        let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        let bitrate = max(2_500_000, min(14_000_000, pixelW * pixelH * 6))
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelW,
            AVVideoHeightKey: pixelH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 30
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true

        let sourceAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: pixelW,
            kCVPixelBufferHeightKey as String: pixelH
        ]
        let pixelAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: sourceAttrs
        )

        guard writer.canAdd(input) else {
            throw NSError(domain: "Grabby", code: 11, userInfo: [NSLocalizedDescriptionKey: "Cannot add video input"])
        }
        writer.add(input)

        var micInput: AVAssetWriterInput?
        var captureSession: AVCaptureSession?
        if micEnabled, let selectedMic {
            let session = AVCaptureSession()
            if let devInput = try? AVCaptureDeviceInput(device: selectedMic),
               session.canAddInput(devInput) {
                session.addInput(devInput)
                let audioOut = AVCaptureAudioDataOutput()
                audioOut.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false
                ]
                audioOut.setSampleBufferDelegate(self, queue: writerQueue)
                if session.canAddOutput(audioOut) {
                    session.addOutput(audioOut)
                    let audioSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 128_000
                    ]
                    let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                    aInput.expectsMediaDataInRealTime = true
                    if writer.canAdd(aInput) {
                        writer.add(aInput)
                        micInput = aInput
                        captureSession = session
                    }
                }
            }
        }
        writer.startWriting()

        self.assetWriter = writer
        self.videoInput = input
        self.audioInput = micInput
        self.audioSession = captureSession
        self.adaptor = pixelAdaptor
        self.sessionStarted = false
        self.isStopping = false
        self.frameCount = 0

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writerQueue)
        self.stream = scStream
        captureSession?.startRunning()
        try await scStream.startCapture()
    }

    func stop(format: RecordingFormat, discard: Bool) async -> URL? {
        writerQueue.sync {
            isStopping = true
        }

        if let session = audioSession {
            session.stopRunning()
            audioSession = nil
        }

        if let scStream = stream {
            try? await scStream.stopCapture()
            stream = nil
        }

        let capturedFrames = writerQueue.sync { frameCount }
        let tempURL = tempMP4URL
        let writer = assetWriter
        let input = videoInput
        let aInput = audioInput

        if let writer, let input {
            let started = writerQueue.sync { sessionStarted }
            if started && writer.status == .writing {
                input.markAsFinished()
                aInput?.markAsFinished()
                await writer.finishWriting()
            } else {
                writer.cancelWriting()
            }
        }

        assetWriter = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        tempMP4URL = nil

        guard !discard, capturedFrames > 0, let tempURL, FileManager.default.fileExists(atPath: tempURL.path) else {
            if let tempURL { try? FileManager.default.removeItem(at: tempURL) }
            return nil
        }

        switch format {
        case .mp4:
            let destURL = CaptureService.shared.nextCaptureURL(ext: "mp4")
            do {
                try FileManager.default.moveItem(at: tempURL, to: destURL)
                return destURL
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                return nil
            }
        case .gif:
            let destURL = CaptureService.shared.nextCaptureURL(ext: "gif")
            let ok = await convertMP4ToGIF(sourceURL: tempURL, destinationURL: destURL, fps: 12, maxWidth: 960)
            try? FileManager.default.removeItem(at: tempURL)
            return ok ? destURL : nil
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard !isStopping,
              sessionStarted,
              CMSampleBufferIsValid(sampleBuffer),
              let aInput = audioInput,
              aInput.isReadyForMoreMediaData else { return }

        // Re-time audio PTS from AVCaptureSession onto SCStream's host clock.
        if let clock = audioSession?.synchronizationClock {
            let hostClock = CMClockGetHostTimeClock()
            let origPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let hostPTS = CMSyncConvertTime(origPTS, from: clock, to: hostClock)
            let duration = CMSampleBufferGetDuration(sampleBuffer)
            var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: hostPTS, decodeTimeStamp: .invalid)
            var retimed: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(
                allocator: kCFAllocatorDefault,
                sampleBuffer: sampleBuffer,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleBufferOut: &retimed
            ) == noErr, let retimed {
                aInput.append(retimed)
                return
            }
        }
        aInput.append(sampleBuffer)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !isStopping, CMSampleBufferIsValid(sampleBuffer) else { return }
        guard type == .screen else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let writer = assetWriter,
              let input = videoInput,
              let adaptor = adaptor,
              writer.status == .writing else {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
        }

        if input.isReadyForMoreMediaData {
            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                frameCount += 1
            }
        }
    }

    private func convertMP4ToGIF(
        sourceURL: URL,
        destinationURL: URL,
        fps: Double,
        maxWidth: CGFloat
    ) async -> Bool {
        let asset = AVURLAsset(url: sourceURL)
        guard let durationCM = try? await asset.load(.duration) else { return false }
        let durationSec = CMTimeGetSeconds(durationCM)
        guard durationSec.isFinite && durationSec > 0.05 else { return false }

        let totalFrames = max(2, min(360, Int((durationSec * fps).rounded())))
        let frameDelay = 1.0 / fps

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)

        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.gif.identifier as CFString,
            totalFrames,
            nil
        ) else {
            return false
        }

        let fileProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime as String: frameDelay
            ]
        ]

        var written = 0
        for idx in 0..<totalFrames {
            let t = CMTime(seconds: Double(idx) * frameDelay, preferredTimescale: 600)
            if let cgImage = try? generator.copyCGImage(at: t, actualTime: nil) {
                CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
                written += 1
            }
        }

        guard written > 0 else { return false }
        return CGImageDestinationFinalize(destination)
    }
}

// MARK: - Recording HUD & Region Outline

final class RecordingHUDModel: ObservableObject {
    @Published var elapsedSeconds: Int = 0
    @Published var isFinalizing: Bool = false
    @Published var format: RecordingFormat = AppPreferences.shared.recordingFormat {
        didSet {
            AppPreferences.shared.recordingFormat = format
        }
    }

    var formattedTime: String {
        let mins = elapsedSeconds / 60
        let secs = elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

final class RecordingSessionController {
    private let recorder = ScreenRecorder()
    private let model = RecordingHUDModel()
    private let onFinished: (URL?) -> Void

    private var borderPanel: NSPanel?
    private var hudPanel: NSPanel?
    private var timer: Timer?
    private var isStopping = false

    init(onFinished: @escaping (URL?) -> Void) {
        self.onFinished = onFinished
    }

    @MainActor
    func start(display: FrozenDisplay, viewRect: CGRect) {
        let globalRect = CGRect(
            x: display.screen.frame.origin.x + viewRect.origin.x,
            y: display.screen.frame.origin.y + viewRect.origin.y,
            width: viewRect.width,
            height: viewRect.height
        )

        showRegionBorder(globalRect: globalRect)
        showFloatingHUD(anchorRect: globalRect, onScreen: display.screen)

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.recorder.start(
                    display: display,
                    viewRect: viewRect,
                    includeCursor: AppPreferences.shared.includeCursor,
                    recordAudio: AppPreferences.shared.recordAudio,
                    microphoneID: AppPreferences.shared.microphoneID
                )
                self.startTimer()
            } catch {
                self.cleanupUI()
                self.onFinished(nil)
            }
        }
    }

    @MainActor
    func stop(discard: Bool = false) {
        guard !isStopping else { return }
        isStopping = true
        timer?.invalidate()
        timer = nil

        if !discard && model.format == .gif {
            model.isFinalizing = true
        }
        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil

        let chosenFormat = model.format
        Task { @MainActor [weak self] in
            guard let self else { return }
            let savedURL = await self.recorder.stop(format: chosenFormat, discard: discard)
            self.cleanupUI()
            self.onFinished(savedURL)
        }
    }

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.model.elapsedSeconds += 1
        }
    }

    private func cleanupUI() {
        timer?.invalidate()
        timer = nil
        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil
        hudPanel?.orderOut(nil)
        hudPanel?.close()
        hudPanel = nil
    }

    private func showRegionBorder(globalRect: CGRect) {
        // Draw 3px outside the capture region so the border never touches captured pixels
        let pad: CGFloat = 4
        let frame = globalRect.insetBy(dx: -pad, dy: -pad)

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        panel.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: frame.size))
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        borderPanel = panel
    }

    private func showFloatingHUD(anchorRect: CGRect, onScreen screen: NSScreen) {
        let hudW: CGFloat = 316
        let hudH: CGFloat = 42

        var x = anchorRect.midX - hudW / 2.0
        var y = anchorRect.minY - hudH - 14
        if y < screen.visibleFrame.minY + 10 {
            y = min(screen.visibleFrame.maxY - hudH - 10, anchorRect.maxY + 14)
        }
        x = min(max(x, screen.visibleFrame.minX + 10), screen.visibleFrame.maxX - hudW - 10)

        let hudRect = CGRect(x: x.rounded(), y: y.rounded(), width: hudW, height: hudH)

        let panel = NSPanel(
            contentRect: hudRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = RecordingHUDView(
            model: model,
            onStop: { [weak self] in Task { @MainActor in self?.stop(discard: false) } },
            onDiscard: { [weak self] in Task { @MainActor in self?.stop(discard: true) } }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: hudRect.size)
        panel.contentView = hosting
        panel.setFrame(hudRect, display: true)
        panel.orderFrontRegardless()
        hudPanel = panel
    }
}

private final class RecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let insetRect = bounds.insetBy(dx: 2, dy: 2)

        ctx.setStrokeColor(NSColor(srgbRed: 0.07, green: 0.07, blue: 0.11, alpha: 0.55).cgColor)
        ctx.setLineWidth(3.0)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(insetRect)

        ctx.setStrokeColor(NSColor(srgbRed: 0.953, green: 0.545, blue: 0.659, alpha: 0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(insetRect)
    }
}

private struct RecordingHUDView: View {
    @ObservedObject var model: RecordingHUDModel
    let onStop: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if model.isFinalizing {
                ProgressView()
                    .controlSize(.small)
                Text("Exporting GIF...")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .fill(Color(red: 0.953, green: 0.545, blue: 0.659))
                    .frame(width: 9, height: 9)

                Text(model.formattedTime)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .fixedSize()

                // Compact MP4 / GIF switcher
                HStack(spacing: 2) {
                    ForEach(RecordingFormat.allCases, id: \.rawValue) { fmt in
                        Button {
                            model.format = fmt
                        } label: {
                            Text(fmt.label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(model.format == fmt
                                              ? Color(red: 0.706, green: 0.588, blue: 0.902)
                                              : Color.white.opacity(0.08))
                                )
                                .foregroundStyle(model.format == fmt ? Color.black : Color.white.opacity(0.8))
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    onStop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(red: 0.953, green: 0.545, blue: 0.659))
                        )
                        .foregroundStyle(Color.black)
                }
                .buttonStyle(.plain)

                Button {
                    onDiscard()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .help("Discard recording")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(Color(red: 0.118, green: 0.118, blue: 0.180).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .stroke(Color(red: 0.706, green: 0.588, blue: 0.902).opacity(0.55), lineWidth: 1)
                )
        )
    }
}

/// Brief non-intrusive toast after saving an MP4 or GIF recording (copies file to clipboard + 1-click Reveal in Finder).
final class RecordingToastController {
    private var panel: NSPanel?

    @MainActor
    func show(savedURL: URL) {
        let w: CGFloat = 310
        let h: CGFloat = 46
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = CGRect(
            x: visible.maxX - w - 18,
            y: visible.maxY - h - 18,
            width: w,
            height: h
        )

        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color(red: 0.651, green: 0.890, blue: 0.631))
            VStack(alignment: .leading, spacing: 1) {
                Text("Saved \(savedURL.pathExtension.uppercased()) (copied)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(savedURL.lastPathComponent)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            Button("Reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                panel.orderOut(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 0.706, green: 0.588, blue: 0.902))
            )
            .foregroundStyle(Color.black)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.118, green: 0.118, blue: 0.180).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(red: 0.706, green: 0.588, blue: 0.902).opacity(0.55), lineWidth: 1)
                )
        )

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: rect.size)
        panel.contentView = hosting
        panel.setFrame(rect, display: true)
        panel.orderFrontRegardless()
        self.panel = panel

        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
            self?.panel?.orderOut(nil)
            self?.panel?.close()
            self?.panel = nil
        }
    }
}
