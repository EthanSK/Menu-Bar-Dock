//
//  AppDelegate.swift
//  MenuBarDock
//
//  Created by Ethan Sarif-Kattan on 02/03/2019.
//  Copyright © 2019 Ethan Sarif-Kattan. All rights reserved.
//

import Cocoa
import ServiceManagement
// Sparkle 2.x — drives in-app auto-update. The feed URL + EdDSA public key
// are configured via Info.plist (SUFeedURL / SUPublicEDKey). See Info.plist
// comments for the full release-pipeline rationale.
// Added 2026-05-28 (Ethan voice 7174).
import Sparkle

@NSApplicationMain

class AppDelegate: NSObject, NSApplicationDelegate {
	let popover = NSPopover()
	var storyboard: NSStoryboard!
	var preferencesWindow = NSWindow()
	var aboutWindowController: NSWindowController?
	var infoWindowController: NSWindowController?

	var userPrefs =  UserPrefs()
	var menuBarItems: MenuBarItems! // need reference so it stays alive
	var openableApps: OpenableApps!
	var appTracker: AppTracker!
	var runningApps: RunningApps!
	var regularApps: RegularApps!
    private var diagnosticObservers: [NSObjectProtocol] = []
    private var lastDisplayDiagnosticUptime: TimeInterval = -1
    private var displayDiagnosticCount: UInt64 = 0

