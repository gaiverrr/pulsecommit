import SwiftUI
import UIKit

struct ActivityShareSheet: UIViewControllerRepresentable {
    static let excludedActivityTypes: [UIActivity.ActivityType] = [.copyToPasteboard]

    let url: URL
    let onComplete: () -> Void

    static func shouldFinish(activityType: UIActivity.ActivityType?, completed: Bool) -> Bool {
        completed || activityType == nil
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.excludedActivityTypes = Self.excludedActivityTypes
        controller.completionWithItemsHandler = { activityType, completed, _, _ in
            if Self.shouldFinish(activityType: activityType, completed: completed) { onComplete() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
