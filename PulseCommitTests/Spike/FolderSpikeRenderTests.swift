#if SPIKE_FILES_FOLDER
import SwiftUI
import UIKit
import XCTest
@testable import PulseCommit

@MainActor
final class FolderSpikeRenderTests: FolderSpikeTestCase {
    private func render<Content: View>(_ view: Content, name: String) throws {
        let host = UIHostingController(rootView: NavigationStack { view })
        let frame = CGRect(x: 0, y: 0, width: 375, height: 1100)
        let window = UIWindow(frame: frame)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = frame
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let image = UIGraphicsImageRenderer(size: frame.size).image { _ in
            host.view.drawHierarchy(in: frame, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(png.count, 10_000)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SPIKE_RENDER_DIR"] {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        window.isHidden = true
    }

    func test_renderSpikeScreen_withTwoChosenFolders() async throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        _ = try store.save(url: try makeFolder("Pulse Spike"), for: .l1)
        _ = try store.save(url: try makeFolder("Health"), for: .l2)

        try render(FolderSpikeView(store: store, log: log), name: "folder-spike-screen-375")
    }

    func test_renderLogScreen_withARecordedRun() async throws {
        let store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: FolderSpikeFakeBookmarking())
        _ = try store.save(url: try makeFolder("Pulse Spike"), for: .l1)
        _ = await FolderSpikeRunner(store: store, log: log, environment: FolderSpikeFakeEnvironment())
            .run(FolderSpikeRunRequest(trigger: .intent, locations: [.l1], variant: .minimal, strategy: .dayCoordinated, days: 1))

        try render(FolderSpikeLogView(log: log), name: "folder-spike-log-375")
    }
}
#endif
