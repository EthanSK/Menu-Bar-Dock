//
//  MenuBarItems.swift
//  Menu Bar Dock
//
//  Created by Ethan Sarif-Kattan on 10/04/2021.
//  Copyright © 2021 Ethan Sarif-Kattan. All rights reserved.
//

import Cocoa

protocol MenuBarItemsUserPrefsDataSource: AnyObject {
	var appOpeningMethods: [String: AppOpeningMethod] { get }
	var itemSlotWidth: CGFloat { get }
	var appIconSize: CGFloat { get }
    var preserveAppOrder: Bool { get }
    var rightClickByDefault: Bool { get }
}

protocol MenuBarItemsDelegate: AnyObject {
	func didOpenPreferencesWindow()
	func didCheckForUpdates()
	func didSetAppOpeningMethod(_ method: AppOpeningMethod?, _ app: OpenableApp)
}

class MenuBarItems {
    enum UpdateReason: String {
        case startup, preferences
        case modelChange = "model-change"
        case activation = "application-activated"
        case launch = "application-launched"
        case quit = "application-terminated"
    }

	public weak var userPrefsDataSource: MenuBarItemsUserPrefsDataSource!
	public weak var delegate: MenuBarItemsDelegate?

	private(set) var items: [MenuBarItem] // ordered left to right
    private var updateSerial: UInt64 = 0
    private var observers = [NSObjectProtocol]()
    private var placementQueued = false
    private var manuallyPlaced = false
    private weak var hoveredButton: NSTrackingArea?

