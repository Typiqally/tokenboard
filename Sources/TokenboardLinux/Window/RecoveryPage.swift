import CGtk
import TokenboardAppLogic
import TokenboardCore

/// In place of the day while the ledger is damaged: what happened, and the one step that leads on.
@MainActor
final class RecoveryPage {
    let widget: Widget
    private let section: Section<DatabaseRecoveryPresentation>

    init(
        perform: @escaping @MainActor (DatabaseRecoveryPresentation.Action) -> Void,
        showFiles: @escaping @MainActor () -> Void
    ) {
        section = Section(.column(style: "recovery")) { screen in
            var parts: [Widget] = [.column(spacing: 4, [
                .paragraph(screen.headline, style: "headline"), .paragraph(screen.explanation, style: "quiet"),
            ])]
            if let backup = screen.backup { parts.append(Parts.fact("Latest backup", [.label(backup)]).styled("fact")) }
            if let note = screen.note { parts.append(Widget.paragraph(note).styled("fact")) }
            if screen.isWorking {
                let spinner = gtk_spinner_new()!.aligned(GTK_ALIGN_START).styled("fact")
                gtk_spinner_start(tb_spinner(spinner))
                parts.append(spinner)
            }
            if let next = screen.next {
                parts.append(.button(.label(next.title).aligned(GTK_ALIGN_CENTER), style: "go") { perform(next) })
            }
            let files = Widget.button(
                .label(DatabaseRecoveryPresentation.showFiles).aligned(GTK_ALIGN_CENTER), style: "pill", showFiles
            )
            files.isEnabled = screen.canShowFiles
            var others = [files]
            if screen.offersQuit {
                let quit = Widget.button(
                    .label(DatabaseRecoveryPresentation.Action.quit.title).aligned(GTK_ALIGN_CENTER), style: "pill"
                ) { perform(.quit) }
                quit.isEnabled = screen.canQuit
                others.append(quit)
            }
            let row = Widget.row(spacing: 8, others, style: "others")
            gtk_box_set_homogeneous(tb_box(row), 1)
            parts.append(row)
            return parts
        }
        widget = section.widget
    }

    func show(_ screen: DatabaseRecoveryPresentation?) { section.show(screen) }
}