    // A hosted unit test supplies its own Dock. A second set of live icons
    // pushes test items offscreen and would read and save real preferences.
    // Found and fixed by GPT-6.3 Astra.
    private var isUnitTestHost: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil &&
            NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }

	// Sparkle's standard updater controller — must be a long-lived property so
	// Sparkle's background scheduler stays alive for the whole app session.
	// `startingUpdater: true` kicks off the first update check immediately on
	// launch (subject to SUScheduledCheckInterval). With `updaterDelegate: nil`
	// we accept Sparkle's defaults; future customization (e.g. ignoring
	// specific versions, gating beta channels) would add a delegate here.
	private lazy var sparkleUpdater: SPUStandardUpdaterController = {
		return SPUStandardUpdaterController(
			startingUpdater: true,
			updaterDelegate: nil,
			userDriverDelegate: nil
		)
	}()

	func applicationDidFinishLaunching(_ aNotification: Notification) {
        guard !isUnitTestHost else { return }
        installDisplayDiagnostics()
		initApp()
		setupLaunchAtLogin()
		// Touch the lazy var so Sparkle starts polling the appcast. Without
		// this access the property never instantiates and no updates are
		// checked. _ = is the canonical way to silence the unused-result
		// warning while forcing evaluation.
		_ = sparkleUpdater
	}

	func applicationWillTerminate(_ aNotification: Notification) {
        guard !isUnitTestHost else { return }
		userPrefs.save()
        DebugLog.shared.finishSession()
	}

    private func installDisplayDiagnostics() {
        // Observe only our process's screen/backing notifications, never global
        // input or Accessibility. Reads below do not force AppKit layout. Limit
        // bursts so a display/layout loop cannot enqueue unbounded diagnostic IO.
        for name in [NSApplication.didChangeScreenParametersNotification,
                     NSWindow.didChangeBackingPropertiesNotification,
                     NSWindow.didChangeScreenNotification] {
            diagnosticObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.recordDisplayDiagnostics(reason: note.name.rawValue, window: note.object as? NSWindow)
            })
        }
        recordDisplayDiagnostics(reason: "startup", window: nil)
    }

    private func recordDisplayDiagnostics(reason: String, window: NSWindow?) {
        displayDiagnosticCount &+= 1
        let now = ProcessInfo.processInfo.systemUptime
        guard lastDisplayDiagnosticUptime < 0 || now - lastDisplayDiagnosticUptime >= 0.25 else { return }
        lastDisplayDiagnosticUptime = now
        guard DebugLog.shared.isEnabled else { return } // The screen description below only feeds the diagnostic line, so skip building it while logging is off.
        let displays = NSScreen.screens.map { screen in
            "id=\(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] ?? "unknown") frame=\(screen.frame) scale=\(screen.backingScaleFactor)"
        }.joined(separator: "; ")
        DebugLog.shared.diagnostic("display event=\(reason) total=\(displayDiagnosticCount) window=\(window?.windowNumber ?? 0) scale=\(window?.backingScaleFactor ?? 0) screens=\(NSScreen.screens.count) \(displays)", checkpoint: true)
    }

    /// Opens the app's configuration when it is reopened from Finder or a launcher.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPreferencesWindow() // A menu-bar app has no main window; reopening it should expose its per-app configuration.
        return false
    }

	func initApp() {
		userPrefs.load()
		storyboard = NSStoryboard(name: "Main", bundle: nil)
		menuBarItems = MenuBarItems(
			userPrefsDataSource: userPrefs
		)
		menuBarItems.delegate = self

		appTracker = AppTracker()
		appTracker.delegate = self

		runningApps = RunningApps(userPrefsDataSource: userPrefs)
		regularApps = RegularApps(userPrefsDataSource: userPrefs)

		openableApps = OpenableApps(userPrefsDataSource: userPrefs, runningApps: runningApps, regularApps: regularApps)

		updateMenuBarItems(reason: .startup)
	}

	func setupLaunchAtLogin() {
		let launcherAppId = Constants.App.launcherBundleId
		let runningApps = NSWorkspace.shared.runningApplications

        if #available(macOS 13.0, *) {
            do {
                let appService = SMAppService.loginItem(identifier: launcherAppId)
                if userPrefs.launchAtLogin {
                    try appService.register()
                } else {
                    try appService.unregister()
                }
            } catch {
                print("Failed to register/unregister login item: \(error)")
            }
        } else {
            SMLoginItemSetEnabled(launcherAppId as CFString, false) // needs to be set to false to actually create the loginitems.501.plist file, then we can set it to the legit value...weird
            SMLoginItemSetEnabled(launcherAppId as CFString, userPrefs.launchAtLogin)
        }

		let isLauncherRunning = !runningApps.filter { $0.bundleIdentifier == launcherAppId }.isEmpty
		if isLauncherRunning {
			DistributedNotificationCenter.default().post(name: Notification.Name("killLauncher"), object: Bundle.main.bundleIdentifier!)
		}
	}

	private func updateMenuBarItems(reason: MenuBarItems.UpdateReason) {
		menuBarItems.update(openableApps: openableApps, reason: reason)
	}

	// Exposed so a future "Check for Updates…" menu item / preferences button
	// can request an immediate user-driven update check (shows the Sparkle UI
	// even if no update is available, so the user gets visible feedback).
	// Sparkle's background scheduler still runs on its own cadence.
	// Marked @objc so it's wirable from Interface Builder.
	@objc func checkForUpdates(_ sender: Any?) {
		// LSUIElement TWO-CLICK FIX (Ethan voice, 2026-05-31):
		// Menu Bar Dock is an LSUIElement (menu-bar accessory) app — it has no
		// Dock tile and, crucially, macOS never auto-activates it to the
		// foreground. Sparkle's "check for updates" window inherits the
		// activation state of the app that requests it, so when this accessory
		// app (which is NOT frontmost) calls checkForUpdates, Sparkle's window
		// opens BEHIND the currently-active app. The user sees "nothing happen"
		// on the first click; a second click finally surfaces it because by then
		// some focus shuffle has occurred. The standard fix for this exact symptom
		// is to explicitly bring our app to the front RIGHT BEFORE asking Sparkle
		// to show its UI, so the update window appears front-and-centre on the
		// first click.
		//
		// WHY the #available split: NSApplication.activate(ignoringOtherApps:)
		// was deprecated in macOS 14 (Sonoma) when Apple changed to the
		// cooperative-activation model. On 14+ the parameter-less NSApp.activate()
		// is the supported call (it requests activation cooperatively); on older
		// systems we keep the legacy ignoringOtherApps: true to force the window
		// forward. Splitting on availability avoids both the deprecation warning
		// on 14+ and a missing-API problem on older targets.
		DebugLog.shared.log("check-for-updates invoked, activating app (LSUIElement front-bring before Sparkle UI)")
		if #available(macOS 14.0, *) {
			NSApp.activate()
		} else {
			NSApp.activate(ignoringOtherApps: true)
		}
		sparkleUpdater.checkForUpdates(sender)
	}
}

extension AppDelegate: MenuBarItemsDelegate {
	func didSetAppOpeningMethod(_ method: AppOpeningMethod?, _ app: OpenableApp) {
		userPrefs.appOpeningMethods[app.id] = method
		userPrefsWasUpdated()
	}

	func didOpenPreferencesWindow() {
		openPreferencesWindow()
	}

	func didCheckForUpdates() {
		checkForUpdates(nil)
	}

	func openPreferencesWindow() {
		if let viewController = NSStoryboard(name: "Main", bundle: nil).instantiateController(withIdentifier: Constants.Identifiers.ViewControllers.preferences) as? PreferencesViewController {
			viewController.userPrefsDataSource = userPrefs
			viewController.delegate = self

			if !preferencesWindow.isVisible {
				preferencesWindow = PreferencesWindow(settings: viewController)
			}
			preferencesWindow.makeKeyAndOrderFront(self)

			preferencesWindow.windowController?.showWindow(self)
			NSApp.activate(ignoringOtherApps: true)// stops bugz n shiz i think
		}
	}
}

