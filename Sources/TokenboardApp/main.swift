import AppKit

#if DEBUG
if CommandLine.arguments.dropFirst().first == "--export-mark" {
    guard CommandLine.arguments.count == 3 else {
        fputs("usage: TokenboardApp --export-mark <existing-empty-directory>\n", stderr)
        exit(64)
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let outputs: [(name: String, pixels: Int, inset: CGFloat)] = [
        ("tokenboard-mark-1024.png", 1024, 0),
        ("tokenboard-mark-128.png", 128, 0),
        ("AppIcon.png", 1024, TokenboardMark.appIconInsetFraction),
    ]
    for (name, pixels, inset) in outputs {
        guard let data = TokenboardMark.pngData(pixels: pixels, insetFraction: inset) else {
            fputs("could not render \(name)\n", stderr)
            exit(1)
        }
        do {
            try data.write(to: directory.appending(path: name), options: .withoutOverwriting)
        } catch {
            fputs("could not write \(name): \(error)\n", stderr)
            exit(1)
        }
    }
    exit(0)
}
#endif

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()
