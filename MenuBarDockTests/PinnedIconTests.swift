import XCTest
@testable import Menu_Bar_Dock

extension MenuBarDockTests {
    func testUnchangedPinReusesDrawingButRebindsClicksAndKeepsOpenMenuTarget() throws {
        let status = NSStatusBar.system.statusItem(withLength: 30)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let dataSource = MenuBarItemDataSourceStub()
        let item = MenuBarItem(statusItem: status, userPrefsDataSource: dataSource)
        let pin = RegularApp(bundle: .main, icon: NSImage(size: NSSize(width: 32, height: 32)), name: "Pin")
        let first = RecordingRunningApplication()
        let second = RecordingRunningApplication()
        pin.runningApp = first
        item.update(for: OpenableApp(regularApp: pin, appOpeningMethod: .launch), appIconSize: 40, slotWidth: 30)
        let oldMenu = try XCTUnwrap(item.makeDropdownMenu())
        let view = try XCTUnwrap(status.button?.subviews.first as? NSImageView)
        pin.runningApp = second
        pin.name = "Renamed"
        let replacement = OpenableApp(regularApp: pin, appOpeningMethod: .launch)
        item.update(for: replacement, appIconSize: 40, slotWidth: 30, reusePin: true)
        XCTAssertTrue(view === status.button?.subviews.first)
        XCTAssertTrue(item.app === replacement)
        XCTAssertEqual(status.button?.accessibilityLabel(), "Renamed")
        let newMenu = try XCTUnwrap(item.makeDropdownMenu())
        for menu in [oldMenu, newMenu] {
            menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.keyEquivalent == "q" }))
        }
        XCTAssertEqual(first.quitCount, 1)
        XCTAssertEqual(second.quitCount, 1)
    }

    func testPinRepaintsWhenArtworkGeometryOrSlotChangesAndOnFullRefresh() throws {
        let status = NSStatusBar.system.statusItem(withLength: 30)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let dataSource = MenuBarItemDataSourceStub()
        let item = MenuBarItem(statusItem: status, userPrefsDataSource: dataSource)
        let source = NSImage(size: NSSize(width: 32, height: 32))
        let pin = RegularApp(bundle: .main, icon: source, name: "Pin")
        XCTAssertFalse(pin.icon === source)
        let app = OpenableApp(regularApp: pin, appOpeningMethod: .launch)
        func repaint(_ size: CGFloat = 40, _ width: CGFloat = 30, reuse: Bool = true, line: UInt = #line) throws {
            let old = status.button?.subviews.first
            item.update(for: app, appIconSize: size, slotWidth: width, reusePin: reuse)
            let view = try XCTUnwrap(status.button?.subviews.first as? NSImageView)
            XCTAssertFalse(old === view, line: line)
            XCTAssertEqual(status.length, width, line: line)
            XCTAssertEqual(view.frame.width, size, line: line)
            // AppKit may add private layout subviews during a width change.
            let badges = view.subviews.compactMap { $0 as? NSImageView }
            XCTAssertEqual(badges.count, app.instanceNumber == nil ? 0 : 1, line: line)
        }
        try repaint()
        app.instanceNumber = 2
        try repaint()
        app.instanceNumber = 12
        try repaint()
        app.instanceNumber = nil
        try repaint()
        app.icon = NSImage(size: source.size)
        try repaint()
        app.icon.isTemplate = true
        try repaint()
        app.icon.addRepresentation(NSCustomImageRep(size: source.size, flipped: false) { _ in true })
        try repaint()
        app.bundleUrl = URL(fileURLWithPath: "/elsewhere/Pin.app")
        try repaint()
        try repaint(38)
        try repaint(38, 28)
        try repaint(38, 28, reuse: false)
        status.button?.subviews.first?.removeFromSuperview()
        try repaint(38, 28)
        item.reset()
        XCTAssertNil(item.app)
        try repaint(38, 28)
        let live = OpenableApp(bundleId: app.bundleId, icon: app.icon, bundleUrl: app.bundleUrl, name: app.name,
                               id: app.id, appOpeningMethod: nil, runningApplication: nil)
        for _ in 0..<2 {
            let old = status.button?.subviews.first
            item.update(for: live, appIconSize: 38, slotWidth: 28, reusePin: true)
            XCTAssertFalse(old === status.button?.subviews.first)
        }
    }

    func testActivationReusesOnlyMatchingPinsAndRepaintsAfterAnOverrideOrAppearanceChange() throws {
        let prefs = UserPrefs()
        let url = Bundle.main.bundleURL
        prefs.regularAppsUrls = [url]
        let pins = RegularApps(userPrefsDataSource: prefs)
        let running = RunningApps(userPrefsDataSource: prefs, runningApplications: [])
        let shown = OpenableApps(userPrefsDataSource: prefs, runningApps: running, regularApps: pins)
        let bar = MenuBarItems(userPrefsDataSource: prefs)
        defer { bar.items.forEach { NSStatusBar.system.removeStatusItem($0.statusItem) } }
        func draw(_ reason: MenuBarItems.UpdateReason) throws -> NSImageView {
            shown.update(runningApps: running, regularApps: pins, runningApplications: [])
            bar.update(openableApps: shown, reason: reason)
            let slot = try XCTUnwrap(bar.items.first { $0.app != nil })
            XCTAssertTrue(slot.app === shown.apps.first)
            return try XCTUnwrap(slot.statusItem.button?.subviews.first as? NSImageView)
        }
        var previous = try draw(.startup)
        for reason in [MenuBarItems.UpdateReason.launch, .quit, .preferences, .modelChange] {
            let fresh = try draw(reason)
            XCTAssertFalse(fresh === previous)
            previous = fresh
        }
        let button = try XCTUnwrap(bar.items.first { $0.app != nil }?.statusItem.button)
        button.appearance = NSAppearance(named: .darkAqua)
        let dark = try draw(.activation)
        XCTAssertFalse(dark === previous)
        button.appearance = NSAppearance(named: .aqua)
        let light = try draw(.activation)
        XCTAssertFalse(dark === light)
        prefs.appIconOverrides[url.absoluteString] = try png(16)
        let custom = try draw(.activation)
        XCTAssertFalse(custom === light)
        XCTAssertTrue(try draw(.activation) === custom)
        prefs.appIconOverrides[url.absoluteString] = try png(32)
        let changed = try draw(.activation)
        XCTAssertFalse(changed === custom)
        prefs.appIconOverrides.removeAll()
        XCTAssertFalse(try draw(.activation) === changed)
        XCTAssertTrue(shown.apps.first?.icon === pins.apps.first?.icon)
    }

    func testActivationAfterEmptyingAndRefillingBothKindsOfSlot() throws {
        for preserve in [false, true] {
            let prefs = UserPrefs()
            prefs.preserveAppOrder = preserve
            let pins = RegularApps(userPrefsDataSource: prefs)
            let running = RunningApps(userPrefsDataSource: prefs, runningApplications: [])
            let shown = OpenableApps(userPrefsDataSource: prefs, runningApps: running, regularApps: pins)
            let bar = MenuBarItems(userPrefsDataSource: prefs)
            defer { bar.items.forEach { NSStatusBar.system.removeStatusItem($0.statusItem) } }
            let pin = RegularApp(bundle: .main, icon: NSImage(size: NSSize(width: 32, height: 32)), name: "Pin")
            for reason in [MenuBarItems.UpdateReason.startup, .launch, .quit, .preferences, .activation] {
                let entry = OpenableApp(regularApp: pin, appOpeningMethod: .launch)
                shown.apps = [entry]
                bar.update(openableApps: shown, reason: reason)
                let slot = try XCTUnwrap(bar.items.first { $0.app === entry })
                XCTAssertTrue(slot.statusItem.isVisible)
                XCTAssertEqual(slot.statusItem.length, prefs.itemSlotWidth)
                XCTAssertNotNil(slot.statusItem.button?.subviews.first as? NSImageView)
                shown.apps = []
                bar.update(openableApps: shown, reason: .activation)
                XCTAssertNil(slot.app)
                XCTAssertNil(slot.makeDropdownMenu())
                XCTAssertEqual(slot.statusItem.length, 0)
                XCTAssertEqual(slot.statusItem.isVisible, preserve)
            }
        }
    }

    private func png(_ pixels: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testSavedIconCacheFollowsSamePathReplacementRemovalAndInvalidData() throws {
        let prefs = UserPrefs()
        let url = Bundle.main.bundleURL
        let key = url.absoluteString
        prefs.appIconOverrides[key] = try png(16)
        let first = try XCTUnwrap(prefs.iconOverride(forAppAt: url))
        XCTAssertTrue(first === prefs.iconOverride(forAppAt: url))
        prefs.appIconOverrides[key] = try png(32)
        let second = try XCTUnwrap(prefs.iconOverride(forAppAt: url))
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.representations.first?.pixelsWide, 32)
        prefs.appIconOverrides[key] = Data([0])
        XCTAssertNil(prefs.iconOverride(forAppAt: url))
        prefs.appIconOverrides[key] = try png(16)
        XCTAssertNotNil(prefs.iconOverride(forAppAt: url))
        prefs.appIconOverrides.removeAll()
        XCTAssertNil(prefs.iconOverride(forAppAt: url))
    }
}

