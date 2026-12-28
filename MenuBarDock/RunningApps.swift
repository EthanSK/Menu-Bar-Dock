//
//  RunningApps.swift
//  Menu Bar Dock
//
//  Created by Ethan Sarif-Kattan on 12/04/2021.
//  Copyright © 2021 Ethan Sarif-Kattan. All rights reserved.
//

import Cocoa

protocol RunningAppsUserPrefsDataSource: AnyObject {
 	var hideFinderFromRunningApps: Bool { get }
	var hideActiveAppFromRunningApps: Bool { get }
	var maxRunningApps: Int { get }
    var regularAppsUrls: [URL] { get }
	var runningAppsSortingMethod: RunningAppsSortingMethod { get }
}

class RunningApps {
	public var apps: [RunningApp] = [] // state not getter for efficiency, will be ordered correctly

	private var ordering: [String] = [] // array of ids least to most recently activated

	// The app that most recently activated, captured from the activation notification
	// payload (via handleAppActivation, which AppTracker feeds with the authoritative
	// NSRunningApplication from the notification). We use THIS for the "hide active app"
	// filter instead of reading NSWorkspace.shared.frontmostApplication live during
	// populateApps(). On macOS 14+ (cooperative activation) frontmostApplication isn't
	// updated synchronously with the activation notification, so a live read during
	// populateApps() — which runs FROM that very notification — could return the stale
	// previous frontmost app and hide the wrong app (or fail to hide the active one).
	// Tracking the payload here removes that race.
	// Limitation: this is only set once an activation has been observed since launch.
	// Before the first activation it is nil and we fall back to frontmostApplication
	// (best effort for the very first populateApps() at init time).
	private var lastActivatedApp: NSRunningApplication?

	weak var userPrefsDataSource: RunningAppsUserPrefsDataSource!

	public var limit: Int {
 		if userPrefsDataSource.maxRunningApps == 0 && userPrefsDataSource.regularAppsUrls.count == 0 {
			// we need to show at least one app in the menu bar, or user won't be able to access preferences!
			return 1
		}
		return userPrefsDataSource.maxRunningApps
	}

	init(
		userPrefsDataSource: RunningAppsUserPrefsDataSource,
		runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications
	) {
		self.userPrefsDataSource = userPrefsDataSource
		populateApps(runningApplications: runningApplications)
		ordering = apps.map { $0.id } // Seed history from the icons shown at startup.
		if userPrefsDataSource.runningAppsSortingMethod == .mostRecentOnLeft {
			ordering.reverse() // History is always oldest first, even when the displayed list is newest first.
		}
		// the reason it's not ordered straight away: https://trello.com/c/ZFs3C32g
  	}

	func update(runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications) {
		populateApps(runningApplications: runningApplications)
	}

	/// Records an activation as the active app and, for regular apps, as the most recent in the history. A caller that rebuilds `apps` itself before anything reads it can pass `refreshApps: false`. — Claude Fable 5.2
	func handleAppActivation(runningApp: NSRunningApplication, refreshApps: Bool = true) {
		// DEBUG: snapshot ordering BEFORE mutation so the log shows the before->after
		// transition for each activation (the core thing we need to diagnose a
		// "wrong order" report). `shortIds` keeps the line readable (app names only).
		let before = DebugLog.shared.isEnabled ? shortIds(ordering) : "" // Only the log line reads this, so skip parsing every id while logging is off.
		self.lastActivatedApp = runningApp // authoritative "currently active app" from the activation notification — used by the hide-active-app filter to avoid a racy frontmostApplication read
		if runningApp.activationPolicy == .regular { // Menu-bar-only apps update active-app truth but must not add invisible entries to recency history.
			let runningApp = RunningApp(app: runningApp) // to get id
			self.ordering.removeAll(where: { $0 == runningApp.id })
			self.ordering.append(runningApp.id) // needs this order for it to populate from the most helpful side correctly
		}
		DebugLog.shared.log("[ordering] handleAppActivation lastActivated=\(lastActivatedApp?.localizedName ?? "?")  before=\(before)  after=\(shortIds(ordering))")
		if refreshApps { update() }
	}

	/// Removes a quit app from the history once no other live process of it remains in `runningApplications`. `refreshApps` works as in `handleAppActivation`. — Claude Fable 5.2
	func handleAppQuit(runningApp: NSRunningApplication, runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications, refreshApps: Bool = true) {
		// DEBUG: snapshot ordering before/after handling the quit.
		let before = DebugLog.shared.isEnabled ? shortIds(ordering) : "" // As in handleAppActivation: only the log line reads this.
		let runningApp = RunningApp(app: runningApp) // to get id
		let hasSurvivingProcess = runningApplications.contains { !$0.isTerminated && $0.processIdentifier != runningApp.app.processIdentifier && RunningApp(app: $0).id == runningApp.id }
		if !hasSurvivingProcess { // A temporary process can quit while the same app stays open; keep its last-used position until the final process exits.
			self.ordering.removeAll(where: { $0 == runningApp.id })
		}
		DebugLog.shared.log("[ordering] handleAppQuit \(hasSurvivingProcess ? "retained" : "removed") id-tail=\(shortId(runningApp.id))  before=\(before)  after=\(shortIds(ordering))")
		if refreshApps { update(runningApplications: runningApplications) }
	}

