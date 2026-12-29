import Foundation
import TokenboardCore

package enum OnboardingCopy {
    package static let privacy = "Only token counts, model IDs, and timestamps are read. Conversation content is never retained."
    package static let sourceChoice = "Choose a folder for each tool you use. One is enough, and you can add more later."
    package static let coverageNote = "Tokenboard cannot recover conversations deleted before this first import."
}

package struct OnboardingActionState: Equatable {
    package let canStartHistoricalImport: Bool
    package let canSelectSources: Bool

    package init(state: AppPublishedState) {
        canStartHistoricalImport = state.canStartHistoricalImport
        canSelectSources = state.lifecycle == .ready && !state.isImporting
    }
}