extension MenuBarDockTests {
    private final class TestBar: MenuBarItems {
        var placements = [ObjectIdentifier: Placement]()
        var reads = 0

        override func placement(of item: MenuBarItem) -> Placement? {
            reads += 1
            return placements[ObjectIdentifier(item)]
        }

        func place(_ xs: [Int?], width: Int = 30) {
            placements.removeAll()
            let occupied = items.filter { $0.app != nil }
            XCTAssertEqual(xs.count, occupied.count)
            for (item, x) in zip(occupied, xs) {
                guard let x = x else { continue }
                placements[ObjectIdentifier(item)] = Placement(screen: ObjectIdentifier(self),
                    frame: NSRect(x: x, y: 0, width: width, height: 22))
            }
        }
    }

    private final class OrderFixture {
        let prefs = UserPrefs()
        let bar: TestBar
        let model: OpenableApps
        var occupied: [MenuBarItem] { bar.items.filter { $0.app != nil } }

        init(_ count: Int, preserve: Bool = true) {
            prefs.regularAppsUrls = []
            prefs.preserveAppOrder = preserve
            let running = RunningApps(userPrefsDataSource: prefs, runningApplications: [])
            let pins = RegularApps(userPrefsDataSource: prefs)
            model = OpenableApps(userPrefsDataSource: prefs, runningApps: running, regularApps: pins)
            model.apps = (0..<count).map { i in
                let pin = RegularApp(bundle: .main, icon: NSImage(size: NSSize(width: 24, height: 24)), name: "Pin \(i)")
                pin.runningApp = RecordingRunningApplication()
                return OpenableApp(regularApp: pin, appOpeningMethod: .launch)
            }
            bar = TestBar(userPrefsDataSource: prefs)
            bar.update(openableApps: model, reason: .startup)
        }

