//
//  boringNotchApp.swift
//  boringNotchApp
//
//  Created by Harsh Vardhan  Goswami  on 02/08/24.
//

import AVFoundation
import Defaults
import KeyboardShortcuts
import Sparkle
import SwiftUI

@MainActor
enum LegacyAppBundleMigration {
    static let legacyBundleName = BoringNotchAppBundleNames.legacy
    static let currentBundleName = BoringNotchAppBundleNames.current
    static var isRelaunching = false

    enum MigrationError: Swift.Error {
        case destinationExists(URL)
    }

    static func destinationURL(for bundleURL: URL) -> URL? {
        guard bundleURL.lastPathComponent == legacyBundleName else { return nil }
        return bundleURL.deletingLastPathComponent()
            .appendingPathComponent(currentBundleName, isDirectory: true)
    }

    @discardableResult
    static func migrateIfNeeded(
        at bundleURL: URL,
        fileManager: FileManager = .default
    ) throws -> URL? {
        guard let destinationURL = destinationURL(for: bundleURL) else { return nil }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            throw MigrationError.destinationExists(destinationURL)
        }

        try fileManager.moveItem(at: bundleURL, to: destinationURL)
        return destinationURL
    }
}

@main
struct DynamicNotchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Default(.menubarIcon) var showMenuBarIcon
    @Environment(\.openWindow) var openWindow

    private let sparkleUpdaterDelegate: BoringSparkleUpdaterDelegate
    let updaterController: SPUStandardUpdaterController

    init() {
        #if DEBUG
        OTPDetector.runSelfCheck()
        #endif
        let sparkleUpdaterDelegate = BoringSparkleUpdaterDelegate()
        self.sparkleUpdaterDelegate = sparkleUpdaterDelegate
        updaterController = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: sparkleUpdaterDelegate, userDriverDelegate: nil)
        SoftwareUpdateStore.updater = updaterController.updater

        // Initialize the settings window controller with the updater controller
        SettingsWindowController.shared.setUpdaterController(updaterController)

        let updaterController = self.updaterController
        Task { @MainActor in
            let sourceURL = Bundle.main.bundleURL
            if let destinationURL = LegacyAppBundleMigration.destinationURL(for: sourceURL) {
                let migrated = await XPCHelperClient.shared.migrateLegacyAppBundle(
                    from: sourceURL,
                    to: destinationURL
                )
                if migrated {
                    ApplicationRelauncher.restart(at: destinationURL) {
                        LegacyAppBundleMigration.isRelaunching = true
                    }
                    return
                }
                NSLog("Failed to migrate legacy Boring Notch app bundle at %@", sourceURL.path)
            }
            // Hermes builds are delivered separately from the upstream update feed.
        }
    }

    var body: some Scene {
        MenuBarExtra("boring.notch", systemImage: "sparkle", isInserted: $showMenuBarIcon) {
            Button("Settings") {
                DispatchQueue.main.async {
                    SettingsWindowController.shared.showWindow()
                }
            }
            .keyboardShortcut(KeyEquivalent(","), modifiers: .command)
            CheckForUpdatesView(updater: updaterController.updater)
            Button("Restart Boring Notch") {
                ApplicationRelauncher.restart()
            }
            Button("Quit", role: .destructive) {
                NSApplication.shared.terminate(self)
            }
            .keyboardShortcut(KeyEquivalent("Q"), modifiers: .command)
        }
    }
}

@MainActor
enum SoftwareUpdateStore {
    static var updater: SPUUpdater?
}

@MainActor
final class BoringSparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    @objc func feedURLString(for updater: SPUUpdater) -> String? {
        Defaults[.updateChannel].feedURLString
    }

    @objc func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        Defaults[.updateChannel].allowedSparkleChannels
    }
}

