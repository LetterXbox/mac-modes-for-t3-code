import Foundation
import ModeCore
import SwiftUI
import Sparkle

struct StatusBanner: Equatable {
    enum Tone: Int {
        case info
        case success
        case warning
        case error
    }

    let tone: Tone
    let text: String
    let showAccessibilityAction: Bool

    init(_ tone: Tone, _ text: String, showAccessibilityAction: Bool = false) {
        self.tone = tone
        self.text = text
        self.showAccessibilityAction = showAccessibilityAction
    }

    init(_ error: Error) {
        switch error as? AppProblem {
        case .accessibilityRequired:
            self.init(.warning, error.localizedDescription, showAccessibilityAction: true)
        default:
            self.init(.error, error.localizedDescription)
        }
    }

    var isProblem: Bool {
        tone == .warning || tone == .error
    }

    static func combined(_ banners: [StatusBanner]) -> StatusBanner? {
        guard let worst = banners.map(\.tone).max(by: { $0.rawValue < $1.rawValue }) else { return nil }
        return StatusBanner(
            worst,
            banners.map(\.text).joined(separator: " "),
            showAccessibilityAction: banners.contains(where: \.showAccessibilityAction)
        )
    }
}

enum ManagerTab: String, CaseIterable, Identifiable {
    case switches = "Switches"
    case threads = "Threads"
    case settings = "Settings"

    var id: Self { self }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var activeMode: ModeProfile? = nil
    @Published private(set) var configuration: ModeConfiguration? = nil
    @Published private(set) var configurationIssue: String? = nil
    @Published private(set) var switches = SwitchLibrary()
    @Published private(set) var switchTrust = SwitchTrust()
    @Published private(set) var switchTrustIssue: String? = nil
    @Published private(set) var switchRecord = SwitchRecord()
    @Published private(set) var liveStatus: EnvironmentStatus? = nil
    @Published private(set) var needsAccessibility = false
    @Published var managerTab = ManagerTab.switches
    @Published var state: AppState
    @Published var isSwitching = false
    @Published var isSending = false
    @Published var isRefreshing = false
    @Published var isAddingThread = false
    @Published var statusBanner: StatusBanner? = nil
    @Published var rowFeedback: [String: String] = [:]
    @Published var launchAtLogin: Bool = LaunchAtLogin.isEnabled

    let updates: SPUStandardUpdaterController? = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil
        ? nil : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var busy: Bool { isSending || isSwitching || isAddingThread }

    private var modeStore: ModeConfigurationStore
    private let store: StateStore
    private let trustStore: SwitchTrustStore
    private let switchDirectory: URL
    private var activeSwitches: [SwitchStep]?
    private var debounceTask: Task<Void, Never>?

    init(store: StateStore = StateStore(fileURL: StateStore.defaultFileURL())) {
        self.store = store
        let folder = store.fileURL.deletingLastPathComponent()
        modeStore = ModeConfigurationStore(url: folder.appendingPathComponent("modes.json"))
        trustStore = SwitchTrustStore(fileURL: folder.appendingPathComponent("switch-trust.json"))
        switchDirectory = folder.appendingPathComponent("switches", isDirectory: true)
        do {
            self.state = try store.load()
        } catch {
            self.state = AppState()
            self.statusBanner = StatusBanner(.error, "Couldn’t read saved state. Check state.json before saving.")
        }
        reloadModes()
    }

    var profiles: [ModeProfile] {
        configuration?.profiles ?? []
    }

    var usesClashMac: Bool {
        configuration?.usesClashMac == true
    }

    var overview: SwitchOverview {
        SwitchOverview(
            configuration: configuration, activeMode: activeMode, status: liveStatus,
            library: switches, trust: switchTrust, record: switchRecord
        )
    }

    func reloadModes() {
        guard !isSwitching, !isSending else { return }
        let snapshot = modeStore.reload()
        if configurationIssue != snapshot.issue {
            configurationIssue = snapshot.issue
        }
        if let latest = snapshot.configuration, latest != configuration {
            configuration = latest
            if let current = activeMode {
                activeMode = latest.activeProfile(replacing: current)
                if activeMode == nil {
                    endMode("\(current.name) changed in modes.json. Choose a mode again.")
                }
            }
        }
        reloadSwitches()
        refreshAccessibility()
        if let current = activeMode, let activeSwitches, (try? switches.steps(for: current)) != activeSwitches {
            endMode("A switch used by \(current.name) changed. Choose a mode again.")
        }
    }

