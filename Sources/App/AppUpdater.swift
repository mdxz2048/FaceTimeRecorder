import AppKit
import Combine
import Sparkle

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    private var controller: SPUStandardUpdaterController!
    private let gate = UpdateInstallationGate()
    private var subscriptions = Set<AnyCancellable>()
    private var started = false
    private var pendingBackgroundCheck = true

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false,
                                                  updaterDelegate: self,
                                                  userDriverDelegate: nil)
    }

    func start(viewModel: RecorderViewModel) {
        guard !started, !ProcessInfo.processInfo.arguments.contains("--autotest") else { return }
        started = true
        gate.updateRecordingState(isBusy: viewModel.uiState.isBusy)
        viewModel.$uiState.sink { [weak self] state in
            guard let self else { return }
            self.gate.updateRecordingState(isBusy: state.isBusy)
            self.checkWhenIdle()
        }.store(in: &subscriptions)
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canCheck in
                self?.canCheckForUpdates = canCheck
                self?.checkWhenIdle()
            }.store(in: &subscriptions)
        controller.startUpdater()
        checkWhenIdle()
    }

    func checkForUpdates() {
        guard controller.updater.canCheckForUpdates, !gate.isBusy else { return }
        controller.checkForUpdates(nil)
    }

    private func checkWhenIdle() {
        guard started, pendingBackgroundCheck, controller.updater.canCheckForUpdates, !gate.isBusy else { return }
        pendingBackgroundCheck = false
        controller.updater.checkForUpdatesInBackground()
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try requireIdle()
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        try requireIdle()
    }

    private func requireIdle() throws {
        guard gate.isBusy else { return }
        pendingBackgroundCheck = true
        throw NSError(domain: "com.mdxz.facetime.updates", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "正在录制或保存，结束后会再次检查更新。"])
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        gate.postponeIfRecording { [weak self] in self?.resumeInstallWhenIdle(installHandler) }
    }

    private func resumeInstallWhenIdle(_ install: @escaping () -> Void) {
        // Finish the model's save-state transition before asking Sparkle to
        // terminate. Recheck in case a new recording started in the meantime.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !self.gate.postponeIfRecording({ [weak self] in self?.resumeInstallWhenIdle(install) }) {
                install()
            }
        }
    }
}
