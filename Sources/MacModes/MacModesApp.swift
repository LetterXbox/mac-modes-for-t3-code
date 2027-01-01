import AppKit
import Combine
import ModeCore
import SwiftUI
import Sparkle

enum ModeSymbol {
    static func resolve(_ name: String) -> String {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? MenuBarIconState.unsetSymbol : name
    }
}

extension SwitchRow.Standing {
    var symbol: String {
        switch self {
        case .attention: "exclamationmark.triangle.fill"
        case .ready: "checkmark.circle.fill"
        case .unchecked: "circle.dotted"
        case .idle: "circle"
        }
    }

    var color: NSColor {
        switch self {
        case .attention: .systemOrange
        case .ready: .systemGreen
        case .unchecked, .idle: .secondaryLabelColor
        }
    }

    @MainActor
    var menuImage: NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }
}

@main
@MainActor
final class MacModesDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var managerWindow: NSWindow?
    private var model: AppModel?
    private var monitor: SystemEventMonitor?
    private var stateObservation: AnyCancellable?
    private var isMenuOpen = false
    private var displayedMenuEntryIDs: [String]?
    private var displayedProfiles: [ModeProfile] = []
    private var modeMenuItems: [(profile: ModeProfile, item: NSMenuItem)] = []
    private var displayedOverview: SwitchOverview?
    private weak var headerItem: NSMenuItem?
    private weak var switchesItem: NSMenuItem?
    private weak var refreshItem: NSMenuItem?
    private weak var threadsItem: NSMenuItem?
    private var departureSnapshot: AppState?
    private weak var prepareItem: NSMenuItem?
    private weak var cancelItem: NSMenuItem?
    private weak var sendActionItem: NSMenuItem?

    static func main() {
        let app = NSApplication.shared
        let delegate = MacModesDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        let appModel = AppModel()
        self.model = appModel

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        self.statusMenu = menu

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = menu
        self.statusItem = item
        renderStatusIcon(appModel.menuBarIconState)

        stateObservation = appModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleModelDidChange()
                }
            }

        let eventMonitor = SystemEventMonitor { [weak appModel] event in
            Task { @MainActor in
                appModel?.handleSystemEvent(event)
            }
        }
        eventMonitor.start()
        self.monitor = eventMonitor

        if appModel.needsAccessibility {
            openManagerWindow(.switches)
        } else {
            Task { await appModel.refreshStatus() }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.refreshAccessibility()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let model, model.busy {
            model.statusBanner = StatusBanner(.warning, "Wait for the current operation to finish before quitting.")
            openManagerWindow()
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        stateObservation?.cancel()
        monitor?.stop()
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        model?.reloadModes()
        rebuildMenu(menu)
        if let model {
            Task { await model.refreshStatus() }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
    }

    private func handleModelDidChange() {
        guard let model else { return }
        renderStatusIcon(model.menuBarIconState)
        if isMenuOpen {
            if menuIsStale(model) {
                invalidateOpenMenu()
                return
            }
            updateLiveMenuItems()
        }
    }

    private func menuIsStale(_ model: AppModel) -> Bool {
        guard let displayedMenuEntryIDs else { return false }
        return model.state.entries.map(\.id) != displayedMenuEntryIDs || model.profiles != displayedProfiles
    }

    private func invalidateOpenMenu() {
        sendActionItem?.isEnabled = false
        for (_, item) in modeMenuItems {
            item.isEnabled = false
        }
        statusMenu?.cancelTracking()
    }

    private func renderStatusIcon(_ state: MenuBarIconState) {
        guard let button = statusItem?.button else { return }
        let baseConfig = NSImage.SymbolConfiguration(pointSize: 14.5, weight: .medium)
        let symbolName = ModeSymbol.resolve(state.symbolName)
        let image: NSImage?
        if state.isWarning {
            let colorConfig = NSImage.SymbolConfiguration(paletteColors: [.systemOrange])
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: state.tooltip)?
                .withSymbolConfiguration(baseConfig.applying(colorConfig))
            image?.isTemplate = false
        } else {
            image = NSImage(systemSymbolName: symbolName, accessibilityDescription: state.tooltip)?
                .withSymbolConfiguration(baseConfig)
            image?.isTemplate = true
        }
        button.image = image
        button.toolTip = state.tooltip
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        modeMenuItems.removeAll()
        displayedOverview = nil
        sendActionItem = nil

        guard let model else {
            displayedMenuEntryIDs = nil
            return
        }
        displayedMenuEntryIDs = model.state.entries.map(\.id)
        displayedProfiles = model.profiles

        departureSnapshot = model.state

        let header = NSMenuItem(title: "", action: #selector(openSwitchesAction(_:)), keyEquivalent: "")
        header.target = self
        menu.addItem(header)
        headerItem = header

        if model.needsAccessibility {
            let setup = menu.addItem(
                withTitle: "Set Up Menu Access…", action: #selector(openSwitchesAction(_:)), keyEquivalent: ""
            )
            setup.target = self
        }
        if model.needsAttention, let banner = model.statusBanner, !model.isSetupWarning(banner) {
            let alertItem = NSMenuItem(
                title: "⚠ \(banner.text)",
                action: #selector(openManagerAction(_:)),
                keyEquivalent: ""
            )
            alertItem.target = self
            alertItem.isEnabled = true
            menu.addItem(alertItem)
        } else if model.configurationIssue != nil {
            let issueItem = NSMenuItem(
                title: "⚠ Check modes.json",
                action: #selector(openManagerAction(_:)),
                keyEquivalent: ""
            )
            issueItem.target = self
            menu.addItem(issueItem)
        }

        menu.addItem(.separator())

        let modeConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        for mode in displayedProfiles {
            let modeItem = NSMenuItem(
                title: mode.name,
                action: #selector(selectModeAction(_:)),
                keyEquivalent: ""
            )
            modeItem.target = self
            modeItem.representedObject = mode
            modeItem.state = model.activeMode == mode ? .on : .off
            modeItem.isEnabled = !(model.isSwitching || model.isSending || model.isAddingThread)
            let symbol = NSImage(systemSymbolName: ModeSymbol.resolve(mode.symbol), accessibilityDescription: mode.name)?
                .withSymbolConfiguration(modeConfig)
            symbol?.isTemplate = true
            modeItem.image = symbol
            menu.addItem(modeItem)
            modeMenuItems.append((mode, modeItem))
        }

        if model.activeMode != nil {
            let clearItem = NSMenuItem(
                title: "Clear Mode",
                action: #selector(clearModeAction(_:)),
                keyEquivalent: ""
            )
            clearItem.target = self
            clearItem.isEnabled = !(model.isSwitching || model.isSending)
            menu.addItem(clearItem)
        }

        menu.addItem(.separator())
        addSwitchItems(to: menu)
        menu.addItem(.separator())
        addThreadItems(to: menu, model: model)
        addDepartureItems(to: menu, model: model)
        menu.addItem(.separator())

        if let updates = model.updates {
            let check = menu.addItem(
                withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: ""
            )
            check.target = self
            check.isEnabled = !model.busy && updates.updater.canCheckForUpdates
        }

        let quitItem = NSMenuItem(
            title: "Quit Mac Modes",
            action: #selector(quitAction(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.isEnabled = !(model.isSending || model.isSwitching)
        menu.addItem(quitItem)

        updateLiveMenuItems()
    }

    private func makeSubmenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        return submenu
    }

    private func addSwitchItems(to menu: NSMenu) {
        let switches = menu.addItem(withTitle: "Switches", action: nil, keyEquivalent: "")
        switches.submenu = makeSubmenu()
        switchesItem = switches

        let manage = menu.addItem(
            withTitle: "Manage Switches…", action: #selector(openSwitchesAction(_:)), keyEquivalent: ","
        )
        manage.target = self
    }

    private func addThreadItems(to menu: NSMenu, model: AppModel) {
        let threads = menu.addItem(withTitle: "Threads", action: nil, keyEquivalent: "")
        let submenu = makeSubmenu()
        for entry in model.state.entries {
            let rowItem = NSMenuItem()
            rowItem.view = ThreadMenuItemView(
                entry: entry,
                isEnabled: !(model.isSwitching || model.isSending)
            ) { [weak self] entryID in
                self?.toggleThreadFromMenu(entryID: entryID) ?? false
            }
            submenu.addItem(rowItem)
        }
        if !model.state.entries.isEmpty {
            submenu.addItem(.separator())
        }
        let manage = submenu.addItem(
            withTitle: "Manage Threads & Settings…", action: #selector(openThreadsAction(_:)), keyEquivalent: ""
        )
        manage.target = self
        threads.submenu = submenu
        threadsItem = threads

        if let activeMode = model.activeMode, activeMode.deliveryKind != nil, !model.state.entries.isEmpty {
            let sendItem = menu.addItem(withTitle: "", action: #selector(sendPendingAction(_:)), keyEquivalent: "")
            sendItem.target = self
            sendItem.representedObject = activeMode
            sendActionItem = sendItem
        }
    }

    private func addDepartureItems(to menu: NSMenu, model: AppModel) {
        let prepare = menu.addItem(withTitle: "Prepare to Leave", action: nil, keyEquivalent: "")
        let options = makeSubmenu()
        for minutes in model.departurePresets {
            let duration = minutes.isMultiple(of: 60)
                ? (minutes == 60 ? "1 hour" : "\(minutes / 60) hours")
                : (minutes == 1 ? "1 minute" : "\(minutes) minutes")
            let item = options.addItem(withTitle: "In \(duration)", action: #selector(departureAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
        }
        prepare.submenu = options
        prepareItem = prepare
        let cancel = menu.addItem(withTitle: "Cancel Departure", action: #selector(departureAction(_:)), keyEquivalent: "")
        cancel.target = self
        cancel.tag = 0
        cancelItem = cancel
    }

    private func updateLiveMenuItems() {
        guard let model else { return }
        updateSwitchItems(model)
        updateModeMenuItems()
        updateSendActionItem()
    }

    private func updateSwitchItems(_ model: AppModel) {
        let overview = model.overview
        if overview != displayedOverview {
            displayedOverview = overview
            headerItem?.title = overview.title
            headerItem?.subtitle = overview.summary
            headerItem?.isEnabled = overview.attentionCount > 0
            headerItem?.image = overview.attentionCount > 0 ? SwitchRow.Standing.attention.menuImage : nil
            if let submenu = switchesItem?.submenu { fill(submenu, with: overview) }
        }
        refreshItem?.isEnabled = !(model.isRefreshing || model.isSwitching)
    }

    private func fill(_ submenu: NSMenu, with overview: SwitchOverview) {
        submenu.removeAllItems()
        for row in overview.menuRows {
            let item = submenu.addItem(
                withTitle: row.name, action: #selector(openSwitchesAction(_:)), keyEquivalent: ""
            )
            item.target = self
            item.image = row.standing.menuImage
            item.badge = NSMenuItemBadge(string: row.menuLabel)
            item.toolTip = row.issue
        }
        submenu.addItem(.separator())
        let manage = submenu.addItem(
            withTitle: "Manage Switches…", action: #selector(openSwitchesAction(_:)), keyEquivalent: ""
        )
        manage.target = self
        if overview.hiddenMenuRowCount > 0 {
            manage.badge = NSMenuItemBadge(string: "\(overview.hiddenMenuRowCount) more")
        }
        let refresh = submenu.addItem(
            withTitle: "Refresh Status", action: #selector(refreshStatusAction(_:)), keyEquivalent: "r"
        )
        refresh.target = self
        refreshItem = refresh
    }

    private func modeBadge(for mode: ModeProfile, model: AppModel) -> NSMenuItemBadge? {
        let count = model.pendingEntries(for: mode).count
        guard let kind = mode.deliveryKind, count > 0 else { return nil }
        return NSMenuItemBadge(string: "\(kind.actionLabel) \(count)")
    }

    private func updateDepartureItems() {
        guard let model else { return }
        let busy = model.isAddingThread || model.isSending || model.isSwitching
        let count = model.departureTargets(cancelling: false).count
        let cancelling = model.departureTargets(cancelling: true).count
        prepareItem?.title = count == 0 ? "Prepare to Leave" : "Prepare to Leave (\(count))"
        prepareItem?.isEnabled = !busy && count > 0 && (prepareItem?.submenu?.items.count ?? 0) > 0
        cancelItem?.title = "Cancel Departure (\(cancelling))"
        cancelItem?.isHidden = cancelling == 0
        cancelItem?.isEnabled = !busy && cancelling > 0
    }

    @objc private func departureAction(_ sender: NSMenuItem) {
        guard let model, let expected = departureSnapshot else { return }
        let minutes = sender.tag == 0 ? nil : sender.tag
        Task {
            await model.sendDeparture(minutes: minutes, expected: expected)
            if model.needsAttention { openManagerWindow(.threads) }
        }
    }

    private func updateModeMenuItems() {
        updateDepartureItems()
        guard let model else { return }
        if menuIsStale(model) {
            invalidateOpenMenu()
            return
        }
        let busy = model.isSwitching || model.isSending || model.isAddingThread
        let selected = model.state.entries.filter(\.selected).count
        threadsItem?.badge = selected > 0 ? NSMenuItemBadge(string: "\(selected) selected") : nil
        for (mode, item) in modeMenuItems {
            item.badge = modeBadge(for: mode, model: model)
            item.state = model.activeMode == mode ? .on : .off
            item.isEnabled = !busy
        }
    }

    private func updateSendActionItem() {
        guard let model, let sendItem = sendActionItem else { return }
        if menuIsStale(model) {
            invalidateOpenMenu()
            return
        }
        guard let activeMode = model.activeMode, let verb = activeMode.deliveryKind?.actionLabel,
              activeMode == sendItem.representedObject as? ModeProfile else {
            sendItem.isEnabled = false
            sendItem.isHidden = true
            return
        }
        let pendingCount = model.pendingEntriesForActiveMode.count
        sendItem.title = "Send \(verb) (\(pendingCount))"
        sendItem.isHidden = pendingCount == 0
        sendItem.isEnabled = pendingCount > 0
            && !model.isSwitching
            && !model.isSending
            && !model.isAddingThread
            && model.canSendForActiveMode
    }

    private func toggleThreadFromMenu(entryID: String) -> Bool {
        guard let model else { return false }
        let previousBanner = model.statusBanner
        guard departureSnapshot == model.state else {
            invalidateOpenMenu()
            return model.state.entries.first(where: { $0.id == entryID })?.selected ?? false
        }
        model.toggleSelection(entryID: entryID)
        departureSnapshot = model.state
        updateModeMenuItems()
        updateSendActionItem()
        if model.statusBanner != previousBanner, model.needsAttention {
            statusMenu?.cancelTracking()
            openManagerWindow(.threads)
        }
        return model.state.entries.first(where: { $0.id == entryID })?.selected ?? false
    }

    @objc private func selectModeAction(_ sender: NSMenuItem) {
        guard let model, let mode = sender.representedObject as? ModeProfile else { return }
        let expectedEntryIDs = displayedMenuEntryIDs
        Task {
            await model.selectMode(mode, expectedEntryIDs: expectedEntryIDs)
            if model.needsAttention {
                openManagerWindow(.switches)
            }
        }
    }

    @objc private func clearModeAction(_ sender: AnyObject?) {
        model?.clearActiveMode()
    }

    @objc private func sendPendingAction(_ sender: NSMenuItem) {
        guard let model, let activeMode = sender.representedObject as? ModeProfile else { return }
        let expectedEntryIDs = displayedMenuEntryIDs
        if let expectedEntryIDs, model.state.entries.map(\.id) != expectedEntryIDs {
            model.statusBanner = StatusBanner(
                .warning,
                "Thread list changed while the menu was open. Check recipients before sending."
            )
            openManagerWindow()
            return
        }
        Task {
            if let expectedEntryIDs, model.state.entries.map(\.id) != expectedEntryIDs {
                model.statusBanner = StatusBanner(
                    .warning,
                    "Thread list changed while the menu was open. Check recipients before sending."
                )
                openManagerWindow()
                return
            }
            await model.sendPendingNotifications(for: activeMode)
            if model.needsAttention {
                openManagerWindow(.threads)
            }
        }
    }

    @objc private func refreshStatusAction(_ sender: AnyObject?) {
        guard let model else { return }
        model.reloadModes()
        Task { await model.refreshStatus() }
    }

    @objc private func openManagerAction(_ sender: AnyObject?) {
        openManagerWindow()
    }

    @objc private func openSwitchesAction(_ sender: AnyObject?) {
        openManagerWindow(.switches)
    }

    @objc private func openThreadsAction(_ sender: AnyObject?) {
        openManagerWindow(.threads)
    }

    @objc private func checkForUpdates(_ sender: AnyObject?) {
        guard let model, !model.busy, let updates = model.updates, updates.updater.canCheckForUpdates else { return }
        NSApp.activate()
        updates.checkForUpdates(sender)
    }

    @objc private func quitAction(_ sender: AnyObject?) {
        NSApp.terminate(nil)
    }

    private func openManagerWindow(_ tab: ManagerTab? = nil) {
        guard let model else { return }
        if let tab { model.managerTab = tab }
        model.reloadModes()
        let window: NSWindow
        if let existing = managerWindow {
            window = existing
        } else {
            let hosting = NSHostingController(rootView: ManagerView(model: model))
            let created = NSWindow(contentViewController: hosting)
            created.title = "Mac Modes"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.setContentSize(NSSize(width: 520, height: 640))
            created.contentMinSize = NSSize(width: 480, height: 500)
            created.isReleasedWhenClosed = false
            created.center()
            self.managerWindow = created
            window = created
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Mac Modes")
        appMenu.addItem(withTitle: "Quit Mac Modes", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }
}

@MainActor
private final class ThreadMenuItemView: NSView {
    private let entryID: String
    private let onToggle: (String) -> Bool
    private let checkbox: NSButton
    private let badgeLabel: NSTextField

    init(entry: ThreadEntry, isEnabled: Bool, onToggle: @escaping (String) -> Bool) {
        self.entryID = entry.id
        self.onToggle = onToggle
        self.checkbox = NSButton(checkboxWithTitle: entry.title, target: nil, action: nil)
        self.badgeLabel = NSTextField(labelWithString: Self.badgeText(for: entry))
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 24))

        autoresizingMask = [.width]

        checkbox.target = self
        checkbox.action = #selector(checkboxClicked(_:))
        checkbox.state = entry.selected ? .on : .off
        checkbox.isEnabled = isEnabled
        checkbox.font = .menuFont(ofSize: 13)
        checkbox.lineBreakMode = .byTruncatingTail
        checkbox.cell?.usesSingleLineMode = true
        checkbox.translatesAutoresizingMaskIntoConstraints = false
        checkbox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = Self.badgeColor(for: entry)
        badgeLabel.alignment = .right
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(checkbox)
        addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            checkbox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            checkbox.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: checkbox.trailingAnchor, constant: 10),
            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        let desiredWidth = min(360, max(240, ceil(checkbox.fittingSize.width + badgeLabel.fittingSize.width + 44)))
        setFrameSize(NSSize(width: desiredWidth, height: 24))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func checkboxClicked(_ sender: NSButton) {
        let updatedSelected = onToggle(entryID)
        checkbox.state = updatedSelected ? .on : .off
    }

    private static func badgeText(for entry: ThreadEntry) -> String {
        if entry.lastDeliveryState == .uncertain {
            return "Check T3"
        }
        if let label = entry.departureLabel { return label }
        if let kind = entry.lastDeliveryKind {
            return kind.pastTenseLabel
        }
        return "New"
    }

    private static func badgeColor(for entry: ThreadEntry) -> NSColor {
        if entry.lastDeliveryState == .uncertain {
            return .systemOrange
        }
        if entry.departureDeadline != nil { return .systemBlue }
        if let kind = entry.lastDeliveryKind {
            return kind == .pause ? .secondaryLabelColor : .systemGreen
        }
        return .systemBlue
    }
}
