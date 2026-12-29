import AppKit
import TokenboardAppLogic
import TokenboardCore

/// Builds the native ⚙︎ menu. Each item carries its command; one target receives them all.
@MainActor
final class SettingsMenuBuilder: NSObject {
    private let perform: (SettingsMenuCommand) -> Void

    init(perform: @escaping (SettingsMenuCommand) -> Void) {
        self.perform = perform
    }

    func makeMenu(_ state: SettingsMenuState) -> NSMenu {
        let menu = NSMenu(title: "Tokenboard")
        menu.autoenablesItems = false

        menu.addItem(submenu("Menu Bar Shows", items: MenuBarValue.allCases.map {
            item($0.title, .menuBarValue($0), checked: $0 == state.menuBarValue, enabled: !state.isLocked)
        }))
        menu.addItem(submenu(
            "Tokens",
            detail: TokenScopePresentation.option(state.tokenScope),
            items: UsageTokenScope.allCases.map {
                item(
                    TokenScopePresentation.title($0),
                    .tokenScope($0),
                    checked: $0 == state.tokenScope,
                    enabled: !state.isLocked
                )
            }
        ))
        menu.addItem(submenu(
            "Currency",
            detail: state.currencies.first(where: \.isSelected)?.currency.rawValue,
            items: state.currencies.map {
                item($0.title, .currency($0.currency), checked: $0.isSelected, enabled: $0.isAvailable && !state.isLocked)
            }
        ))
        menu.addItem(submenu(
            "Density Colors",
            detail: state.densityColors.title,
            items: DensityColorScheme.allCases.map { scheme in
                let option = item(scheme.title, .densityColors(scheme), checked: scheme == state.densityColors)
                option.image = scheme.swatch
                return option
            }
        ))
        menu.addItem(.separator())

        var pricingItems = [info(state.pricingStatus)]
        if !state.unpricedModels.isEmpty {
            pricingItems.append(.separator())
            pricingItems.append(info("Unpriced models"))
            pricingItems += state.unpricedModels.map { info("  \($0)") }
        }
        pricingItems.append(.separator())
        pricingItems.append(item("Copy Pricing Update Prompt", .copyPricingPrompt, enabled: !state.isLocked))
        menu.addItem(submenu("Pricing", items: pricingItems))
        menu.addItem(onlineChecksSubmenu(state.online))

        var sourceItems: [NSMenuItem] = []
        for source in state.sources where source.isInUse {
            sourceItems.append(info("\(source.title): \(source.detail)"))
            sourceItems.append(item("Choose \(source.title) Folder…", .changeSource(source.provider), enabled: state.canChangeSources))
            if source.canRevoke {
                sourceItems.append(item("Revoke \(source.title) Access", .revokeSource(source.provider), enabled: state.canChangeSources))
            }
            sourceItems.append(.separator())
        }
        let available = state.sources.filter { !$0.isInUse }
        if !available.isEmpty {
            sourceItems.append(submenu("Add Log Folder", items: available.map {
                item("\($0.title)…", .changeSource($0.provider), enabled: state.canChangeSources)
            }))
            sourceItems.append(.separator())
        }
        sourceItems.append(item("Show Local Data in Finder", .revealLocalData))
        menu.addItem(submenu("Log Folders", items: sourceItems))
        menu.addItem(.separator())

        menu.addItem(workloadSubmenu(state.workload))
        menu.addItem(notificationsSubmenu(state.notifications))

        menu.addItem(item("Launch at Login", .toggleLaunchAtLogin, checked: state.launchAtLogin))
        menu.addItem(item(
            "Track projects",
            .toggleProjectTracking,
            checked: state.projectTracking,
            enabled: !state.isLocked
        ))
        menu.addItem(item("Delete project detail…", .deleteProjectDetail, enabled: !state.isLocked))
        let gitLines = item(
            "Count lines from git",
            .toggleGitLineCounting,
            checked: state.gitLineCounting,
            enabled: state.gitLineCountingAvailable && !state.isLocked
        )
        gitLines.toolTip = "Lines added and removed in your commits, in the repositories your coding agents worked in"
        menu.addItem(gitLines)
        let discord = item(
            "Share Activity on Discord",
            .toggleDiscord,
            checked: state.discordEnabled,
            enabled: (state.discordAvailable || state.discordEnabled) && !state.isLocked
        )
        if !state.discordAvailable { discord.toolTip = "Unavailable in this build" }
        menu.addItem(discord)
        if let status = state.discordStatus {
            menu.addItem(info("  Discord: \(status)"))
        }
        if state.offersDiscordRetry {
            menu.addItem(item("Retry Discord", .retryDiscord))
        }
        menu.addItem(.separator())

        if state.needsDatabaseRecovery {
            menu.addItem(item("Database Recovery…", .openDatabaseRecovery))
        }
        if let version = state.online.newVersion {
            menu.addItem(item("Get Tokenboard \(version)…", .online(.showRelease(version))))
        }
        menu.addItem(item("About Tokenboard", .about))
        let quit = item("Quit Tokenboard", .quit)
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
        menu.addItem(quit)
        return menu
    }

    @objc private func select(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        perform(box.command)
    }

    func item(
        _ title: String,
        _ command: SettingsMenuCommand,
        checked: Bool = false,
        enabled: Bool = true
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(select(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = CommandBox(command)
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        return item
    }

    func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    func submenu(_ title: String, detail: String? = nil, items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let detail {
            parent.badge = NSMenuItemBadge(string: detail)
        }
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        parent.submenu = menu
        return parent
    }
}

private final class CommandBox: NSObject {
    let command: SettingsMenuCommand

    init(_ command: SettingsMenuCommand) {
        self.command = command
    }
}
