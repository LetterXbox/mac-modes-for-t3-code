import AppKit
import ModeCore
import SwiftUI
import Sparkle

struct ManagerView: View {
    @ObservedObject var model: AppModel
    @State private var linkInput = ""
    @State private var draftSettings = ConnectionSettings()
    @State private var switchQuery = ""
    @State private var selectedOrderModeID: String?

    private var isBusy: Bool {
        model.isSwitching || model.isSending
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("View", selection: $model.managerTab) {
                    ForEach(ManagerTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                notices
            }
            .padding(12)

            switch model.managerTab {
            case .switches: switchesPane
            case .order: orderPane
            case .threads: Form { threadsSection }.formStyle(.grouped)
            case .settings:
                Form {
                    serverSection
                    generalSection
                    if let updates = model.updates {
                        UpdateSettings(updater: updates.updater, busy: model.busy)
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(minWidth: 480, idealWidth: 520, maxWidth: .infinity, minHeight: 500, idealHeight: 640, maxHeight: .infinity)
        .onAppear {
            draftSettings = model.state.settings
            Task { await model.refreshStatus() }
        }
        .onChange(of: model.state.settings) { _, latest in
            draftSettings = latest
        }
    }

    @ViewBuilder
    private var notices: some View {
        if isBusy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(model.isSending ? "Notifying threads…" : "Switching mode…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        if let issue = model.configurationIssue {
            warning("modes.json: \(issue)")
        }
        if let issue = model.switchTrustIssue {
            warning(issue)
        }
        if model.needsAccessibility {
            let purpose = model.switches.menuAccessPurpose(for: model.profiles)
            bannerView(StatusBanner(
                .warning, "Allow Mac Modes to \(purpose).", showAccessibilityAction: true
            ), dismissible: false)
        }
        if let banner = model.statusBanner, !model.isSetupWarning(banner) {
            bannerView(banner)
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var switchesPane: some View {
        let overview = model.overview
        let rows = overview.rows(matching: switchQuery)
        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    modeMenu
                    Text(overview.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        model.reloadModes()
                        Task { await model.refreshStatus() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isRefreshing || model.isSwitching)
                    .help("Refresh status")
                    .accessibilityLabel("Refresh status")
                }
                TextField("Search switches", text: $switchQuery, prompt: Text("Search \(overview.rows.count) switches"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
            .padding([.horizontal, .bottom], 12)

            List(rows) { row in
                switchRow(row)
            }
            .overlay {
                if rows.isEmpty {
                    Text("No matching switches")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var selectedOrderProfile: ModeProfile? {
        if let id = selectedOrderModeID, let match = model.profiles.first(where: { $0.id == id }) {
            return match
        }
        return model.activeMode ?? model.profiles.first
    }

    private var orderPane: some View {
        let profile = selectedOrderProfile
        let actions = profile?.resolvedOrder ?? []
        let disabled = isBusy || model.isAddingThread || model.configurationIssue != nil

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("Mode", selection: Binding(
                        get: { profile?.id ?? "" },
                        set: { selectedOrderModeID = $0 }
                    )) {
                        ForEach(model.profiles) { mode in
                            Label(mode.name, systemImage: ModeSymbol.resolve(mode.symbol))
                                .tag(mode.id)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.profiles.isEmpty)

                    Spacer(minLength: 0)

                    if let profile, profile.hasCustomOrder {
                        Button("Reset") {
                            model.resetOrder(for: profile.id)
                        }
                        .disabled(disabled)
                    }
                }

                if let profile {
                    ForEach(profile.orderWarnings, id: \.self) { text in
                        warning(text)
                    }
                }
            }
            .padding([.horizontal, .bottom], 12)

            List {
                if let profile {
                    ForEach(actions) { action in
                        let index = actions.firstIndex(of: action) ?? 0
                        orderRow(action, index: index, total: actions.count, in: profile, disabled: disabled)
                    }
                    .onMove { source, destination in
                        guard !disabled else { return }
                        var updated = actions
                        updated.move(fromOffsets: source, toOffset: destination)
                        model.updateOrder(updated, for: profile.id)
                    }
                    .moveDisabled(disabled)
                }
            }
            .overlay {
                if actions.isEmpty {
                    Text(profile == nil ? "No modes configured" : "No actions in this mode")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func orderRow(
        _ action: ModeAction, index: Int, total: Int, in profile: ModeProfile, disabled: Bool
    ) -> some View {
        let info = actionInfo(action, in: profile)
        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)

            Image(systemName: info.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)

            Text(info.name)
                .lineLimit(1)

            Spacer(minLength: 6)

            Text(info.target)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 2) {
                Button {
                    moveAction(in: profile, from: index, to: index - 1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(disabled || index == 0)
                .accessibilityLabel("Move \(info.name) up")

                Button {
                    moveAction(in: profile, from: index, to: index + 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(disabled || index == total - 1)
                .accessibilityLabel("Move \(info.name) down")
            }
        }
        .padding(.vertical, 3)
    }

    private func moveAction(in profile: ModeProfile, from source: Int, to destination: Int) {
        var updated = profile.resolvedOrder
        guard updated.indices.contains(source), updated.indices.contains(destination) else { return }
        updated.swapAt(source, destination)
        model.updateOrder(updated, for: profile.id)
    }

    private func actionInfo(
        _ action: ModeAction, in profile: ModeProfile
    ) -> (name: String, target: String, symbol: String) {
        switch action {
        case .tailscale:
            return ("Tailscale", profile.tailscale == .on ? "On" : "Off", "network")
        case .clashMac:
            var parts: [String] = []
            if let proxy = profile.systemProxy.target {
                parts.append("Proxy \(proxy ? "On" : "Off")")
            }
            if let enhanced = profile.enhancedMode.target {
                parts.append("Enhanced \(enhanced ? "On" : "Off")")
            }
            return ("ClashMac", parts.joined(separator: ", "), "shield.lefthalf.filled")
        case .notify:
            let isPause = profile.notify == .pause
            return ("T3 Threads", isPause ? "Pause" : "Resume", isPause ? "pause.circle" : "play.circle")
        case .externalSwitch(let id):
            let entry = model.switches.entries.first { $0.id == id }
            let name = entry?.definition?.name ?? id
            let setting = profile.switches.first { $0.id == id }
            let target = setting?.state == .on ? "On" : "Off"
            return (name, target, "switch.2")
        }
    }

    private var modeMenu: some View {
        Menu {
            ForEach(model.profiles) { mode in
                Toggle(isOn: Binding(
                    get: { model.activeMode == mode },
                    set: { _ in Task { await model.selectMode(mode) } }
                )) {
                    Label(mode.name, systemImage: ModeSymbol.resolve(mode.symbol))
                }
            }
            if model.activeMode != nil {
                Divider()
                Button("Clear Mode") {
                    model.clearActiveMode()
                }
            }
        } label: {
            Text(model.activeMode?.name ?? "Choose Mode")
        }
        .fixedSize()
        .disabled(isBusy || model.isAddingThread || model.profiles.isEmpty)
    }

    private func switchRow(_ row: SwitchRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.standing.symbol)
                .foregroundStyle(Color(nsColor: row.standing.color))
                .frame(width: 16)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .lineLimit(1)
                if let detail = row.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let issue = row.issue {
                    Text(issue)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 6)

            if row.needsReview, let definition = row.definition {
                Button("Review…") {
                    model.reviewSwitch(definition)
                }
                .disabled(isBusy)
            } else {
                Text(row.state)
                    .foregroundStyle(row.standing == .attention ? Color.orange : Color.secondary)
            }

            if row.hasApproval {
                Menu {
                    Button("Revoke Approval") {
                        model.revokeSwitch(row.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(isBusy)
                .accessibilityLabel("Options for \(row.name)")
            }
        }
        .padding(.vertical, 3)
        .help(row.definition?.reviewText ?? row.name)
    }

    private var threadsSection: some View {
        Section("Threads") {
            HStack(spacing: 8) {
                TextField("", text: $linkInput, prompt: Text("Paste T3 thread link"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitThread()
                    }
                Button(model.isAddingThread ? "Adding…" : "Add") {
                    submitThread()
                }
                .disabled(
                    linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || model.isAddingThread
                        || model.isSwitching
                        || model.isSending
                )
            }

            ForEach(model.state.entries) { entry in
                threadRow(entry)
            }

            if let activeMode = model.activeMode, let verb = activeMode.deliveryKind?.actionLabel,
               !model.state.entries.isEmpty {
                let pendingCount = model.pendingEntriesForActiveMode.count
                HStack {
                    Spacer()
                    Button {
                        Task { await model.sendPendingNotifications(for: activeMode) }
                    } label: {
                        HStack(spacing: 6) {
                            if model.isSending {
                                ProgressView().controlSize(.small)
                            }
                            Text(pendingCount > 0 ? "Send \(verb) (\(pendingCount))" : "\(verb) Up to Date")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        pendingCount == 0
                            || model.isSwitching
                            || model.isSending
                            || model.isAddingThread
                            || !model.canSendForActiveMode
                    )
                }
            }
        }
    }

    private var serverSection: some View {
        Section("T3 Server (SSH)") {
            TextField("SSH Target", text: $draftSettings.sshTarget, prompt: Text("user@host"))
            TextField("SSH HostName", text: $draftSettings.sshHostName, prompt: Text("Optional IP or hostname"))
            TextField("Remote t3 Path", text: $draftSettings.remoteT3Path, prompt: Text("/path/to/t3"))
            TextField("Environment ID", text: $draftSettings.allowedEnvironmentID, prompt: Text("Optional T3 environment UUID"))

            VStack(alignment: .leading, spacing: 4) {
                Text("Pause Message ({mode})")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $draftSettings.pauseMessage)
                    .font(.callout)
                    .frame(height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Resume Message ({mode})")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $draftSettings.resumeMessageTemplate)
                    .font(.callout)
                    .frame(height: 68)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            }

            HStack {
                Button("Defaults") {
                    draftSettings.pauseMessage = ConnectionSettings.defaultPauseMessage
                    draftSettings.resumeMessageTemplate = ConnectionSettings.defaultResumeMessageTemplate
                }

                Spacer()

                if draftSettings != model.state.settings {
                    Button("Revert") {
                        draftSettings = model.state.settings
                    }
                }

                Button("Save") {
                    _ = model.saveSettings(draftSettings)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draftSettings == model.state.settings || model.isSwitching || model.isSending)
            }
        }
    }

    private var generalSection: some View {
        Section("General") {
            Toggle("Launch at Login", isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.updateLaunchAtLogin($0) }
            ))
        }
    }

    private func threadRow(_ entry: ThreadEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { entry.selected },
                    set: { _ in model.toggleSelection(entryID: entry.id) }
                ))
                .labelsHidden()
                .disabled(model.isSwitching || model.isSending)

                Text(entry.title)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                entryStateBadge(entry)

                if entry.lastDeliveryKind != nil || entry.lastDeliveryState != nil || entry.departureDeadline != nil {
                    Button {
                        model.resetEntryState(entryID: entry.id)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isSwitching || model.isSending)
                    .help("Reset sent state")
                }

                Button {
                    model.removeEntry(entryID: entry.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(model.isSwitching || model.isSending)
                .help("Remove thread")
            }

            if let note = model.rowFeedback[entry.id] {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func entryStateBadge(_ entry: ThreadEntry) -> some View {
        let label: String
        let tint: Color
        if entry.lastDeliveryState == .uncertain {
            label = "Check T3"
            tint = .orange
        } else if let leaving = entry.departureLabel {
            label = leaving
            tint = .blue
        } else if let kind = entry.lastDeliveryKind {
            label = kind.pastTenseLabel
            tint = kind == .pause ? .secondary : .green
        } else {
            label = "New"
            tint = .blue
        }
        return Text(label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14))
            .foregroundStyle(tint)
            .clipShape(Capsule())
    }

    private var menuAccessSetup: some View {
        let app = Bundle.main.bundleURL
        let packaged = app.pathExtension == "app"
        let name = packaged ? app.lastPathComponent : "MacModes.app"
        return VStack(alignment: .leading, spacing: 8) {
            Text("In Privacy & Security → \(MenuAccess.pane), select \(name) and approve access. If it’s missing, click + and choose it from Applications.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Open System Settings") { model.openAccessibilitySettings() }
                if packaged {
                    HStack(spacing: 4) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                            .resizable()
                            .frame(width: 24, height: 24)
                        Text("Drag \(name) to the list")
                            .font(.callout)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onDrag { NSItemProvider(object: app as NSURL) }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func bannerView(_ banner: StatusBanner, dismissible: Bool = true) -> some View {
        let color: Color = switch banner.tone {
        case .info: .blue
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Text(banner.text)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if dismissible {
                    Button {
                        model.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
            }
            if banner.showAccessibilityAction && (!dismissible || !model.needsAccessibility) {
                menuAccessSetup
            }
        }
        .padding(8)
        .background(color.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(color.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func submitThread() {
        let raw = linkInput
        Task {
            if await model.addThread(rawInput: raw) {
                linkInput = ""
            }
        }
    }
}

private struct UpdateSettings: View {
    let updater: SPUUpdater
    let busy: Bool
    @State private var checks = false
    @State private var installs = false
    @State private var canCheck = false

    var body: some View {
        Section("Updates") {
            Toggle("Check daily for updates", isOn: Binding(
                get: { checks },
                set: { enabled in
                    if !enabled { updater.automaticallyDownloadsUpdates = false }
                    updater.automaticallyChecksForUpdates = enabled
                }
            ))
            Toggle("Download and install updates automatically", isOn: Binding(
                get: { installs && checks },
                set: { updater.automaticallyDownloadsUpdates = $0 }
            ))
            .disabled(!checks)
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!canCheck || busy)
        }
        .onReceive(updater.publisher(for: \.automaticallyChecksForUpdates)) { checks = $0 }
        .onReceive(updater.publisher(for: \.automaticallyDownloadsUpdates)) { installs = $0 }
        .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
