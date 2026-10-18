import AVFoundation
import FluidAudio
import Foundation
import os

/// Keeps one loaded Parakeet Unified streaming manager alive between dictations (local patch).
///
/// Loading the CoreML bundles is ~0.2 s warm but ~20 s once macOS has evicted its compiled-model
/// cache (seen after an overnight sleep). Sessions borrow the warm manager and return it reset,
/// instead of loading and releasing models every recording. One borrower at a time: an
/// overlapping session gets a private manager, loaded and released the old way.
actor ParakeetUnifiedStreamingManagerCache {
    static let shared = ParakeetUnifiedStreamingManagerCache()

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "FluidAudioUnifiedStreaming")
    private var loadTask: Task<StreamingUnifiedAsrManager, Error>?
    private var isLeased = false

    /// Borrow the shared manager, loading it on first use. Returns nil when it is already lent out.
    func checkout() async throws -> StreamingUnifiedAsrManager? {
        guard !isLeased else { return nil }
        isLeased = true
        do {
            let manager = try await loadedManager()
            try await manager.reset()
            return manager
        } catch {
            isLeased = false
            throw error
        }
    }

    /// Return a borrowed manager, reset for the next session with its models kept loaded.
    func checkin(_ manager: StreamingUnifiedAsrManager) async {
        await manager.setPartialTranscriptCallback { _ in }
        try? await manager.reset()
        isLeased = false
    }

    /// Load the shared manager and run one second of silence through it, so the encoder is
    /// resident before the next dictation. Skipped while a session is using it.
    func warm() async {
        guard !isLeased else { return }
        isLeased = true
        defer { isLeased = false }
        let start = Date()
        do {
            let manager = try await loadedManager()
            if let silence = AVAudioPCMBuffer(
                pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!,
                frameCapacity: 16_000
            ) {
                silence.frameLength = 16_000
                try await manager.appendAudio(silence)
                _ = try await manager.finish()
            }
            try await manager.reset()
            logger.notice(
                "Parakeet Unified streaming warm completed elapsed=\(Date().timeIntervalSince(start), format: .fixed(precision: 3), privacy: .public)s"
            )
        } catch {
            logger.error("❌ Parakeet Unified streaming warm failed: \(error, privacy: .public)")
        }
    }

    private func loadedManager() async throws -> StreamingUnifiedAsrManager {
        if let loadTask {
            return try await loadTask.value
        }
        let task = Task {
            let manager = StreamingUnifiedAsrManager(
                config: FluidAudioModelManager.parakeetUnifiedStreamingConfig,
                encoderPrecision: FluidAudioModelManager.parakeetUnifiedPrecision
            )
            try await manager.loadModels(from: FluidAudioModelManager.parakeetUnifiedCacheDirectory())
            return manager
        }
        loadTask = task
        do {
            return try await task.value
        } catch {
            loadTask = nil
            throw error
        }
    }
}

/// True streaming provider backed by FluidAudio's Parakeet Unified manager.
final class FluidAudioUnifiedStreamingProvider: StreamingTranscriptionProvider {
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "FluidAudioUnifiedStreaming")
    private var manager: StreamingUnifiedAsrManager?
    private var isSharedManager = false
    private var eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation?

    private(set) var transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>

    init() {
        var continuation: AsyncStream<StreamingTranscriptionEvent>.Continuation!
        transcriptionEvents = AsyncStream { continuation = $0 }
        eventsContinuation = continuation
    }

    deinit {
        eventsContinuation?.finish()
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        let start = Date()
        let manager: StreamingUnifiedAsrManager
        if let shared = try await ParakeetUnifiedStreamingManagerCache.shared.checkout() {
            manager = shared
            isSharedManager = true
        } else {
            manager = StreamingUnifiedAsrManager(
                config: FluidAudioModelManager.parakeetUnifiedStreamingConfig,
                encoderPrecision: FluidAudioModelManager.parakeetUnifiedPrecision
            )
            try await manager.loadModels(from: FluidAudioModelManager.parakeetUnifiedCacheDirectory())
            isSharedManager = false
        }
        let continuation = eventsContinuation
        await manager.setPartialTranscriptCallback { partial in
            continuation?.yield(.partial(text: partial))
        }
        self.manager = manager
        eventsContinuation?.yield(.sessionStarted)
        logger.notice(
            "Parakeet Unified streaming started for \(model.displayName, privacy: .public) shared=\(self.isSharedManager, privacy: .public) elapsed=\(Date().timeIntervalSince(start), format: .fixed(precision: 3), privacy: .public)s"
        )
    }

    func sendAudioChunk(_ data: Data) async throws {
        guard let manager else {
            throw StreamingTranscriptionError.notConnected
        }

        guard !data.isEmpty else { return }

        guard let buffer = PCMAudioConverter.pcmBuffer(fromPCM16Data: data) else {
            throw StreamingTranscriptionError.audioConversionFailed
        }

        try await manager.appendAudio(buffer)
        try await manager.processBufferedAudio()
    }

    func commit() async throws {
        guard let manager else {
            throw StreamingTranscriptionError.notConnected
        }

        let finalText = try await manager.finish()
        let text = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        eventsContinuation?.yield(.committed(text: text))
    }

    func disconnect() async {
        let manager = self.manager
        self.manager = nil
        if let manager {
            if isSharedManager {
                await ParakeetUnifiedStreamingManagerCache.shared.checkin(manager)
            } else {
                await manager.cleanup()
            }
        }
        eventsContinuation?.finish()
        logger.notice("Parakeet Unified streaming disconnected")
    }
}
