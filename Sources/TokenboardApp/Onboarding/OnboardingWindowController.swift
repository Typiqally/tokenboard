import AppKit
import SwiftUI
import TokenboardAppLogic

@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private let firstRun: FirstRun

    init(firstRun: FirstRun) {
        self.firstRun = firstRun
        let hostingController = NSHostingController(rootView: OnboardingView(firstRun: firstRun))
        // The window follows the list.
        hostingController.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: hostingController)
        window.title = FirstRunCopy.title
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        firstRun.look()
        window?.layoutIfNeeded()
        window?.center()
        showWindow(nil)
        window?.orderFrontRegardless()
    }

    func update(isRequired: Bool) {
        if isRequired {
            present()
        } else {
            window?.orderOut(nil)
        }
    }

    /// Someone who went away to use a tool finds it listed.
    func windowDidBecomeKey(_ notification: Notification) { firstRun.look() }
}
