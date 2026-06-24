//
//  ScreenshotFixerApp.swift
//  ScreenshotFixer
//
//  Headless background agent that repairs HDR screenshots macOS saved as
//  HEIF but named ".png". No window, no Dock icon, no menu bar item
//  (LSUIElement = true in Info.plist).
//

import SwiftUI

/// Shared identifiers used across the app (e.g. for unified logging).
enum AppInfo {
    /// Logger subsystem; matches the bundle identifier for easy Console filtering.
    static let subsystem = Bundle.main.bundleIdentifier ?? "wrklst.ScreenshotFixer"
}

@main
struct ScreenshotFixerApp: App {
    /// The delegate starts the watcher and registers the login item at launch.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // An empty Settings scene gives the app a valid Scene without ever
        // presenting a window.
        Settings {
            EmptyView()
        }
    }
}
