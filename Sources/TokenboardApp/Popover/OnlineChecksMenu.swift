import AppKit
import TokenboardAppLogic
import TokenboardCore

extension SettingsMenuBuilder {
    /// Online Checks ▸ Update Prices, Check for New Versions, Check Now.
    func onlineChecksSubmenu(_ state: OnlineChecksMenuState) -> NSMenuItem {
        submenu("Online Checks", detail: state.settings.isOffline ? "Off" : nil, items: [
            info("About once a day, from Tokenboard’s GitHub page"),
            info("Sends nothing about you or your usage"),
            .separator(),
            item("Update Prices", .online(.togglePrices), checked: state.settings.updatesPrices, enabled: state.canChange),
            item(
                "Check for New Versions",
                .online(.toggleNewVersions),
                checked: state.settings.checksForNewVersions,
                enabled: state.canChange
            ),
            .separator(),
            info(state.status),
            item("Check Now", .online(.checkNow), enabled: state.canCheckNow),
        ])
    }
}
