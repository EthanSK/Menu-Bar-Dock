//
//  OpenableApp.swift
//  Menu Bar Dock
//
//  Created by Ethan Sarif-Kattan on 11/04/2021.
//  Copyright © 2021 Ethan Sarif-Kattan. All rights reserved.
//

import Cocoa

// represents an app actually being shown in the menu bar
class OpenableApp {
	public var id: String
	public var appOpeningMethod: AppOpeningMethod? // should only have a value if the user explicitly set it
	public var bundleId: String? // do NOT use to uniquely identify app. there can be multiple instances of the same app running
	public var icon: NSImage
    private(set) var isPinned = false // A running entry can have the very same URL and still have live artwork.
	public var name: String
	public var bundleUrl: URL
	public var runningApplication: NSRunningApplication?
	public var instanceNumber: Int?

	init(
		bundleId: String?,
		icon: NSImage,
		bundleUrl: URL,
		name: String,
		id: String,
		appOpeningMethod: AppOpeningMethod?,
		runningApplication: NSRunningApplication?
	) {
		self.bundleId = bundleId
		self.icon = icon
		self.bundleUrl = bundleUrl
		self.name = name
		self.id = id
		self.appOpeningMethod = appOpeningMethod
		self.runningApplication = runningApplication
 	}

	convenience init(
		regularApp: RegularApp,
		appOpeningMethod: AppOpeningMethod
	) {
		self.init(
			bundleId: regularApp.bundle.bundleIdentifier,
			icon: regularApp.icon,
			bundleUrl: regularApp.bundle.bundleURL,
			name: regularApp.name,
			id: regularApp.id,
			appOpeningMethod: appOpeningMethod,
			runningApplication: regularApp.runningApp
		)
        isPinned = true
	}

	convenience init(
		runningApp: RunningApp,
		appOpeningMethod: AppOpeningMethod
 	) throws {

		guard let icon = runningApp.app.icon else {
			throw OpenableAppError.noIcon
		}
		guard let name = runningApp.app.localizedName ?? runningApp.app.bundleIdentifier else {
			throw OpenableAppError.noName
		}
		guard let bundleUrl = runningApp.app.bundleURL else {
			throw OpenableAppError.noBundleUrl
		}

		self.init(
			bundleId: runningApp.app.bundleIdentifier,
			icon: icon,
			bundleUrl: bundleUrl,
			name: name,
			id: runningApp.id,
			appOpeningMethod: appOpeningMethod,
			runningApplication: runningApp.app
 		)

 	}

	func open() {
		showOpeningAppWarningIfNeeded()
		if bundleId == Constants.App.finderBundleId {
			openFinder()
			return
		}
		openApp()
	}

	func quit() {
		let wasTerminated = runningApplication?.terminate() // needs app sandbox off or explicit com.apple.security.temporary-exception.apple-events entitlement for the specific app
		print("App \(bundleId ?? "none") termination success status: ", wasTerminated ?? "null")
	}

	func revealInFinder() {
		NSWorkspace.shared.activateFileViewerSelecting([bundleUrl])
	}

	func setIsHidden(isHidden: Bool) {
		guard let runningApplication = runningApplication else { return }
		if isHidden {
			runningApplication.hide()
		} else {
			runningApplication.unhide()
		}
	}

	func activate() {
		activateApp()
	}

	func launch() {
		launchApp()
	}