        deinit {
            bar.items.forEach { NSStatusBar.system.removeStatusItem($0.statusItem) }
        }
    }

    private func finishPlacement() {
        let done = expectation(description: "Default run-loop turn")
        RunLoop.main.perform(inModes: [.default]) { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    func testLateMoveRebindsOnlyChangedSlotsWithoutMovingSpareOrRetargetingAnOpenMenu() throws {
        for preserve in [true, false] {
            let fixture = OrderFixture(4, preserve: preserve)
            let bar = fixture.bar
            let slots = fixture.occupied
            let spare = try XCTUnwrap(bar.items.first)
            let oldViews = slots.map { $0.statusItem.button?.subviews.first }
            let widths = bar.items.map { $0.statusItem.length }
            let oldMenu = try XCTUnwrap(slots[2].makeDropdownMenu())
            bar.place([0, 30, 60, 90])
            finishPlacement()
            bar.place([30, 60, 0, 90])
            let window = try XCTUnwrap(slots[2].statusItem.button?.window)
            NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
            finishPlacement()
            XCTAssertTrue(bar.items.first === spare)
            XCTAssertNil(spare.app)
            XCTAssertEqual(bar.items.map { $0.statusItem.length }, widths)
            XCTAssertTrue(fixture.occupied.elementsEqual([slots[2], slots[0], slots[1], slots[3]], by: { $0 === $1 }))
            for (i, item) in fixture.occupied.enumerated() {
                XCTAssertTrue(item.app === fixture.model.apps[i])
                XCTAssertEqual(item.statusItem.button?.accessibilityLabel(), "Pin \(i)")
                XCTAssertEqual(slots[i].statusItem.button?.subviews.first === oldViews[i], i == 3)
            }
            let newMenu = try XCTUnwrap(slots[2].makeDropdownMenu())
            for menu in [oldMenu, newMenu] {
                menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.keyEquivalent == "q" }))
            }
            XCTAssertEqual(fixture.model.apps.map { ($0.runningApplication as? RecordingRunningApplication)?.quitCount }, [1, 0, 1, 0])
            let settled = fixture.occupied.map { $0.statusItem.button?.subviews.first }
            bar.reads = 0
            for _ in 0..<30 {
                NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
            }
            XCTAssertEqual(bar.reads, 0)
            finishPlacement()
            XCTAssertEqual(bar.reads, 4)
            XCTAssertTrue(settled.elementsEqual(fixture.occupied.map { $0.statusItem.button?.subviews.first }, by: { $0 === $1 }))
        }
    }

    func testHiddenTiedAndOverlappingSlotsStayBoundWhileOtherSlotsRecover() {
        let fixture = OrderFixture(8)
        let slots = fixture.occupied
        let bar = fixture.bar
        bar.place([nil, 0, 0, 28, 60, 150, 90, 120])
        finishPlacement()
        XCTAssertTrue(fixture.occupied.elementsEqual([0, 1, 2, 3, 4, 6, 7, 5].map { slots[$0] }, by: { $0 === $1 }))
        XCTAssertTrue(fixture.occupied.compactMap { $0.app }.elementsEqual(fixture.model.apps, by: { $0 === $1 }))
        bar.place([nil, nil, nil, nil, nil, nil, nil, nil])
        bar.placementChanged()
        finishPlacement()
        XCTAssertEqual(Set(bar.items.map(ObjectIdentifier.init)).count, 9)
        let beforeReveal = fixture.occupied
        bar.place([210, 180, 150, 120, 90, 60, 30, 0])
        bar.placementChanged()
        finishPlacement()
        XCTAssertTrue(fixture.occupied.elementsEqual(beforeReveal.reversed(), by: { $0 === $1 }))
        XCTAssertTrue(fixture.occupied.compactMap { $0.app }.elementsEqual(fixture.model.apps, by: { $0 === $1 }))
    }

    func testTrackingKeepsClickTargetUntilTheDefaultRunLoopResumes() {
        let fixture = OrderFixture(3)
        let slots = fixture.occupied
        let bar = fixture.bar
        bar.place([0, 30, 60])
        finishPlacement()
        var tracked = false
        RunLoop.main.perform(inModes: [.eventTracking]) {
            bar.place([30, 60, 0])
            bar.placementChanged()
            RunLoop.main.perform(inModes: [.eventTracking]) {
                tracked = true
                XCTAssertTrue(slots[2].app === fixture.model.apps[2])
            }
        }
        let deadline = Date(timeIntervalSinceNow: 1)
        while !tracked && Date() < deadline {
            RunLoop.main.run(mode: .eventTracking, before: deadline)
        }
        XCTAssertTrue(tracked)
        finishPlacement()
        XCTAssertTrue(slots[2].app === fixture.model.apps[0])
    }

    func testDisplayTransitionWaitsForComparableFramesAndUsesLatestBindings() {
        let fixture = OrderFixture(3)
        let bar = fixture.bar
        let slots = fixture.occupied
        bar.place([90, 60, 30])
        bar.placements[ObjectIdentifier(slots[1])] = .init(screen: ObjectIdentifier(fixture), frame: NSRect(x: -30, y: 0, width: 30, height: 22))
        finishPlacement()
        XCTAssertTrue(slots.elementsEqual(fixture.occupied, by: { $0 === $1 }))
        bar.placementChanged()
        fixture.model.apps.reverse()
        bar.update(openableApps: fixture.model, reason: .activation)
        let refreshed = fixture.occupied
        bar.place([-30, 0, -60])
        finishPlacement()
        XCTAssertTrue(fixture.occupied.elementsEqual([refreshed[2], refreshed[0], refreshed[1]], by: { $0 === $1 }))
        XCTAssertTrue(fixture.occupied.compactMap { $0.app }.elementsEqual(fixture.model.apps, by: { $0 === $1 }))
    }

    func testPendingMoveSurvivesEmptyListAndRefillWithoutRevivingOldApps() {
        let fixture = OrderFixture(4)
        let bar = fixture.bar
        let apps = fixture.model.apps
        let ids = Set(bar.items.map(ObjectIdentifier.init))
        bar.place([90, 60, 30, 0])
        fixture.model.apps = []
        bar.update(openableApps: fixture.model, reason: .preferences)
        finishPlacement()
        XCTAssertTrue(fixture.occupied.isEmpty)
        XCTAssertTrue(bar.items.allSatisfy { $0.statusItem.button?.accessibilityLabel() == nil })
        for count in 1...4 {
            fixture.model.apps = Array(apps.suffix(count).reversed())
            bar.update(openableApps: fixture.model, reason: .launch)
            bar.place((0..<count).reversed().map { $0 * 30 })
            bar.placementChanged()
            finishPlacement()
            XCTAssertEqual(Set(bar.items.map(ObjectIdentifier.init)), ids)
            XCTAssertTrue(fixture.occupied.compactMap { $0.app }.elementsEqual(fixture.model.apps, by: { $0 === $1 }))
        }
    }

    func testButtonTrackingIgnoresOtherDragsAndCommandWithoutTheLeftButton() throws {
        let fixture = OrderFixture(3)
        let bar = fixture.bar
        let slots = fixture.occupied
        for slot in slots {
            let button = try XCTUnwrap(slot.statusItem.button)
            let areas = button.trackingAreas.filter { $0.owner as? MenuBarItems === bar }
            XCTAssertEqual(areas.count, 1)
            let area = try XCTUnwrap(areas.first)
            XCTAssertTrue(area.options.contains([.activeAlways, .inVisibleRect, .mouseEnteredAndExited]))
            XCTAssertFalse(area.options.contains(.enabledDuringMouseDrag))
        }
        bar.place([30, 60, 0])
        bar.buttonExited(buttons: 1, modifiers: [])
        bar.buttonExited(buttons: 0, modifiers: .command)
        bar.buttonExited(buttons: 2, modifiers: .command)
        finishPlacement()
        XCTAssertTrue(fixture.occupied.first === slots[2])
    }

    func testCommandDragCancelsAnAlreadyQueuedRepairUntilNextUpdate() {
        let fixture = OrderFixture(3)
        let bar = fixture.bar
        let slots = fixture.occupied
        bar.place([30, 60, 0])
        bar.buttonExited(buttons: 1, modifiers: .command)
        bar.placementChanged()
        finishPlacement()
        XCTAssertTrue(fixture.occupied.elementsEqual(slots, by: { $0 === $1 }))
        bar.update(openableApps: fixture.model, reason: .activation)
        let refreshed = fixture.occupied
        bar.place([30, 60, 0])
        bar.placementChanged()
        finishPlacement()
        XCTAssertTrue(fixture.occupied.first === refreshed[2])
    }

    func testSharedAppReferenceCannotLoseASlotAndQueuedRepairDoesNotRetainOwner() {
        weak var released: TestBar?
        autoreleasepool {
            let fixture = OrderFixture(3)
            let bar = fixture.bar
            released = bar
            fixture.model.apps[1] = fixture.model.apps[0]
            bar.update(openableApps: fixture.model, reason: .modelChange)
            let ids = Set(bar.items.map(ObjectIdentifier.init))
            bar.place([30, 60, 0])
            finishPlacement()
            XCTAssertEqual(ids, Set(bar.items.map(ObjectIdentifier.init)))
            XCTAssertTrue(fixture.occupied.compactMap { $0.app }.elementsEqual(fixture.model.apps, by: { $0 === $1 }))
            bar.placementChanged()
        }
        XCTAssertNil(released)
        finishPlacement()
    }
}