	private func populateApps(runningApplications: [NSRunningApplication] = NSWorkspace.shared.runningApplications) {
		if limit == 0 {
			apps = [] // for efficiency
			return
		}

		// Apps with no activation history belong on the oldest side of each recent-app layout so they cannot displace the newest app when the limit is applied (voice 4442).
		let eligibleApps = runningApplications.map { RunningApp(app: $0) }.filter { canShowRunningApp(app: $0) }
		switch userPrefsDataSource.runningAppsSortingMethod {
		case .mostRecentOnRight:
			apps = Array(eligibleApps.reorder(by: ordering, unorderedGoTo: .start).suffix(limit))
		case .mostRecentOnLeft:
			apps = Array(eligibleApps.reorder(by: ordering.reversed(), unorderedGoTo: .end).prefix(limit))
		case .consistent:
			apps = Array(eligibleApps.sorted { $0.id < $1.id }.suffix(limit)) // Background apps have no activation history. Include them in the same fixed ordering before applying the existing limit.
		}

		// DEBUG: log the FINAL shown apps (in left->right display order), the
		// limit, and the sorting method, so "why is the order / set wrong" is
		// answerable straight from the log.
		let methodStr: String
		switch userPrefsDataSource.runningAppsSortingMethod {
		case .mostRecentOnRight: methodStr = "mostRecentOnRight"
		case .mostRecentOnLeft: methodStr = "mostRecentOnLeft"
		case .consistent: methodStr = "consistent"
		}
		DebugLog.shared.log("[populate] shown(\(apps.count)/limit \(limit)) method=\(methodStr): \(apps.map { shortId($0.id) })")
	}

	private func canShowRunningApp(app: RunningApp) -> Bool {
		// The terminating process can remain in the workspace snapshot during its
		// quit callback; it must not keep an icon or consume a running-app slot.
		if app.app.isTerminated { return false }
		// Each early-return logs WHY an app was excluded so a "missing app X"
		// report is answerable from the log. Cheap: only the excluded path logs.
		if app.app.activationPolicy != .regular {
			// Don't log Menu Bar Dock excluding itself / the dozens of system
			// accessory processes on every populate — too noisy. The activation
			// log already captures accessory ACTIVATIONS, which is what matters.
			return false
		}
		if app.app.bundleIdentifier == Constants.App.finderBundleId && userPrefsDataSource.hideFinderFromRunningApps {
			DebugLog.shared.log("[exclude] Finder (rule: hide-finder)")
			return false
		}
		if userPrefsDataSource.hideActiveAppFromRunningApps == false {return true}
		// Hide-active-app path (DEFAULT on). Compare against lastActivatedApp (captured
		// from the activation-notification payload) rather than reading
		// NSWorkspace.shared.frontmostApplication live here. populateApps() typically
		// runs synchronously off the activation notification, and on macOS 14+
		// cooperative activation frontmostApplication may not yet reflect the app that
		// just activated — a live read could hide the wrong app. Fall back to
		// frontmostApplication only before the first activation has been observed
		// (lastActivatedApp == nil), e.g. the initial populateApps() at launch.
		let activeApp = lastActivatedApp ?? NSWorkspace.shared.frontmostApplication
		let shown = (app.app != activeApp)
		if !shown {
			// This app is the one we consider "active" so it's hidden. Logging the
			// SOURCE of the active-app truth (notification payload vs the
			// frontmostApplication fallback) helps diagnose the former accessory-
			// staleness bug: dropping accessory activations left lastActivatedApp
			// stale and hid the WRONG app here.
			let src = lastActivatedApp != nil ? "lastActivatedApp" : "frontmostApplication(fallback)"
			DebugLog.shared.log("[exclude] \(app.app.localizedName ?? "?") (rule: hide-active-app; active=\(activeApp?.localizedName ?? "?") via \(src))")
		}
		return shown
	}

	// MARK: - Debug helpers (readable ids in the log)

	// The "id" is bundleURL.absoluteString (a long file:// URL). For logs we only
	// want a short, human-recognisable tail — the .app bundle name — so lines
	// stay scannable. Falls back to the raw id if we can't extract a tail.
	private func shortId(_ id: String) -> String {
		guard let url = URL(string: id) else { return id }
		return url.deletingPathExtension().lastPathComponent // e.g. "Safari"
	}

	private func shortIds(_ ids: [String]) -> String {
		"[" + ids.map { shortId($0) }.joined(separator: ", ") + "]"
	}

}

enum RunningAppsSortingMethod: Int {
	case mostRecentOnRight = 0
	case mostRecentOnLeft = 1
	case consistent = 2
}

enum SideToShowRunningApps: String {
	case left = "left"
	case right = "right"
}