	func openNewAppInstance() {
		if #available(OSX 10.15, *) {
			let config = NSWorkspace.OpenConfiguration()
			config.createsNewApplicationInstance = true
			requestLaunch(config)
		}
	}

	private func openFinder() {
		launchApp()
		if let runningApp = runningApplication {
			runningApp.activate(options: [.activateAllWindows, .activateIgnoringOtherApps]) // this is the only way I can get working to show the finder app
		}
	}

	private func openApp() {
		// A numbered entry represents one process. Reopening its shared bundle URL
		// lets macOS choose another instance, even when this entry has a live one.
		if (instanceNumber != nil || appOpeningMethod == .activate),
			let runningApp = runningApplication, !runningApp.isTerminated {
			activateApp()
		} else {
			launchApp()
		}
	}

	private func launchApp() {
		print("Launching app: ", name)

        // workaround needed to open Steam, otherwise it opens the app path in Finder
        if bundleId == "com.valvesoftware.steam" {
            launchByIdentifier("com.valvesoftware.steam")
            return
        }

		if #available(OSX 10.15, *) {
			let config = NSWorkspace.OpenConfiguration()
			config.activates = true
			requestLaunch(config)
        } else if let bundleId = bundleId {
            launchByIdentifier(bundleId)
		}
	}

    @available(macOS 10.15, *)
    private func requestLaunch(_ config: NSWorkspace.OpenConfiguration) {
        let attempt = LaunchNotice.begin()
        NSWorkspace.shared.openApplication(at: bundleUrl, configuration: config) { [name] app, error in
            DispatchQueue.main.async {
                guard let message = LaunchNotice.failure(name: name, opened: app != nil, error: error as NSError?) else { return }
                LaunchNotice.show(message, for: attempt)
            }
        }
    }

    private func launchByIdentifier(_ identifier: String) {
        let attempt = LaunchNotice.begin()
        if !NSWorkspace.shared.launchApplication(withBundleIdentifier: identifier, options: [],
                                                 additionalEventParamDescriptor: nil, launchIdentifier: nil) {
            LaunchNotice.show("Couldn’t open \(name). Try opening it in Finder.", for: attempt)
        }
    }

	private func activateApp() {
		print("Activating app: ", name)
        let attempt = LaunchNotice.begin()
        guard let runningApp = runningApplication, !runningApp.isTerminated else {
            LaunchNotice.show("\(name) isn’t running. Choose Launch to open it.", for: attempt)
            return
        }
        if !runningApp.activate(options: [.activateIgnoringOtherApps]) && !runningApp.isActive {
            LaunchNotice.show("Couldn’t switch to \(name). Try selecting it in the Dock.", for: attempt)
        }
	}

	private func showOpeningAppWarningIfNeeded() {
		// allows us to fail gracefully and alert the developer
		if appOpeningMethod == .activate && runningApplication == nil {
			let warningMsg = "The app opening method is 'activate' for app \(bundleId ?? "none") but there is no running app, so launched it instead! This shouldn't happen"
			print(warningMsg)
		}
	}
}

enum AppOpeningMethod: String {
	case launch = "launch"
	case activate = "activate"
}

enum OpenableAppError: Error {
 	case noIcon // we need an icon to show something in the menu bar, so throwing an error is fine if there isn't one.
	case noName // we need some kind of name
	case noBundleUrl // we need this for the exact path of the app, so we open the correct version
}

extension OpenableApp: Reorderable {
	var orderElement: OrderElement { // so we can order using another array of bundleIds
		id
	}

	typealias OrderElement = String
}

// Menu Bar Dock is the only participant available when a target can't launch.
// A late completion must never take focus or cover a newer successful launch.
enum LaunchNotice {
    private static var current = UUID()
    private static var panel: NSPanel?
    private static var started: TimeInterval = 0
    private static let observers = [
        NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidSleepNotification
    ].map { name in
        NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
            current = UUID()
            panel?.orderOut(nil)
            panel = nil
            last = nil
        }
    }
    private static var last: (text: String, time: TimeInterval)?

    static func failure(name: String, opened: Bool, error: NSError?) -> String? {
        guard !opened, let error = error else { return nil }
        if error.domain == NSCocoaErrorDomain {
            switch error.code {
            case NSUserCancelledError: return nil
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                return "Can’t find \(name). Check its location in Finder."
            case NSFileReadNoPermissionError:
                return "No permission to open \(name). Check Sharing & Permissions in Finder."
            default: break
            }
        }
        return "Couldn’t open \(name). " + (error.localizedRecoverySuggestion ?? "Try opening it in Finder.")
    }

    static func begin() -> UUID {
        _ = observers
        panel?.orderOut(nil)
        panel = nil
        started = ProcessInfo.processInfo.systemUptime
        current = UUID()
        return current
    }

    static func show(_ text: String, for attempt: UUID) {
        let now = ProcessInfo.processInfo.systemUptime
        guard attempt == current, now - started < 5, let screen = NSScreen.main,
              let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              !["com.apple.loginwindow", "com.apple.ScreenSaver.Engine", "com.apple.ScreenSaver"].contains(front),
              last?.text != text || now - (last?.time ?? 0) >= 5 else { return }
        last = (text, now)
        panel?.orderOut(nil)
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.preferredMaxLayoutWidth = min(420, screen.visibleFrame.width - 72)
        let size = label.fittingSize
        label.frame = NSRect(origin: NSPoint(x: 16, y: 12), size: size)
        let frame = NSRect(x: screen.visibleFrame.midX - size.width / 2 - 16,
                           y: screen.visibleFrame.maxY - size.height - 42,
                           width: size.width + 32, height: size.height + 24)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        background.addSubview(label)
        window.contentView = background
        panel = window
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak window] in
            guard let window = window, panel === window else { return }
            window.orderOut(nil)
            panel = nil
        }
    }
}