/// App-lifecycle glue: shortcuts, onboarding, termination, observer wiring.
/// All notch-window / per-screen view-model / drag-detector lifecycle lives
/// in `NotchWindowManager` (see managers/NotchWindowManager.swift).
final class AppDelegate: NSObject, NSApplicationDelegate {
    let camera = CameraModel()
    var statusItem: NSStatusItem?
    @ObservedObject var coordinator = BoringViewCoordinator.shared
    var quickShareService = QuickShareService.shared
    var closeNotchTask: Task<Void, Never>?
    private lazy var windowManager = NotchWindowManager(camera: camera)
    private var onboardingWindowController: NSWindowController?
    private var screenLockedObserver: Any?
    private var screenUnlockedObserver: Any?
    private var observers: [Any] = []
    private var activeDisplayObserver: NSObjectProtocol?
    private var displayModeTask: Task<Void, Never>?
    private var observedDisplayMode: DisplayMode?

    /// Kept for existing internal readers; the state itself moved to the manager.
    var windows: [String: NSWindow] { windowManager.windows }
    var viewModels: [String: BoringViewModel] { windowManager.viewModels }
    var window: NSWindow? { windowManager.window }
    var vm: BoringViewModel { windowManager.primaryViewModel }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    @MainActor
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        SettingsWindowController.shared.showWindow()
        return false
    }

    @MainActor @objc private func openClipboardDiagnostic() {
        ClipboardPresentation.shared.toggle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if LegacyAppBundleMigration.isRelaunching { return }

        // Flush debounced shelf persistence to avoid losing recent changes
        ShelfStateViewModel.shared.flushSync()

        NotificationCenter.default.removeObserver(self)
        if let observer = screenLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenLockedObserver = nil
        }
        if let observer = screenUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            screenUnlockedObserver = nil
        }
        MainActor.assumeIsolated {
            MusicManager.shared.destroy()
            windowManager.cleanup()
        }
        BetterDisplayManager.shared.stopObserving()
        LunarManager.shared.stopListening()
        LunarManager.shared.configureLunarOSD(hide: false)
        XPCHelperClient.shared.stopMonitoringAccessibilityAuthorization()

        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()

        displayModeTask?.cancel()
        MainActor.assumeIsolated { setActiveDisplayObserver(enabled: false, reposition: false) }
    }

    @MainActor
    func onScreenLocked(_ notification: Notification) {
        // Never retain a fading conversation or clipboard on the lock screen.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { windowManager.screenLocked() }
    }

    @MainActor
    func onScreenUnlocked(_ notification: Notification) {
        windowManager.screenUnlocked()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = InteractionDebugStore.shared
        // CI validates the packaged binary and XPC transport without opening windows,
        // reading the system clipboard, requesting permissions or contacting user services.
        if CommandLine.arguments.contains("--island-smoke-test") {
            Task { @MainActor in
                let trusted = await XPCHelperClient.shared.isAccessibilityAuthorized()
                let pasteAccess = await XPCHelperClient.shared.clipboardPasteAccess()
                let pasteTransport = await XPCHelperClient.shared.pasteClipboard(to: -1, changeCount: -1, requestID: UUID())
                let helperOK = pasteAccess != nil && XPCHelperClient.shared.helperAvailable && XPCHelperClient.shared.lastError == nil
                let result: [String: Any] = [
                    "status": helperOK ? "ready" : "helper-unavailable",
                    "version": Bundle.main.releaseVersionNumber ?? "",
                    "hermes": Bundle.main.object(forInfoDictionaryKey: "BNHermesBuild") as? Bool ?? false,
                    "localizedGeneral": String(localized: "General"),
                    "accessibilityAuthorized": trusted,
                    "helperAvailable": helperOK,
                    "clipboardPasteTransport": pasteTransport == .targetUnavailable,
                    "clipboardPostEventAuthorized": pasteAccess.map { $0.postEvents as Any } ?? NSNull(),
                    "interactionDebugEnabled": InteractionDiagnostics.enabled,
                    "clipboardGUISessionAvailable": (pasteAccess?.guiSessionAvailable).map { $0 as Any } ?? NSNull(),
                    "clipboardHelperPID": pasteAccess.map { $0.processIdentifier as Any } ?? NSNull(),
                    "calendarUsage": Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") as? String ?? "",
                    "reminderUsage": Bundle.main.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") as? String ?? ""
                ]
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
                    FileHandle.standardOutput.write(Data("ISLAND_SMOKE ".utf8) + data + Data("\n".utf8))
                }
                exit(helperOK ? 0 : 2)
            }
            return
        }

        SettingsWindowController.shared.setCamera(camera)
        migrateDisplayModeIfNeeded()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenConfigurationDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.selectedScreenChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.windowManager.adjustWindowPosition(changeAlpha: true)
                self?.windowManager.setupDragDetectors()
            }
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.notchHeightChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.windowManager.adjustWindowPosition()
                self?.windowManager.setupDragDetectors()
            }
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name.expandedDragDetectionChanged, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.windowManager.setupDragDetectors()
            }
        })

        // Use closure-based observers for DistributedNotificationCenter and keep tokens for removal
        screenLockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsLocked"),
            object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor in
                    self?.onScreenLocked(notification)
                }
        }

        screenUnlockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(rawValue: "com.apple.screenIsUnlocked"),
            object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor in
                    self?.onScreenUnlocked(notification)
                }
        }

        KeyboardShortcuts.onKeyDown(for: .toggleSneakPeek) { [weak self] in
            guard let self = self else { return }
            if Defaults[.sneakPeekStyles] == .inline {
                let newStatus = !self.coordinator.expandingView.show
                self.coordinator.toggleExpandingView(status: newStatus, type: .music)
                KeyboardShortcuts.onKeyUp(for: .toggleSneakPeek) {
                    self.coordinator.toggleSneakPeek(
                        status: !self.coordinator.isAnySneakPeekShowing,
                        type: .music
                    )
                }
            } else {
                self.coordinator.toggleSneakPeek(
                    status: !self.coordinator.isAnySneakPeekShowing,
                    type: .music,
                    duration: 3.0
                )
            }
        }

        KeyboardShortcuts.onKeyDown(for: .toggleNotchOpen) { [weak self] in
            Task { [weak self] in
                guard let self = self else { return }

                let mouseLocation = NSEvent.mouseLocation

                var viewModel = self.vm

                if Defaults[.displayMode] == .allDisplays {
                    for screen in NSScreen.screens {
                        if screen.frame.contains(mouseLocation) {
                            if let uuid = screen.displayUUID, let screenViewModel = self.viewModels[uuid] {
                                viewModel = screenViewModel
                                break
                            }
                        }
                    }
                }

                self.closeNotchTask?.cancel()
                self.closeNotchTask = nil

                switch viewModel.notchState {
                case .closed:
                    var didOpen = false
                    await MainActor.run {
                        didOpen = viewModel.open()
                        if didOpen && self.coordinator.currentView == .clipboard {
                            ClipboardPresentation.shared.beginKeyboardSession(on: viewModel)
                        }
                        if didOpen && self.coordinator.currentView == .hermes {
                            let panel = Defaults[.displayMode] == .allDisplays
                                ? viewModel.screenUUID.flatMap { self.windowManager.windows[$0] }
                                : self.windowManager.primaryWindow
                            if let panel { IslandWindowBridge.requestKeyboardFocus(in: panel) }
                        }
                    }
                    guard didOpen else { return }

                    let task = Task { [weak viewModel] in
                        do {
                            try await Task.sleep(for: .seconds(3))
                            await MainActor.run {
                                if self.coordinator.currentView != .hermes && self.coordinator.currentView != .clipboard {
                                    viewModel?.close()
                                }
                            }
                        } catch { }
                    }
                    self.closeNotchTask = task
                case .open:
                    await MainActor.run {
                        viewModel.close()
                    }
                }
            }
        }

        // Sync notch height with real value on app launch if mode is matchRealNotchSize
        syncNotchHeightIfNeeded()

        windowManager.prepareInitialWindows()
        ClipboardPresentation.shared.configure(windowManager: windowManager)
        if CommandLine.arguments.contains("--clipboard-diagnostics"),
           let menu = NSApp.mainMenu?.items.first?.submenu {
            // The same entry point as the global shortcut, exposed to native accessibility
            // automation during opt-in diagnosis. It never synthesizes a shortcut itself.
            let item = NSMenuItem(title: "打开剪贴板（诊断）", action: #selector(openClipboardDiagnostic), keyEquivalent: "")
            item.target = self
            menu.insertItem(item, at: max(0, menu.items.count - 1))
        }
        ClipboardStore.shared.start()
        KeyboardShortcuts.onKeyUp(for: .toggleClipboard) { [weak self] in
            Task { @MainActor in
                self?.closeNotchTask?.cancel()
                self?.closeNotchTask = nil
                ClipboardPresentation.shared.toggle()
            }
        }

        displayModeTask = Task { @MainActor [weak self] in
            for await mode in Defaults.updates(.displayMode, initial: true) {
                guard let self else { return }

                let previousMode = self.observedDisplayMode
                self.observedDisplayMode = mode

                if let previousMode, (previousMode == .allDisplays) != (mode == .allDisplays) {
                    self.windowManager.cleanupWindows(shouldInvert: true)
                }

                self.setActiveDisplayObserver(enabled: mode == .activeDisplay, reposition: false)
                self.windowManager.adjustWindowPosition(changeAlpha: true)
                self.windowManager.setupDragDetectors()
            }
        }

        if coordinator.firstLaunch {
            DispatchQueue.main.async {
                self.showOnboardingWindow()
            }
            playWelcomeSound()
        }

        // make sure OSD subsystems are in the right state now that initial
        // notch windows have been created/cleaned up
        coordinator.applyOSDSources()
    }

    private func migrateDisplayModeIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "displayMode") == nil else { return }

        let mode: DisplayMode
        if Defaults[.showOnAllDisplays] {
            mode = .allDisplays
        } else if Defaults[.followActiveDisplay] {
            mode = .activeDisplay
        } else if Defaults[.automaticallySwitchDisplay] {
            mode = .fallbackIfPreferredUnavailable
        } else {
            mode = .preferredDisplay
        }

        Defaults[.displayMode] = mode
    }

    private static let activeDisplayDidChangeNotification =
        Notification.Name("NSWorkspaceActiveDisplayDidChangeNotification")

    @MainActor
    private func setActiveDisplayObserver(enabled: Bool, reposition: Bool = true) {
        let workspaceCenter = NSWorkspace.shared.notificationCenter

        if enabled {
            guard activeDisplayObserver == nil else { return }

            activeDisplayObserver = workspaceCenter.addObserver(
                forName: Self.activeDisplayDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.windowManager.adjustWindowPosition(changeAlpha: true)
                    self.windowManager.setupDragDetectors()
                }
            }
        } else if let observer = activeDisplayObserver {
            workspaceCenter.removeObserver(observer)
            activeDisplayObserver = nil
        }

        guard reposition else { return }

        windowManager.adjustWindowPosition(changeAlpha: true)
        windowManager.setupDragDetectors()
    }

    func playWelcomeSound() {
        let audioPlayer = AudioPlayer()
        audioPlayer.play(fileName: "boring", fileExtension: "m4a")
    }

    @objc func screenConfigurationDidChange() {
        windowManager.screenConfigurationDidChange()
    }

    @objc func togglePopover(_ sender: Any?) {
        if window?.isVisible == true {
            window?.orderOut(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    @objc func showMenu() {
        statusItem?.menu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc func quitAction() {
        NSApplication.shared.terminate(self)
    }

    private func showOnboardingWindow(step: OnboardingStep = .welcome) {
        if onboardingWindowController == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                styleMask: [.titled, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.center()
            window.title = String(localized: "Onboarding")
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.level = .floating
            window.contentView = NSHostingView(
                rootView: OnboardingView(
                    step: step,
                    updater: SoftwareUpdateStore.updater,
                    onFinish: {
                        window.orderOut(nil)
//                        NSApp.setActivationPolicy(.accessory)
                        window.close()
                        NSApp.deactivate()
                    },
                    onOpenSettings: {
                        window.close()
                        SettingsWindowController.shared.showWindow()
                    }
                ))
            window.isRestorable = false
            window.identifier = NSUserInterfaceItemIdentifier("OnboardingWindow")

            onboardingWindowController = NSWindowController(window: window)
        }

//        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindowController?.window?.level = .floating
        onboardingWindowController?.window?.makeKeyAndOrderFront(nil)
        onboardingWindowController?.window?.orderFrontRegardless()
    }
}
