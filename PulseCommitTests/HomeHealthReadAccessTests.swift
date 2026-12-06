import XCTest
import HealthKit
@testable import PulseCommit

@MainActor
final class HomeHealthReadAccessTests: XCTestCase {
    private struct StatusFailure: Error {}

    private final class Recorder {
        var statusRequests: [Set<HKObjectType>] = []
        var authorizationRequests: [Set<HKObjectType>] = []
        var status: Result<HKAuthorizationRequestStatus, Error> = .success(.shouldRequest)
    }

    private func makeViewModel(
        enabled: Set<String> = ["workouts"],
        recorder: Recorder
    ) -> HomeViewModel {
        HomeViewModel(
            runRequest: { _, _ in .success },
            enabledCategoryIds: { enabled },
            enabledSinkIds: { [] },
            healthReadRequestStatus: { types in
                recorder.statusRequests.append(types)
                return try recorder.status.get()
            },
            requestHealthReadAccess: { types in
                recorder.authorizationRequests.append(types)
                recorder.status = .success(.unnecessary)
            }
        )
    }

    func test_cardShownWhenWorkoutTypesShouldBeRequested() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(enabled: ["workouts", "steps", "state_of_mind"], recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertTrue(viewModel.showsMoreHealthDataCard)
        XCTAssertEqual(recorder.statusRequests, [HealthReadTypes.types(for: "workouts")])
        XCTAssertTrue(recorder.authorizationRequests.isEmpty)
    }

    func test_noStatusCheckWhenWorkoutsIsOff() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(enabled: ["steps", "state_of_mind"], recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)
        await viewModel.reviewHealthAccess()

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
        XCTAssertTrue(recorder.statusRequests.isEmpty)
        XCTAssertTrue(recorder.authorizationRequests.isEmpty)
    }

    func test_cardHiddenWhenStatusUnnecessary() async {
        let recorder = Recorder()
        recorder.status = .success(.unnecessary)
        let viewModel = makeViewModel(recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
    }

    func test_cardHiddenWhenStatusUnknown() async {
        let recorder = Recorder()
        recorder.status = .success(.unknown)
        let viewModel = makeViewModel(recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
    }

    func test_cardHiddenWhenStatusCheckThrows() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(recorder: recorder)
        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)
        XCTAssertTrue(viewModel.showsMoreHealthDataCard)

        recorder.status = .failure(StatusFailure())
        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
    }

    func test_noStatusCheckBeforeOnboardingCompletes() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: false)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
        XCTAssertTrue(recorder.statusRequests.isEmpty)
    }

    func test_noStatusCheckWhenNoEnabledCategoryHasReadTypes() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(enabled: [], recorder: recorder)

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
        XCTAssertTrue(recorder.statusRequests.isEmpty)
    }

    func test_reviewRequestsWorkoutTypesAndHidesCardOnceAnswered() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(enabled: ["workouts", "steps"], recorder: recorder)
        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)
        XCTAssertTrue(viewModel.showsMoreHealthDataCard)

        await viewModel.reviewHealthAccess()

        XCTAssertEqual(recorder.authorizationRequests, [HealthReadTypes.types(for: "workouts")])
        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
    }

    func test_defaultViewModelNeverShowsCardOrPrompts() async {
        let viewModel = HomeViewModel(
            runRequest: { _, _ in .success },
            enabledCategoryIds: { ["workouts"] },
            enabledSinkIds: { [] }
        )

        await viewModel.refreshHealthReadAccess(onboardingCompleted: true)

        XCTAssertFalse(viewModel.showsMoreHealthDataCard)
    }

    func test_cardStringsAreVerbatim() {
        XCTAssertEqual(HomeView.moreHealthDataTitle, "More Health data available")
        XCTAssertEqual(HomeView.moreHealthDataBody, "This version can read more workout data for the Workouts category.")
        XCTAssertEqual(HomeView.moreHealthDataButton, "Review Health access")
    }

    func test_exportDoesNotCheckOrRequestHealthAccess() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(recorder: recorder)

        await viewModel.runExport()

        XCTAssertTrue(recorder.statusRequests.isEmpty)
        XCTAssertTrue(recorder.authorizationRequests.isEmpty)
    }
}