    private func endMode(_ reason: String? = nil) {
        activeMode = nil
        switchRecord.invalidate()
        statusBanner = reason.map { StatusBanner(.info, $0) }
    }

    private func reloadSwitches() {
        var trust = SwitchTrust()
        var issue: String?
        do {
            trust = try trustStore.load()
        } catch {
            issue = "Couldn’t read approvals. Every switch needs approval again."
        }
        let ids = (configuration?.switchIDs ?? []) + trust.approved.keys.sorted()
        let library = SwitchLibrary.load(ids, from: switchDirectory)
        if switchTrust != trust { switchTrust = trust }
        if switchTrustIssue != issue { switchTrustIssue = issue }
        if switches != library { switches = library }
        dropOutdatedChecks()
    }

    private func dropOutdatedChecks() {
        var record = switchRecord
        record.keepChecks(for: switches, trust: switchTrust)
        if switchRecord != record { switchRecord = record }
    }

    private func switchSteps(for profile: ModeProfile) throws -> [SwitchStep] {
        guard profile.usesExternalSwitches else { return [] }
        guard configurationIssue == nil else {
            throw AppProblem.message("Fix modes.json before using external switches. None were run.")
        }
        return try switches.steps(for: profile)
    }

    private func authorizedSwitches(for profile: ModeProfile) throws -> [TrustedSwitch]? {
        let steps = try switchSteps(for: profile)
        let unapproved = steps.map(\.definition).filter { !switchTrust.allows($0) }
        if !unapproved.isEmpty {
            guard SwitchConsent.ask(unapproved) else {
                statusBanner = StatusBanner(.info, "Cancelled. Nothing changed.")
                return nil
            }
            let latest = modeStore.reload()
            reloadSwitches()
            guard latest.issue == nil, latest.configuration?.selection(profile) != nil,
                  (try? switches.steps(for: profile)) == steps else {
                statusBanner = StatusBanner(.warning, "Settings changed during review. Nothing was switched. Try again.")
                return nil
            }
            guard saveApproval(of: unapproved) else { return nil }
        }
        return try switchTrust.authorize(steps)
    }

    private func saveApproval(of definitions: [SwitchDefinition]) -> Bool {
        var updated = switchTrust
        definitions.forEach { updated.approve($0) }
        return saveTrust(updated)
    }

    private func saveTrust(_ updated: SwitchTrust) -> Bool {
        do {
            try trustStore.save(updated)
        } catch {
            statusBanner = StatusBanner(.error, "Couldn’t save switch approvals. Nothing was switched.")
            return false
        }
        switchTrust = updated
        switchTrustIssue = nil
        dropOutdatedChecks()
        return true
    }

    func reviewSwitch(_ shown: SwitchDefinition) {
        guard !isSwitching, !isSending else { return }
        guard SwitchConsent.ask([shown]) else { return }
        reloadModes()
        guard switches.entries.contains(where: { $0.definition == shown }) else {
            statusBanner = StatusBanner(.warning, "\(shown.name) changed during review. Review it again.")
            return
        }
        _ = saveApproval(of: [shown])
    }

    func revokeSwitch(_ id: String) {
        guard !isSwitching, !isSending else { return }
        reloadSwitches()
        var updated = switchTrust
        updated.revoke(id)
        if saveTrust(updated) { reloadModes() }
    }

    var menuBarIconState: MenuBarIconState {
        MenuBarIconState.resolve(activeMode: activeMode, isSwitching: isSwitching || isSending, status: liveStatus)
    }

    func pendingEntries(for profile: ModeProfile) -> [ThreadEntry] {
        guard let kind = profile.deliveryKind else { return [] }
        let allowedEnv = state.settings.trimmedAllowedEnvironmentID
        return state.entries.filter {
            $0.needs(kind, allowedEnvironmentID: allowedEnv.isEmpty ? nil : allowedEnv)
        }
    }

    var pendingEntriesForActiveMode: [ThreadEntry] {
        guard let activeMode else { return [] }
        return pendingEntries(for: activeMode)
    }

    var canSendForActiveMode: Bool {
        guard let activeMode, activeMode.deliveryKind != nil else { return false }
        guard activeMode.notify == .resume else { return true }
        guard let liveStatus else { return false }
        return activeMode.ready(liveStatus)
    }

