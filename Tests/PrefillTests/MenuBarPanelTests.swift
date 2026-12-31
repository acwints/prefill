import AppKit
import SwiftUI
import XCTest
@testable import Prefill

@MainActor
final class MenuBarPanelTests: XCTestCase {
    func testSettingsControlsRespondOnlyWhileTheirTabShows() throws {
        let panel = MenuBarPanel(
            chat: Chat(stream: StreamWatcher(), file: FileManager.default.temporaryDirectory.appendingPathComponent("MenuBarPanelTests-\(UUID().uuidString)/history.json")),
            pause: PauseModel(),
            appControl: AppFieldControl(),
            onPermissions: {}
        )
        let host = NSHostingView(rootView: panel)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 526), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle(host)

        let tabs = try XCTUnwrap(controls(in: host).compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 3 })
        // Only the settings form has a stepper.
        let setting = try XCTUnwrap(controls(in: host).compactMap { $0 as? NSStepper }.first)
        XCTAssertFalse(setting.isEnabled)

        tabs.selectedSegment = 2
        XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
        settle(host)
        XCTAssertTrue(setting.isEnabled)

        tabs.selectedSegment = 0
        XCTAssertTrue(tabs.sendAction(tabs.action, to: tabs.target))
        settle(host)
        XCTAssertFalse(setting.isEnabled)
    }

    private func settle(_ view: NSView) {
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func controls(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { [$0 as? NSControl].compactMap { $0 } + controls(in: $0) }
    }
}
