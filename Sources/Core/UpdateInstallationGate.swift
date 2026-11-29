/// Used on the main thread. Installing an accepted update must never stop a
/// recording, a paused session, or a save that is still in progress.
final class UpdateInstallationGate {
    private(set) var isBusy = false
    private var pendingInstall: (() -> Void)?

    func updateRecordingState(isBusy: Bool) {
        self.isBusy = isBusy
        guard !isBusy, let install = pendingInstall else { return }
        pendingInstall = nil
        install()
    }

    func postponeIfRecording(_ install: @escaping () -> Void) -> Bool {
        guard isBusy else { return false }
        if pendingInstall == nil { pendingInstall = install }
        return true
    }
}
