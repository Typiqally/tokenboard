import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore
import TokenboardWindowsSystem

/// Questions in windows of their own, and the folder picker. A question holds up nothing but the window it belongs to.
@MainActor
final class Dialogs: AppSourcePicking {
    /// What the dialogs stand on, if it is open.
    var parent: (@MainActor () -> Surface?)?
    private let theme: Theme
    private var open: [Question] = []
    private var isEnding = false

    init(theme: Theme) { self.theme = theme }

    /// - Parameters:
    ///   - answers: from left to right.
    ///   - preferred: the place of the one that Return gives and that stands out.
    /// - Returns: the chosen answer's place, or `nil` when the window was closed.
    func ask(_ title: String, _ message: String, answers: [String], preferred: Int) async -> Int? {
        await withCheckedContinuation { continuation in
            guard !isEnding, let question = Question(
                Question.Words(title: title, message: message, answers: answers, preferred: preferred), parent: parent?(),
                theme: theme, answer: { [weak self] question, answer in
                    self?.open.removeAll { $0 === question }
                    continuation.resume(returning: answer)
                }
            ) else { return continuation.resume(returning: nil) }
            open.append(question)
        }
    }

    func tell(_ title: String, _ message: String) {
        Task { _ = await ask(title, message, answers: ["OK"], preferred: 0) }
    }

    var surfaces: [Surface] { open.map(\.surface) }
    func useTheme() { open.forEach { $0.show() } }

    /// The picker ends too: a change of folder waits for it, and quitting waits for that.
    func cancelAll() {
        isEnding = true
        tbw_cancel_choosing()
        open.forEach { $0.close() }
    }

    /// Quitting did not happen after all.
    func goOn() { isEnding = false }

    /// Answers the questions of a window that is about to close, because Windows takes them along without a word.
    func close(over surface: Surface) {
        open.filter { $0.parent === surface }.forEach { $0.close() }
    }

    /// Starts in the folder where the tool keeps its logs.
    func select(provider: Provider) async throws -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let suggested = home.appending(path: provider.defaultLogDirectory, directoryHint: .isDirectory)
        let start = FileManager.default.fileExists(atPath: suggested.path) ? suggested : home
        let path: String? = await withCheckedContinuation { continuation in
            // The picker runs a loop of its own, which inside a task would hold up every other one.
            MainLoop.post { [weak self] in
                guard let self, !isEnding, let chosen = tbw_choose_folder(
                    parent?()?.window, "Choose the \(provider.displayName) Log Folder", "Read This Folder", start.nativePath
                ) else { return continuation.resume(returning: nil) }
                defer { free(chosen) }
                continuation.resume(returning: String(cString: chosen))
            }
        }
        return path.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
    }
}

/// One question in its window.
@MainActor
private final class Question {
    struct Words {
        let title: String
        let message: String
        let answers: [String]
        let preferred: Int
    }

    private let words: Words
    let surface: Surface
    private(set) weak var parent: Surface?
    private let theme: Theme
    private var answer: (@MainActor (Question, Int?) -> Void)?

    init?(_ words: Words, parent: Surface?, theme: Theme, answer: @escaping @MainActor (Question, Int?) -> Void) {
        guard let surface = Surface(.framed, title: "Tokenboard", width: 400, owner: parent, theme: theme) else { return nil }
        self.words = words
        self.surface = surface
        self.parent = parent
        self.theme = theme
        self.answer = answer
        surface.onClose = { [weak self] in self?.close() }
        surface.onKey = { [weak self] key, _ in
            guard key == Keys.escape else { return false }
            self?.close()
            return true
        }
        show()
        surface.show()
        surface.focus(Self.key(words.preferred))
    }

    private static func key(_ index: Int) -> String { "answer.\(index)" }

    func show() {
        surface.useTheme()
        let parts = Parts(theme)
        let buttons = words.answers.enumerated().map { index, title in
            parts.button(
                Self.key(index), title, isAccent: index == words.preferred, isDefault: index == words.preferred
            ) { [weak self] in self?.end(index) }
        }
        surface.show(Column([
            Column(spacing: 8, padding: Edges(top: 12, left: 24, bottom: 24, right: 24), [
                parts.heading(words.title, .dialogTitle), parts.paragraph(words.message),
            ]),
            Backdrop(parts.palette.foot, topLine: parts.palette.line, Row(
                spacing: 8, padding: Edges(horizontal: 24, vertical: 16), isEqual: true, buttons
            )),
        ]))
    }

    func close() { end(nil) }

    private func end(_ index: Int?) {
        guard let answer else { return }
        self.answer = nil
        answer(self, index)
    }
}
