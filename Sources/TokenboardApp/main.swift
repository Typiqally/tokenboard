import AppKit
import TokenboardAppLogic

#if DEBUG
if CommandLine.arguments.dropFirst().first == "--export-mark" {
    guard CommandLine.arguments.count == 3 else {
        fputs("usage: TokenboardApp --export-mark <existing-empty-directory>\n", stderr)
        exit(64)
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let hours = DiscordPresencePresentation.dialHourCount
    let outputs: [(name: String, pixels: Int, inset: CGFloat, progress: Double)] = [
        ("tokenboard-mark-1024.png", 1024, 0, TokenboardMark.brandProgress),
        ("tokenboard-mark-128.png", 128, 0, TokenboardMark.brandProgress),
        ("AppIcon.png", 1024, TokenboardMark.appIconInsetFraction, TokenboardMark.brandProgress),
    ] + (0...hours).map {
        ("\(DiscordPresencePresentation.dialImageKey(hours: $0)).png", 1024, 0, Double($0) / Double(hours))
    }
    for (name, pixels, inset, progress) in outputs {
        guard let data = TokenboardMark.pngData(pixels: pixels, insetFraction: inset, progress: progress) else {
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
