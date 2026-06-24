//
//  AppDelegate.swift
//  ScreenshotFixer
//
//  Owns the app lifecycle for this headless agent: registers the login item
//  and starts the Desktop watcher. No windows are ever shown.
//

import AppKit
import ServiceManagement
import os

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let logger = Logger(subsystem: AppInfo.subsystem, category: "AppDelegate")

    /// Strong reference keeps the FSEvents stream alive for the app's lifetime.
    private var watcher: FolderWatcher?

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerAsLoginItem()
        startWatching()
    }

    func applicationWillTerminate(_ notification: Notification) {
        watcher?.stop()
    }

    // MARK: - Setup

    private func startWatching() {
        guard let watcher = FolderWatcher() else {
            logger.error("Could not initialize the Desktop watcher; nothing will be monitored.")
            return
        }
        self.watcher = watcher
        watcher.start()
    }

    /// Registers the app to launch at login (macOS 13+). Idempotent: skips the
    /// call if it is already enabled.
    private func registerAsLoginItem() {
        let service = SMAppService.mainApp
        guard service.status != .enabled else {
            logger.info("Login item already registered.")
            return
        }
        do {
            try service.register()
            logger.notice("Registered as a login item.")
        } catch {
            logger.error("Failed to register login item: \(error.localizedDescription, privacy: .public)")
        }
    }
}