extension AppDelegate: AppTrackerDelegate {
	/// Refreshes running entries and their instance badges without changing recency order.
	func appWasLaunched(runningApp: NSRunningApplication) {
		regularApps.update()
		appActivationChange(reason: .launch)
	}

	func appWasActivated(runningApp: NSRunningApplication) {
		runningApps.handleAppActivation(runningApp: runningApp, refreshApps: false) // appActivationChange rebuilds the list from a fresh snapshot once the pinned entry is rebound. A list built here as well was always replaced before anything read it.
		regularApps.handleAppActivation(runningApp: runningApp)

		appActivationChange(reason: .activation)
	}

	func appWasQuit(runningApp: NSRunningApplication) {
		runningApps.handleAppQuit(runningApp: runningApp, refreshApps: false) // It still judges the surviving process from its own snapshot. Only the list build that appActivationChange replaces is skipped.
		regularApps.handleAppQuit(runningApp: runningApp)

		appActivationChange(reason: .quit)
	}

	private func appActivationChange(reason: MenuBarItems.UpdateReason) {
		runningApps.update() // The one list build per launch, activation or quit: the handlers above leave it to this call, so it must stay.
		//		regularApps.update() //doesn't make sense to update regular apps based on app activations. we could if we wanted to due to the hot reactive code structure, but best not to.
		openableApps.update(runningApps: runningApps, regularApps: regularApps)

		updateMenuBarItems(reason: reason)
	}
}

extension AppDelegate: PreferencesViewControllerDelegate {
	func maxRunningAppsSliderDidChange(_ value: Int) {
		userPrefs.maxRunningApps = value
		userPrefsWasUpdated()
	}

	func itemSlotWidthSliderDidChange(_ value: Double) {
		userPrefs.itemSlotWidth = CGFloat(value)
		userPrefsWasUpdated()
	}

	func appIconSizeSliderDidChange(_ value: Double) {
		userPrefs.appIconSize = CGFloat(value)
		userPrefsWasUpdated()
	}

	func runningAppsSortingMethodDidChange(_ value: RunningAppsSortingMethod) {
		userPrefs.runningAppsSortingMethod = value
		userPrefsWasUpdated()
	}

	func resetPreferencesToDefaultsWasPressed() {
		userPrefs.resetToDefaults()
		userPrefsWasUpdated()
	}

	func resetAppOpeningMethodsWasPressed() {
		userPrefs.resetAppOpeningMethodsToDefaults()
		userPrefsWasUpdated()
	}

    func checkForUpdatesWasPressed(_ sender: Any?) {
        checkForUpdates(sender)
    }

