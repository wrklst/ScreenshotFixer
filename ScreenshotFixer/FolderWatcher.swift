//
//  FolderWatcher.swift
//  ScreenshotFixer
//
//  Watches the user's Desktop with FSEvents (no polling) and hands recently
//  changed PNG files to HEICConverter for inspection / repair.
//

import Foundation
import CoreServices
import os

/// Observes the Desktop folder and triggers a debounced scan whenever the
/// filesystem reports activity there.
final class FolderWatcher {

    private let logger = Logger(subsystem: AppInfo.subsystem, category: "FolderWatcher")

    /// FSEvents latency, in seconds. The system coalesces events within this window.
    private let latency: CFTimeInterval = 0.5

    /// How long to wait after the last event before scanning, so partially
    /// written files / pending screenshot previews have settled.
    private let debounceInterval: DispatchTimeInterval = .milliseconds(800)

    /// Only files modified within this window are considered. Keeps the scan
    /// cheap and avoids touching old, unrelated screenshots.
    private let recentWindow: TimeInterval = 5 * 60

    private let desktopURL: URL
    private let queue = DispatchQueue(label: "\(AppInfo.subsystem).folderwatcher")
    private var stream: FSEventStreamRef?
    private var pendingScan: DispatchWorkItem?

    /// Creates a watcher for the current user's Desktop. Uses `FileManager`'s
    /// lookup so it resolves correctly even when Desktop is iCloud-synced.
    init?() {
        guard let url = try? FileManager.default.url(
            for: .desktopDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            Logger(subsystem: AppInfo.subsystem, category: "FolderWatcher")
                .error("Could not resolve the Desktop directory.")
            return nil
        }
        self.desktopURL = url
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    /// Starts the FSEvents stream. Logging makes the start visible in Console.app.
    func start() {
        guard stream == nil else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer |
            kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            eventCallback,
            &context,
            [desktopURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            logger.error("Failed to create FSEventStream for: \(self.desktopURL.path, privacy: .public)")
            return
        }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)

        logger.notice("Started watching Desktop: \(self.desktopURL.path, privacy: .public)")

        // Catch anything that was already wrong before launch.
        scheduleScan()
    }

    /// Stops and tears down the stream.
    func stop() {
        pendingScan?.cancel()
        pendingScan = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    // MARK: - Event handling

    /// Called from the C callback for every batch of filesystem events.
    fileprivate func handleEvents() {
        scheduleScan()
    }

    /// Debounces scans: each event cancels the previous pending scan and
    /// reschedules, so we only scan once activity has paused.
    private func scheduleScan() {
        pendingScan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.scanAndFix()
        }
        pendingScan = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    /// Scans recently modified `.png` files and repairs any that are HEIF.
    private func scanAndFix() {
        let contents: [URL]
        do {
            contents = try FileManager.default.contentsOfDirectory(
                at: desktopURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            // The most likely cause is missing Full Disk Access for the Desktop.
            logger.error("""
                Cannot read Desktop (\(self.desktopURL.path, privacy: .public)): \
                \(error.localizedDescription, privacy: .public). \
                Grant Full Disk Access in System Settings → Privacy & Security.
                """)
            return
        }

        let cutoff = Date().addingTimeInterval(-recentWindow)

        for url in contents where url.pathExtension.lowercased() == "png" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            guard let modified = values?.contentModificationDate, modified >= cutoff else { continue }

            // Content-based check: only act on files that are actually HEIF.
            // Already-genuine PNGs are skipped, which prevents reprocessing
            // loops after our own atomic replace fires a new FSEvent.
            if HEICConverter.isHEIF(at: url) {
                logger.notice("Mislabeled HEIF detected: \(url.lastPathComponent, privacy: .public)")
                HEICConverter.convertToPNG(at: url)
            }
        }
    }
}

// MARK: - FSEvents C callback

/// Bridges the C-level FSEvents callback back to the owning `FolderWatcher`.
/// We don't use the per-event paths — a single signal is enough to trigger a
/// (debounced) rescan of the recently modified files.
private let eventCallback: FSEventStreamCallback = { _, clientInfo, _, _, _, _ in
    guard let clientInfo else { return }
    let watcher = Unmanaged<FolderWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
    watcher.handleEvents()
}
