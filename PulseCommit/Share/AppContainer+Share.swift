import Foundation
import HealthCore
import UIKit

extension AppContainer {
    func shareDayBuilder(timezone: TimeZone = .current) -> ShareDayBuilder {
        let pipeline = AppContainer.defaultSnapshotPipeline(container: self, timezone: timezone)
        let validator: Orchestrator.HistoryValidator
        if let provider = healthStore as? any HealthHistoryDateProviding {
            let checker = HealthHistoryCoverageChecker(provider: provider, timezone: timezone)
            validator = { from, to, categoryIDs in
                try await checker.validate(from: from, to: to, enabledCategoryIds: categoryIDs)
            }
        } else {
            validator = { _, _, _ in throw HealthHistoryCoverageError.checkFailed }
        }
        return ShareDayBuilder(
            pipeline: pipeline,
            historyValidator: validator,
            isProtectedDataAvailable: {
                await MainActor.run { UIApplication.shared.isProtectedDataAvailable }
            }
        )
    }
}