	func launchAtLoginDidChange(_ value: Bool) {
		userPrefs.launchAtLogin = value
		let launcherAppId = Constants.App.launcherBundleId
        if #available(macOS 13.0, *) {
            do {
                let appService = SMAppService.loginItem(identifier: launcherAppId)
                if value {
                    try appService.register()
                } else {
                    try appService.unregister()
                }
            } catch {
                print("Failed to register/unregister login item: \(error)")
            }
        } else {
            SMLoginItemSetEnabled(launcherAppId as CFString, value)

        }
		userPrefsWasUpdated()
	}

	func aboutWasPressed() {
		if let windowController = aboutWindowController ?? storyboard.instantiateController(withIdentifier: Constants.Identifiers.WindowControllers.about) as? NSWindowController {
			windowController.showWindow(self)
			aboutWindowController = windowController
		}
	}

	func hideFinderDidChange(_ value: Bool) {
		userPrefs.hideFinderFromRunningApps = value
		userPrefsWasUpdated()
	}

	func hideActiveAppDidChange(_ value: Bool) {
		userPrefs.hideActiveAppFromRunningApps = value
		userPrefsWasUpdated()
	}

    func preserveAppOrderDidChange(_ value: Bool) {
        userPrefs.preserveAppOrder = value
        userPrefsWasUpdated()
    }

    func rightClickByDefaultDidChange(_ value: Bool) {
        userPrefs.rightClickByDefault = value
        userPrefsWasUpdated()
    }

	func appOpeningMethodDidChange(_ value: AppOpeningMethod) {
		userPrefs.defaultAppOpeningMethod = value
		userPrefsWasUpdated()
	}

	func regularAppsUrlsWereAdded(_ value: [URL]) {
		value.forEach { (url) in
			if !userPrefs.regularAppsUrls.contains(url) {
				userPrefs.regularAppsUrls.append(url)
			}
		}
		userPrefsWasUpdated()
	}

	func regularAppsUrlsWereRemoved(_ removedIndexes: IndexSet) {
		userPrefs.regularAppsUrls.remove(at: removedIndexes)
		userPrefsWasUpdated()
	}

	func regularAppUrlWasMoved(oldIndex: Int, newIndex: Int) {
		let url = userPrefs.regularAppsUrls.remove(at: oldIndex)
		userPrefs.regularAppsUrls.insert(url, at: newIndex)
		userPrefsWasUpdated()
	}

    /// Saves or removes a per-app icon and immediately refreshes the menu bar.
    func appIconOverrideDidChange(_ imageData: Data?, forAppAt url: URL) {
        userPrefs.appIconOverrides[url.absoluteString] = imageData
        userPrefsWasUpdated()
    }

	func sideToShowRunningAppsDidChange(_ value: SideToShowRunningApps) {
		userPrefs.sideToShowRunningApps = value
		userPrefsWasUpdated()
	}

	func hideDuplicateAppsDidChange(_ value: Bool) {
		userPrefs.hideDuplicateApps = value
		userPrefsWasUpdated()
	}

	func duplicateAppsPriorityDidChange(_ value: DuplicateAppsPriority) {
		userPrefs.duplicateAppsPriority = value
		userPrefsWasUpdated()
	}

	func infoWasPressed() {
		if let windowController = infoWindowController ?? storyboard.instantiateController(withIdentifier: Constants.Identifiers.WindowControllers.info) as? NSWindowController {
			windowController.showWindow(self)
			infoWindowController = windowController
		}
	}

	private func userPrefsWasUpdated() {
		userPrefs.save()
		runningApps.update()
		regularApps.update()
		openableApps.update(runningApps: runningApps, regularApps: regularApps)
		updateMenuBarItems(reason: .preferences)
	}
}

// Text zoom belongs to Preferences. Leave the menu bar icons at their own size.
private final class PreferencesWindow: NSWindow {
    private let scroll = NSScrollView()
    private let reset = NSButton()
    private let key = "WindowZoomPercent"
    private var percent = 100
    private let settings: PreferencesViewController

    init(settings: PreferencesViewController) {
        self.settings = settings
        let form = settings.view
        let size = form.frame.size
        let height: CGFloat = 40
        super.init(contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height + height),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Menu Bar Dock Settings"
        contentMinSize = NSSize(width: min(440, size.width), height: min(340, size.height))
        scroll.frame = NSRect(x: 0, y: height, width: size.width, height: size.height)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.8
        scroll.maxMagnification = 1.6
        form.autoresizingMask = []
        form.frame = NSRect(origin: .zero, size: size)
        scroll.documentView = form
        contentView?.addSubview(scroll)

        for (index, entry) in [("−", "Zoom Out", -1), ("100%", "Actual Size", 0), ("+", "Zoom In", 1)].enumerated() {
            let button = index == 1 ? reset : NSButton()
            button.frame = NSRect(x: size.width - 192 + CGFloat(index * 60), y: 5, width: 60, height: 30)
            button.autoresizingMask = [.minXMargin, .maxYMargin]
            button.bezelStyle = .rounded
            button.title = entry.0
            button.toolTip = entry.1
            button.setAccessibilityLabel(entry.1)
            button.tag = entry.2
            button.target = self
            button.action = #selector(zoomButton(_:))
            contentView?.addSubview(button)
        }
        let saved = UserDefaults.standard.integer(forKey: key)
        setZoom(saved == 0 ? 100 : saved)
        NotificationCenter.default.addObserver(self, selector: #selector(magnified),
            name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        center()
    }

    @objc private func magnified() { setZoom(Int((scroll.magnification * 100).rounded())) }
    @objc private func zoomButton(_ sender: NSButton) { setZoom(sender.tag == 0 ? 100 : percent + sender.tag * 10) }
    private func setZoom(_ value: Int) {
        percent = min(160, max(80, value))
        scroll.magnification = CGFloat(percent) / 100
        reset.title = "\(percent)%"
        UserDefaults.standard.set(percent, forKey: key)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if flags == .command || flags == [.command, .shift] {
            if [24, 69].contains(event.keyCode) || event.characters == "+" { setZoom(percent + 10); return true }
            if flags == .command && [27, 78].contains(event.keyCode) { setZoom(percent - 10); return true }
            if flags == .command && [29, 82].contains(event.keyCode) { setZoom(100); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
