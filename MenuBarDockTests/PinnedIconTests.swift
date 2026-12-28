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