	init(
		userPrefsDataSource: MenuBarItemsUserPrefsDataSource
 	) {
		self.userPrefsDataSource = userPrefsDataSource
		items = []
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self = self, !self.manuallyPlaced, !self.placementQueued,
                      let window = note.object as? NSWindow,
                      self.items.contains(where: { $0.statusItem.button?.window === window }) else { return }
                self.placementChanged()
            })
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

	/*
	KNOWN ISSUE: After opening some apps, then closing some, there will be a gap of
	empty space where the items of length 0 are (because they are trying to be hidden).
	There is nothing currently we can do to stop this, the alternative is using statusItem.isVisible = false,
	but then that causes the items to not restore to their correct, user-defined positions on the menu
	bar...It is therefore recommended to only drag N apps to the right, where N is a
	relatively small number that is ideally less than the number of apps you would tend
	to have running at any given time
	*/
	func update(
		openableApps: OpenableApps,
        reason: UpdateReason = .modelChange
 	) {
        manuallyPlaced = false
        updateSerial &+= 1
        let updateID = updateSerial
        // Breadcrumbs identify the last entered/completed mutation without
        // forcing layout. The AppKit-only crash stacks did not name our caller.
        DebugLog.shared.diagnostic("update=\(updateID) begin reason=\(reason.rawValue) apps=\(openableApps.apps.count) slots=\(items.count) width=\(userPrefsDataSource.itemSlotWidth) icon=\(userPrefsDataSource.appIconSize) preserveOrder=\(userPrefsDataSource.preserveAppOrder)", checkpoint: true)
		DebugLog.shared.diagnostic("update=\(updateID) sorting existing slots=\(items.count)")
		sortItems() // Sort existing windows once for efficiency. New native items have placeholder positions, so preserve their left-hand insertion order below until later updates.
        DebugLog.shared.diagnostic("update=\(updateID) sorted")
		createEnoughStatusItems(openableApps: openableApps)
		DebugLog.shared.diagnostic("update=\(updateID) created slots=\(items.count)")

		// try and populate the rightmost items since new ones are added to the left of the menu bar
		for (index, app) in openableApps.apps.enumerated() {
			let offset = items.count - openableApps.apps.count
			let item = items[index + offset]
            DebugLog.shared.diagnostic("update=\(updateID) slot=\(index + offset) show app=\(app.bundleId ?? "unknown")")
			showItem(item: item)
			item.update(for: app, appIconSize: userPrefsDataSource.appIconSize, slotWidth: userPrefsDataSource.itemSlotWidth, reusePin: reason == .activation)
		}

		// hide the leftmost items not being used (so the weird gap glitch is as left as possible)
		for index in 0...items.count - openableApps.apps.count - 1 {
			let item = items[index]
            DebugLog.shared.diagnostic("update=\(updateID) slot=\(index) reset/hide")
			item.reset()
			hideItem(item: item)
		}
        DebugLog.shared.diagnostic("update=\(updateID) completed slots=\(items.count)", checkpoint: true)
	}

    @objc private func mouseEntered(_ event: NSEvent) {
        hoveredButton = event.trackingArea
    }

    @objc private func mouseExited(_ event: NSEvent) {
        guard let area = event.trackingArea, area === hoveredButton else { return }
        hoveredButton = nil
        // A slot move may arrive only after mouse-up. The exit event itself can
        // lack Command, so check the live input state as the pointer leaves.
        // Found by Opus 5.6, Fable 5.2 and Gemini 4 Neon. Fixed by GPT-6.3 Astra.
        buttonExited(buttons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
    }

    func buttonExited(buttons: Int, modifiers: NSEvent.ModifierFlags) {
        if buttons & 1 != 0 && modifiers.contains(.command) { manuallyPlaced = true }
    }

    func placementChanged() {
        guard !manuallyPlaced, !placementQueued else { return }
        placementQueued = true
        // Let AppKit finish button and menu tracking. Never capture a previous list.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            guard let self = self else { return }
            self.placementQueued = false
            guard !self.manuallyPlaced else { return }
            self.reconcilePlacement()
        }
    }

    struct Placement {
        let screen: ObjectIdentifier
        let frame: NSRect
    }

    func placement(of item: MenuBarItem) -> Placement? {
        guard let window = item.statusItem.button?.window, window.isVisible, !window.frame.isEmpty,
              let screen = window.screen, screen.frame.contains(window.frame) else { return nil }
        return Placement(screen: ObjectIdentifier(screen), frame: window.frame)
    }

    private func reconcilePlacement() {
        // Misplaced icons: macOS can move slots *after* we fill them. Keep the app
        // order and change only bindings, without touching lengths or the spare.
        // Found and fixed by GPT-6.3 Astra.
        guard let prefs = userPrefsDataSource else { return }
        var visible: [(index: Int, bounds: NSRect)] = []
        var display: ObjectIdentifier?
        for (index, item) in items.enumerated() where item.app != nil {
            guard let placement = placement(of: item) else { continue }
            if let display = display, placement.screen != display { return }
            display = placement.screen
            visible.append((index, placement.frame))
        }
        guard zip(visible, visible.dropFirst()).contains(where: { $0.bounds.minX > $1.bounds.minX }) else { return }

        // Overflow can stack windows on one edge. Leave every overlapping
        // binding in place, including nested or partially overlapping frames.
        let ordered = visible.sorted { $0.bounds.minX < $1.bounds.minX }
        var rightEdge = -CGFloat.infinity
        var distinct = [Int]()
        for (i, slot) in ordered.enumerated() {
            let nextEdge = i + 1 < ordered.count ? ordered[i + 1].bounds.minX : CGFloat.infinity
            if slot.bounds.minX >= rightEdge && slot.bounds.maxX <= nextEdge {
                distinct.append(slot.index)
            }
            rightEdge = max(rightEdge, slot.bounds.maxX)
        }

        // Snapshot the whole permutation before the first rebind changes an app.
        let changes = zip(distinct.sorted(), distinct).compactMap { rank, source -> (Int, MenuBarItem, OpenableApp)? in
            guard rank != source, let app = items[rank].app else { return nil }
            return (rank, items[source], app)
        }
        guard !changes.isEmpty else { return }
        DebugLog.shared.diagnostic("update=\(updateSerial) placement changed=\(changes.count) slots=\(items.count)")
        for (rank, item, _) in changes { items[rank] = item }
        for (_, item, app) in changes {
            item.assignContent(for: app, appIconSize: prefs.appIconSize,
                               slotWidth: prefs.itemSlotWidth, reusePin: false)
        }
    }

	private func createEnoughStatusItems(openableApps: OpenableApps) {
		let origItemCount = items.count
        guard origItemCount <= openableApps.apps.count else { return }
        placementChanged()
		for _ in origItemCount...openableApps.apps.count { // we loop to count not count - 1 so the sort order is always correct as it has sorted one item in advance. https://trello.com/c/Jz312bga
			let statusItem = NSStatusBar.system.statusItem(withLength: userPrefsDataSource.itemSlotWidth)
			let item = MenuBarItem(
				statusItem: statusItem,
                userPrefsDataSource: self
 			)
			item.delegate = self
            // Track only our own buttons. Leave enabledDuringMouseDrag off so
            // a drag starting elsewhere doesn't count as manual placement.
            // Found by Gemini 4 Neon. Fixed by GPT-6.3 Astra.
            statusItem.button?.addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
			items.insert(item, at: 0) // New native status items appear to the left. Never remove existing items, which would reset user-defined placement; only add and reuse slots.
		}
	}

	private func hideItem(item: MenuBarItem) {
		item.statusItem.length = 0

		if #available(OSX 10.12, *) {
            if userPrefsDataSource.preserveAppOrder == false {
                item.statusItem.isVisible = false // this prevents the item from remembering its position Thanks Apple.
            }
		}
	}

	private func showItem(item: MenuBarItem) {
		item.statusItem.length = userPrefsDataSource.itemSlotWidth

		if #available(OSX 10.12, *) {
			item.statusItem.isVisible = true // Don't remove this, no harm, only has benefits
		}
	}

	private func sortItems() { // sorts items array such that order matches that of actual status items being displayed
		items = items.sorted {$0.position < $1.position}
	}
}

extension MenuBarItems: MenuBarItemDataSource {
    var rightClickByDefault: Bool {
        return userPrefsDataSource.rightClickByDefault
    }

	func appOpeningMethod(for app: OpenableApp) -> AppOpeningMethod? {
		return userPrefsDataSource.appOpeningMethods[app.id]
	}
}

extension MenuBarItems: MenuBarItemDelegate {
	func didOpenPreferencesWindow() {
		delegate?.didOpenPreferencesWindow()
	}

	func didCheckForUpdates() {
		delegate?.didCheckForUpdates()
	}

	func didSetAppOpeningMethod(_ method: AppOpeningMethod?, _ app: OpenableApp) {
		delegate?.didSetAppOpeningMethod(method, app)
	}
}