    var needsAttention: Bool {
        statusBanner?.isProblem == true
    }

    func handleSystemEvent(_ event: SystemEvent) {
        if event == .wake { switchRecord.invalidate() }
        guard !isSwitching, event != .clashMac || usesClashMac else { return }

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await self?.refreshStatus()
        }
    }

    func refreshStatus() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        while true {
            let clashMac = usesClashMac
            liveStatus = await Task.detached(priority: .userInitiated) {
                SystemProbe.read(clashMac: clashMac)
            }.value
            if clashMac == usesClashMac { break }
        }
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    func selectMode(_ shown: ModeProfile, expectedEntryIDs: [String]? = nil) async {
        guard !isSwitching, !isSending else { return }
        guard !isAddingThread else {
            statusBanner = StatusBanner(.warning, "Wait for thread lookup to finish before switching.")
            return
        }
        if let expectedEntryIDs, state.entries.map(\.id) != expectedEntryIDs {
            statusBanner = StatusBanner(
                .warning, "Thread list changed while the menu was open. Check recipients before switching."
            )
            return
        }
        reloadModes()
        guard let configuration else {
            statusBanner = StatusBanner(.error, "Check modes.json. No valid settings loaded. Nothing changed.")
            return
        }
        guard let profile = configuration.selection(shown) else {
            statusBanner = StatusBanner(
                .warning, "\(shown.name) changed in modes.json. Nothing was switched. Check the modes and choose again."
            )
            return
        }

        if needsAccessibility, switches.requiresAccessibility(for: profile) {
            statusBanner = StatusBanner(AppProblem.accessibilityRequired)
            return
        }

        let clashMac = configuration.usesClashMac
        isSwitching = true
        statusBanner = nil
        defer { isSwitching = false }

        let external: Result<[TrustedSwitch], any Error>
        do {
            guard let authorized = try authorizedSwitches(for: profile) else { return }
            external = .success(authorized)
        } catch {
            guard profile.notify == .pause else {
                statusBanner = StatusBanner(error)
                return
            }
            external = .failure(error)
        }

        var results: [StatusBanner] = []
        var activated = false
        steps: for step in profile.entrySteps {
            do {
                switch step {
                case .prepare:
                    liveStatus = try await Task.detached(priority: .userInitiated) {
                        try ModeSwitcher.prepare(profile, clashMac: clashMac)
                    }.value
                    switchRecord.invalidate()
                case .switchClash:
                    liveStatus = try await Task.detached(priority: .userInitiated) {
                        try ModeSwitcher.switchClash(profile)
                    }.value
                case .switchExternal:
                    let authorized = try external.get()
                    let recorder = ExternalSwitcher.recorder()
                    defer { switchRecord.merge(recorder.checks) }
                    liveStatus = try await Task.detached(priority: .userInitiated) {
                        try ExternalSwitcher.apply(authorized, for: profile, clashMac: clashMac, recorder: recorder)
                    }.value
                case .activate:
                    activeMode = profile
                    activeSwitches = try? external.get().map(\.step)
                    activated = true
                case .notify:
                    if let result = await notifyOnEntry(profile) { results.append(result) }
                case .disconnectTailscale:
                    liveStatus = try await Task.detached(priority: .userInitiated) {
                        try TailscaleProbe.disconnect(clashMac: clashMac)
                    }.value
                }
            } catch {
                results.append(StatusBanner(error))
                liveStatus = await Task.detached(priority: .userInitiated) {
                    SystemProbe.read(clashMac: clashMac)
                }.value
                guard activated else { break steps }
            }
        }

        if configurationIssue != nil {
            results.append(StatusBanner(.warning, "Invalid modes.json. Using the last valid settings."))
        }
        if activated {
            let problem = results.contains(where: \.isProblem)
            results.insert(
                StatusBanner(.success, problem ? "\(profile.name) needs attention." : "\(profile.name) active."),
                at: 0
            )
        }
        statusBanner = StatusBanner.combined(results)
    }

    private func notifyOnEntry(_ profile: ModeProfile) async -> StatusBanner? {
        guard let kind = profile.deliveryKind else { return nil }
        let targets = pendingEntries(for: profile)
        guard !targets.isEmpty else { return nil }
        guard state.settings.isConfigured else {
            return StatusBanner(.warning, "Configure your SSH target in T3 Server settings to notify threads.")
        }
        isSending = true
        return await executeSend(.mode(profile, kind), targets: targets)
    }

    func clearActiveMode() {
        guard !isSwitching, !isSending else { return }
        endMode()
    }

    func addThread(rawInput: String) async -> Bool {
        guard !isAddingThread, !isSwitching, !isSending else { return false }
        let allowedEnv = state.settings.trimmedAllowedEnvironmentID
        guard let recipient = Recipient(rawInput, allowedEnvironmentID: allowedEnv.isEmpty ? nil : allowedEnv) else {
            statusBanner = StatusBanner(
                .error,
                allowedEnv.isEmpty
                    ? "Paste a T3 thread link (https://…/threads/… or t3-thread://v2/…)."
                    : "Link invalid or outside configured Environment ID."
            )
            return false
        }

        if state.entries.contains(where: { $0.id == recipient.url || $0.threadID == recipient.threadID }) {
            statusBanner = StatusBanner(.info, "Thread is already saved.")
            return false
        }

        isAddingThread = true
        defer { isAddingThread = false }

        var resolvedTitle = recipient.suggestedTitle ?? recipient.threadID
        var banner = StatusBanner(.success, "Saved \(resolvedTitle).")

        if state.settings.isConfigured {
            let settingsSnapshot = state.settings
            do {
                let inspection = try await Task.detached(priority: .userInitiated) {
                    try T3Messenger.inspect(recipient, settings: settingsSnapshot)
                }.value
                resolvedTitle = inspection.title
                if let reason = inspection.blockReason {
                    banner = StatusBanner(.warning, "Saved \(resolvedTitle). Note: \(reason)")
                } else {
                    banner = StatusBanner(.success, "Saved \(resolvedTitle).")
                }
            } catch {
                banner = StatusBanner(.warning, "Saved \(resolvedTitle) without live check (\(error.localizedDescription)).")
            }
        } else {
            banner = StatusBanner(.info, "Saved \(resolvedTitle). Configure SSH in Settings before sending.")
        }

        let entry = ThreadEntry(recipient, title: resolvedTitle, selected: true)
        state.entries.append(entry)
        if persistStateOrBanner() {
            statusBanner = banner
            return true
        }
        state.entries.removeAll { $0.id == entry.id }
        return false
    }

    func toggleSelection(entryID: String) {
        guard !isSwitching, !isSending, let idx = state.entries.firstIndex(where: { $0.id == entryID }) else { return }
        state.entries[idx].selected.toggle()
        if !persistStateOrBanner() {
            state.entries[idx].selected.toggle()
        }
    }

    func resetEntryState(entryID: String) {
        guard !isSwitching, !isSending, let idx = state.entries.firstIndex(where: { $0.id == entryID }) else { return }
        let previous = state.entries[idx]
        state.entries[idx].resetDeliveryState()
        if persistStateOrBanner() {
            rowFeedback.removeValue(forKey: entryID)
        } else {
            state.entries[idx] = previous
        }
    }

    func removeEntry(entryID: String) {
        guard !isSwitching, !isSending else { return }
        let previous = state.entries
        state.entries.removeAll { $0.id == entryID }
        if persistStateOrBanner() {
            rowFeedback.removeValue(forKey: entryID)
        } else {
            state.entries = previous
        }
    }

    func sendPendingNotifications(for shown: ModeProfile) async {
        guard !isSwitching, !isSending else { return }
        guard !isAddingThread else {
            statusBanner = StatusBanner(.warning, "Wait for thread lookup to finish before sending.")
            return
        }
        reloadModes()
        guard let profile = activeMode, profile == shown, let kind = profile.deliveryKind else {
            statusBanner = StatusBanner(.warning, "The active mode changed. Nothing sent. Check it and try again.")
            return
        }
        guard state.settings.isConfigured else {
            statusBanner = StatusBanner(.warning, "Configure your SSH target in T3 Server settings first.")
            return
        }
        guard canSendForActiveMode else {
            statusBanner = StatusBanner(.error, "\(profile.name) conditions aren’t met. Nothing sent.")
            return
        }

        let targets = pendingEntries(for: profile)
        guard !targets.isEmpty else {
            statusBanner = StatusBanner(.info, "No selected threads need \(kind.actionLabel).")
            return
        }

        isSending = true
        if kind == .resume {
            let recorder = ExternalSwitcher.recorder()
            defer { switchRecord.merge(recorder.checks) }
            do {
                let required = try switchTrust.authorize(switchSteps(for: profile))
                try await Task.detached(priority: .userInitiated) {
                    try ExternalSwitcher.verify(required, recorder: recorder)
                }.value
            } catch {
                isSending = false
                statusBanner = StatusBanner(error)
                return
            }
        }
        statusBanner = await executeSend(.mode(profile, kind), targets: targets)
    }

    var departurePresets: [Int] {
        configuration?.departureMinutes ?? []
    }

    func departureTargets(cancelling: Bool) -> [ThreadEntry] {
        state.entries.filter {
            $0.acceptsDeparture(cancelling: cancelling, environment: state.settings.trimmedAllowedEnvironmentID)
        }
    }

    func sendDeparture(minutes: Int?, expected: AppState) async {
        guard !isSending, !isSwitching, !isAddingThread else { return }
        guard state == expected else {
            statusBanner = StatusBanner(.warning, "Settings or threads changed. Check recipients and try again.")
            return
        }
        guard state.settings.isConfigured else {
            statusBanner = StatusBanner(.warning, "Configure SSH in Settings first.")
            return
        }
        reloadModes()
        if let minutes, !departurePresets.contains(minutes) {
            statusBanner = StatusBanner(.warning, "Departure presets changed. Reopen the menu.")
            return
        }
        let targets = departureTargets(cancelling: minutes == nil)
        guard !targets.isEmpty else { return }
        let batch = minutes.map { SendBatch.prepare(Date().addingTimeInterval(Double($0 * 60))) } ?? .cancel
        isSending = true
        statusBanner = await executeSend(batch, targets: targets)
    }

    private enum SendBatch {
        case mode(ModeProfile, DeliveryKind)
        case prepare(Date)
        case cancel
    }

    private func executeSend(_ batch: SendBatch, targets: [ThreadEntry]) async -> StatusBanner {
        defer { isSending = false }
        statusBanner = nil
        let settingsSnapshot = state.settings
        let resuming: ModeProfile? = if case .mode(let profile, .resume) = batch { profile } else { nil }

        var sentCount = 0
        var skippedCount = 0
        var uncertainCount = 0
        var answeredWarning = false

        for entry in targets {
            let message: String
            var departure: Departure?
            var sendBefore: Date?
            switch batch {
            case .mode(let profile, let kind):
                message = settingsSnapshot.renderedMessage(kind, modeName: profile.name)
            case .prepare(let deadline):
                let notice = Departure.prepare(deadline)
                message = notice.message
                departure = notice
                sendBefore = deadline
            case .cancel:
                guard let prior = entry.departureDeadline else { continue }
                let notice = Departure.cancel(prior)
                message = notice.message
                departure = notice
            }
            let deadline = sendBefore
            guard let recipient = entry.recipient else {
                rowFeedback[entry.id] = "Invalid thread link."
                skippedCount += 1
                continue
            }
            if state.entries.contains(where: { $0.threadID == entry.threadID && $0.lastDeliveryState == .uncertain }) {
                rowFeedback[entry.id] = "Delivery uncertain for this thread ID. Check T3 and reset before retrying."
                skippedCount += 1
                continue
            }

            let inspection: Recipient.ThreadInspection
            do {
                inspection = try await Task.detached(priority: .userInitiated) {
                    try T3Messenger.preflight(recipient, resuming: resuming, settings: settingsSnapshot)
                }.value
            } catch {
                rowFeedback[entry.id] = error.localizedDescription
                skippedCount += 1
                continue
            }

            guard let idx = state.entries.firstIndex(where: { $0.id == entry.id }) else {
                skippedCount += 1
                continue
            }

            let beforeLockout = state.entries[idx]
            state.entries[idx].title = inspection.title
            state.entries[idx].markUncertain()
            do {
                try persistState()
            } catch {
                state.entries[idx] = beforeLockout
                rowFeedback[entry.id] = "Couldn’t persist lockout state before sending. Nothing sent."
                return StatusBanner(
                    .error,
                    "Sent \(sentCount). Couldn’t save lockout state (\(error.localizedDescription)). Stopped before sending more."
                )
            }

            do {
                let verification = try await Task.detached(priority: .userInitiated) {
                    try T3Messenger.dispatchSend(
                        message, before: deadline, to: recipient, resuming: resuming, settings: settingsSnapshot
                    )
                }.value

                switch verification {
                case .delivered:
                    if let currentIndex = state.entries.firstIndex(where: { $0.id == entry.id }) {
                        let locked = state.entries[currentIndex]
                        if let departure {
                            state.entries[currentIndex] = beforeLockout
                            state.entries[currentIndex].title = inspection.title
                            state.entries[currentIndex].recordDeparture(departure)
                        } else if case .mode(_, let kind) = batch {
                            state.entries[currentIndex].markDelivered(kind)
                        }
                        do {
                            try persistState()
                            rowFeedback.removeValue(forKey: entry.id)
                            sentCount += 1
                        } catch {
                            state.entries[currentIndex] = locked
                            rowFeedback[entry.id] = "Sent, but couldn’t save delivery state. Check T3 before retrying."
                            uncertainCount += 1
                        }
                    }
                case .answeredPendingQuestion:
                    rowFeedback[entry.id] = "T3 treated this message as an answer to a pending question. Check T3 immediately."
                    uncertainCount += 1
                    answeredWarning = true
                case .unverified(let reason):
                    rowFeedback[entry.id] = reason
                    uncertainCount += 1
                }
            } catch let problem as AppProblem {
                switch problem {
                case .message(let text):
                    if let currentIndex = state.entries.firstIndex(where: { $0.id == entry.id }) {
                        state.entries[currentIndex] = beforeLockout
                        _ = persistStateOrBanner()
                    }
                    rowFeedback[entry.id] = text
                    skippedCount += 1
                case .uncertainDelivery(let text):
                    rowFeedback[entry.id] = text
                    uncertainCount += 1
                case .accessibilityRequired:
                    rowFeedback[entry.id] = problem.localizedDescription
                    uncertainCount += 1
                }
            } catch {
                rowFeedback[entry.id] = "Delivery uncertain. Check T3 before sending again."
                uncertainCount += 1
            }
        }

        let action = switch batch {
        case .prepare: "departure notice"
        case .cancel: "cancellation"
        case .mode(_, let kind): kind.actionLabel
        }
        if answeredWarning {
            return StatusBanner(.error, "T3 answered an intervening question on a thread. Check T3 immediately.")
        }
        if uncertainCount > 0 {
            return StatusBanner(
                .warning,
                "Sent \(sentCount), uncertain \(uncertainCount), skipped \(skippedCount). Check T3 before retrying uncertain threads."
            )
        }
        if skippedCount > 0 {
            return StatusBanner(.warning, "Sent \(action) to \(sentCount), skipped \(skippedCount).")
        }
        let noun = sentCount == 1 ? "thread" : "threads"
        return StatusBanner(.success, "Sent \(action) to \(sentCount) \(noun).")
    }

    func saveSettings(_ updated: ConnectionSettings) -> Bool {
        guard !isSwitching, !isSending else { return false }
        if let error = updated.validationError {
            statusBanner = StatusBanner(.error, error)
            return false
        }
        let previous = state.settings
        state.settings = updated
        if persistStateOrBanner() {
            statusBanner = StatusBanner(.success, "Settings saved.")
            return true
        }
        state.settings = previous
        return false
    }

    func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
            launchAtLogin = LaunchAtLogin.isEnabled
        } catch {
            launchAtLogin = LaunchAtLogin.isEnabled
            statusBanner = StatusBanner(.error, "Couldn’t update Launch at Login. Install Mac Modes in /Applications first.")
        }
    }

    func isSetupWarning(_ banner: StatusBanner) -> Bool {
        needsAccessibility && banner == StatusBanner(AppProblem.accessibilityRequired)
    }

    func refreshAccessibility() {
        let missing = profiles.contains { switches.requiresAccessibility(for: $0) }
            && !ClashMenuController.isAccessibilityTrusted()
        if needsAccessibility != missing { needsAccessibility = missing }
        if !missing, statusBanner == StatusBanner(AppProblem.accessibilityRequired) {
            statusBanner = nil
        }
    }

    func openAccessibilitySettings() {
        ClashMenuController.requestAccessibilityAccess()
    }

    private func persistState() throws {
        try store.save(state)
    }

    private func persistStateOrBanner() -> Bool {
        do {
            try store.save(state)
            return true
        } catch {
            statusBanner = StatusBanner(.error, "Couldn’t save state: \(error.localizedDescription)")
            return false
        }
    }
}
