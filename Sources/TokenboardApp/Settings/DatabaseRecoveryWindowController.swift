import AppKit
import SwiftUI
import TokenboardAppLogic

/// A small standalone window for the rare case the local database needs recovery.
@MainActor
final class DatabaseRecoveryWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.title = DatabaseRecoveryPresentation.windowTitle
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let hostingController = NSHostingController(
            rootView: DatabaseRecoveryView(model: model)
                .padding(20)
                .frame(width: 360, alignment: .topLeading)
        )
        // What it says grows and shrinks with each step.
        hostingController.sizingOptions = .preferredContentSize
        window.contentViewController = hostingController
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func show() {
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        Task { await model.loadRecoveryBackups() }
    }
}
