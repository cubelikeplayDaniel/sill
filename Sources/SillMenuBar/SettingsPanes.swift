import AppKit
import Combine
import SwiftUI
import SillHostCore
import StreamProtocol

/// One Settings tab: a grouped Form, 520 pt wide. The controls bind straight to
/// `settings.config`, whose didSet is the one path to the host (see HostSettings).
struct SettingsPane: View {
    let tab: SettingsTab
    let model: AppModel
    /// The previews (DebugHooks): General's update section in this state instead of the live one,
    /// so a render does not depend on what an earlier run stored.
    var previewUpdates: UpdatePolicy.Pane?
    /// …and its clipboard section with macOS's answer as given, never read from this Mac.
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    /// …and what the macOS firewall does as given (FirewallRule), never asked.
    var previewFirewall: FirewallRule.Verdict?
    /// …and Virtual Display's with this host status (Sill's display for a Mac with no screen, the guard for #380).
    var previewStatus: HostStatusSnapshot?

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralPane(model: model, settings: model.settings, previewUpdates: previewUpdates,
                                       previewClipboardAccess: previewClipboardAccess, previewFirewall: previewFirewall)
            case .devices: LiveDevicesPane(model: model, settings: model.settings)
            case .streaming: StreamingPane(model: model, settings: model.settings)
            case .virtualDisplay: VirtualDisplayPane(model: model, settings: model.settings, previewStatus: previewStatus)
            case .permissions: PermissionsPane(model: model)
            case .remoteAccess: LiveRemoteAccessPane(model: model, settings: model.settings)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        // Permissions and the login item change behind Sill's back, in System Settings. Re-read
        // them once a second, only while this tab is on screen, and when Sill becomes active; an
        // idle Sill with Settings closed wakes for nothing. The Devices and Remote Access panes
        // follow the host's status, which is pushed, so they poll nothing.
        .task(id: model.visibleSettingsTab == tab) {
            // General on screen: whether the macOS firewall blocks Sill, asked again (FirewallCheck).
            if model.visibleSettingsTab == tab, tab == .general { model.coordinator?.checkFirewall() }
            guard model.visibleSettingsTab == tab, tab != .streaming, tab != .devices, tab != .remoteAccess else { return }
            while !Task.isCancelled {
                model.permissions.refresh()
                model.loginItem.refresh()
                // Where Sill runs, for Update Now (nothing unless a release is offered and it is available).
                if tab == .general { model.updater.refresh() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
            model.loginItem.refresh()
            if tab == .general { model.updater.refresh() }
            // Back from Terminal with the command run: General's firewall line follows.
            if model.visibleSettingsTab == tab, tab == .general { model.coordinator?.checkFirewall() }
        }
    }
}

/// Footer text the way System Settings sets it: small, secondary, from the leading edge.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An orange problem line with its sign.
struct Warning: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A system error message inside a sentence of ours: without its own full stop.
func withoutFullStop(_ text: String) -> String {
    text.hasSuffix(".") ? String(text.dropLast()) : text
}

// MARK: General

private struct GeneralPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewUpdates: UpdatePolicy.Pane?
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    var previewFirewall: FirewallRule.Verdict?

    private static let runsFromApplications = Bundle.main.bundlePath.hasPrefix("/Applications/")

    var body: some View {
        Form {
            Section {
                Toggle("开机自动启动", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) }))
                    .disabled(!model.loginItem.available)
                if !model.loginItem.available {
                    Footnote("仅当从应用程序包 (.app) 运行 Sill 时可用。")
                } else if model.loginItem.needsApproval {
                    LabeledContent("等待系统批准") {
                        Button("在系统设置中批准…") { model.loginItem.openSystemSettings() }
                    }
                }
                if let error = model.loginItem.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                LabeledContent("运行位置") {
                    Text(Bundle.main.bundlePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !Self.runsFromApplications {
                    Label("登录项和系统权限均绑定此 Sill 副本。建议仅在“应用程序”文件夹中保留一份副本。",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                LabeledContent("局域网显示名称") { Text(networkName) }
            } footer: {
                HStack(spacing: 4) {
                    Text("这是此 Mac 的电脑名称。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("在“共享”设置中修改…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.footnote)
                    Spacer(minLength: 0)
                }
            }
            // Beside the name devices see: the macOS firewall keeping them out (FirewallRule), only
            // while it does.
            if let firewall = previewFirewall ?? model.coordinator?.status.snapshot.firewall, firewall.blocksDevices {
                FirewallSection(verdict: firewall)
            }
            // How devices reach this Mac, so beside its name on the network. Applies at once without
            // restarting the stream (the listener is replaced); enabled in test pattern mode too,
            // where it is saved and changes only the listener.
            Section {
                Toggle("无线直连", isOn: $settings.config.directWireless)
            } footer: {
                Footnote("让附近的 iPad 或 iPhone 即使未连接同一 Wi\u{2011}Fi 也能像隔空投送 (AirDrop) 一样直连此 Mac。开启后 Wi\u{2011}Fi 串流可能偶尔出现卡顿。附近使用 Sill 的设备都能发现此 Mac。仅已配对的设备可以连接（除非关闭了“需要配对”）。")
            }
            // The clipboard both ways (HostClipboard): at once, no restart. Each device has its own
            // switch too. macOS's answer is read with the permissions (once a second while this pane
            // shows, and when Sill becomes active), never in a preview.
            ClipboardSection(shareClipboard: $settings.config.shareClipboard,
                             access: previewClipboardAccess ?? model.permissions.clipboardAccess,
                             allow: { model.permissions.allowClipboard() })
            if let preview = previewUpdates {
                UpdatesSection(pane: preview, automatic: .constant(true))
            } else {
                UpdatesSection(pane: model.updates.pane, install: model.updater.pane, installAvailable: model.updater.available,
                               automatic: $settings.updateCheck, autoSwitch: model.updater.automaticSwitch,
                               autoUpdate: Binding(get: { model.updater.memory.on }, set: { model.updater.setAutomaticUpdate($0) }),
                               nightlySwitch: model.updater.nightlySwitch,
                               nightly: Binding(get: { model.updater.memory.nightly }, set: { model.updater.setNightly($0) }),
                               actions: UpdatesSection.Actions(checkNow: { model.updates.checkNow() },
                                                               openRelease: { NSWorkspace.shared.open($0) },
                                                               updateNow: { model.updater.updateNow() },
                                                               confirm: { model.updater.confirm() },
                                                               cancel: { model.updater.cancelUpdate() }))
            }
            Section {
                HStack {
                    Button("查看日志…") { model.showLog?() }
                    Button("在访达中显示日志文件") {
                        if let url = HostLog.shared.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    .disabled(HostLog.shared.fileURL == nil)
                }
            }
            Section {
                // A way out when the status item is hidden (a crowded menu bar, the notch).
                Button("退出 Sill") { NSApp.terminate(nil) }
            } footer: {
                Footnote("Sill \(AppModel.version) (\(AppModel.build)) · 免费开源软件。")
            }
        }
    }

    private var networkName: String {
        let snapshot = model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        switch snapshot.network {
        case .advertising(let name): return "“\(name)”"
        case .notAdvertised: return "未广播（测试画面模式）"
        case .failed: return "不可见（监听器启动失败）"
        case .waiting: return "暂不可见（正在等待网络）"
        case .starting, .registering: return "正在注册…"
        }
    }
}

// MARK: Firewall

/// The macOS firewall keeps devices out (FirewallRule; a user's report of 2026-10-29), in the
/// Permissions pane's style: what it blocks and why that matters, then the Terminal command that
/// unblocks Sill, the running executable's path in it, with Copy; or, for Block all incoming
/// connections, where to turn it off. Nothing while the firewall lets devices in. Sill never runs the
/// command itself (it needs an administrator). Drawn alone in the previews in each verdict.
struct FirewallSection: View {
    let verdict: FirewallRule.Verdict
    @State private var copied = false

    var body: some View {
        if let line = FirewallRule.Copy.paneLine(verdict) {
            let command = FirewallRule.Copy.command(verdict)
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        if let command {
                            Button(copied ? "已拷贝" : "拷贝") { copy(command) }
                                .help("拷贝命令以粘贴到终端运行")
                        }
                    }
                } label: {
                    Text("防火墙")
                    Text(line)
                }
                if let lines = FirewallRule.Copy.commandLines(verdict) {
                    // A line for the tool and one for each option, never "--" over "unblockapp".
                    Text(verbatim: lines.joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(command ?? "")
                }
            }
        }
    }

    /// The command onto the clipboard, and "Copied" on the button for 2 s (VoiceOver hears it).
    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        AccessibilityNotification.Announcement("Copied").post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

// MARK: Clipboard

/// Share clipboard with devices (HostClipboard, docs/clipboard-plan.md): the switch and its footnote,
/// and while the switch is on and macOS does not allow every read Sill makes on its own
/// (ClipboardPolicy.MacAccess), why what is copied here stays on this Mac and the way to allow it.
/// Drawn alone in the previews in each of macOS's answers (DebugHooks).
struct ClipboardSection: View {
    @Binding var shareClipboard: Bool
    let access: ClipboardPolicy.MacAccess
    var allow: () -> Void = {}

    var body: some View {
        Section {
            Toggle("与设备共享剪贴板", isOn: $shareClipboard)
            if shareClipboard, let warning = ClipboardPolicy.Copy.macAccessWarning(access) {
                VStack(alignment: .leading, spacing: 6) {
                    Warning(warning)
                    if let hint = ClipboardPolicy.Copy.macAccessHint(access) {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(ClipboardPolicy.Copy.macAccessButton, action: allow)
                }
            }
        } footer: {
            Footnote(ClipboardPolicy.Copy.macFootnote)
        }
    }
}

// MARK: Updates

/// Settings › General's update check: the automatic switch, the line (what the last check found, or
/// why Sill cannot check), Open Release Page… while a newer release is offered, and Check Now. With
/// Update Now in this build (`installAvailable`), its button beside them, its progress, its question
/// before a disconnect, and why it cannot run here (docs/one-click-update-plan.md §4.7). Plain values
/// in, so the previews draw every state. Errors show here and in the log, never in an alert.
struct UpdatesSection: View {
    struct Actions {
        var checkNow: () -> Void = {}
        var openRelease: (URL) -> Void = { _ in }
        var updateNow: () -> Void = {}
        var confirm: () -> Void = {}
        var cancel: () -> Void = {}
    }

    let pane: UpdatePolicy.Pane
    var install = UpdateInstallPolicy.Pane()
    var installAvailable = false
    @Binding var automatic: Bool
    /// Automatically update Sill (UpdateAutoPolicy): shown only in a build with Update Now. Settings is the only
    /// place that turns it on (AppUpdater.setAutomaticUpdate).
    var autoSwitch = UpdateAutoPolicy.Switch()
    var autoUpdate: Binding<Bool> = .constant(false)
    /// "Use nightly builds" (plan §16): shown only where Update Now is and a nightly key is compiled in.
    var nightlySwitch = UpdateAutoPolicy.Switch()
    var nightly: Binding<Bool> = .constant(false)
    var actions = Actions()

    var body: some View {
        Section {
            Toggle("自动检查更新", isOn: $automatic)
            if autoSwitch.shown {
                Toggle("自动安装 Sill 更新", isOn: autoUpdate)
                    .disabled(!autoSwitch.enabled)
                // Why it can't act here; said once (Update Now's row may say the same refusal under its button).
                if let note = autoSwitch.note, note != install.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if nightlySwitch.shown {
                Toggle("使用每夜构建版", isOn: nightly)
                    .disabled(!nightlySwitch.enabled)
                if let note = nightlySwitch.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    if install.updateNow {
                        Button(install.updateNowTitle) { actions.updateNow() }
                            .disabled(!install.updateNowEnabled)
                    }
                    if let url = pane.releasePage {
                        Button("打开发布页面…") { actions.openRelease(url) }
                    }
                    Button("立即检查") { actions.checkNow() }
                        .disabled(!pane.canCheck || install.busy)
                }
            } label: {
                // The line, and under it on a line of its own the download's size ("2.4 of 5.9 MB").
                VStack(alignment: .leading, spacing: 2) {
                    // After an update the person started: "Sill 0.6.3 was installed successfully.", in green.
                    if let installed = install.installed {
                        Text(installed)
                            .foregroundStyle(Color.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(install.line ?? pane.line)
                        .foregroundStyle((install.line != nil ? install.failed : pane.failed) ? Color.orange : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = install.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            // VoiceOver hears Check Now's result, which arrives after the click.
            .onChange(of: pane.resultID) { _, _ in
                AccessibilityNotification.Announcement(pane.line).post()
            }
            // …and each step of an update, and its question.
            .onChange(of: install.announce) { _, line in
                if let line { AccessibilityNotification.Announcement(line).post() }
            }
            if install.progress != nil || install.spinning {
                HStack(spacing: 8) {
                    if let progress = install.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().controlSize(.small)
                        Spacer(minLength: 0)
                    }
                    if install.cancel, install.question == nil {
                        Button("Cancel") { actions.cancel() }
                    }
                }
            }
            if let question = install.question {
                VStack(alignment: .leading, spacing: 8) {
                    Text(question)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(install.confirmTitle ?? "Update") { actions.confirm() }
                        Button("Cancel") { actions.cancel() }
                    }
                }
            }
            // A copy the automatic update checked waits for its moment: its Cancel beside the note (no progress
            // bar or question to carry it).
            let waitingCancel = install.cancel && install.progress == nil && !install.spinning && install.question == nil
            if let note = install.note {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if waitingCancel {
                        Spacer(minLength: 8)
                        Button("Cancel") { actions.cancel() }
                    }
                }
            } else if waitingCancel {
                HStack {
                    Spacer()
                    Button("Cancel") { actions.cancel() }
                }
            }
        } footer: {
            Footnote(installAvailable ? UpdateInstallPolicy.footnote(automatic: autoSwitch.shown && autoUpdate.wrappedValue,
                                                                     nightly: nightlySwitch.shown && nightly.wrappedValue) : UpdatePolicy.footnote)
        }
    }
}

// MARK: Streaming

private struct StreamingPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings

    var body: some View {
        Form {
            Section {
                Picker("帧率上限", selection: $settings.config.maxFPS) {
                    Text("60 fps").tag(60)
                    Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                Picker("画质", selection: $settings.config.bitrate) {
                    ForEach(QualityPreset.allCases) { Text($0.title).tag($0.rawValue) }
                    if QualityPreset(rawValue: settings.config.bitrate) == nil {
                        Text(QualityPreset.title(forBitrate: settings.config.bitrate)).tag(settings.config.bitrate)
                    }
                }
                Picker("分辨率", selection: $settings.config.captureScale) {
                    Text("视网膜 (Retina)").tag(CGFloat(2))
                    Text("标准").tag(CGFloat(1))
                }
            } footer: {
                Footnote("每台设备会按自身屏幕刷新率请求帧率（不超过此上限）。画质按 60 fps 计算，120 fps 串流码率翻倍。\(QualityPreset.fastLinkNote) 修改后立即生效，当前串流会短暂中断并重新开始。")
            }
            // Away from home (docs/remote-bundle-plan.md §5): its own quality, which a device away
            // sets too; the menu's Quality and Resolution stay the home ones.
            Section {
                Picker("画质", selection: $settings.config.awayBitrate) {
                    ForEach(QualityPreset.allCases) { Text($0.title).tag($0.rawValue) }
                    if QualityPreset(rawValue: settings.config.awayBitrate) == nil {
                        Text(QualityPreset.title(forBitrate: settings.config.awayBitrate)).tag(settings.config.awayBitrate)
                    }
                }
                Picker("分辨率", selection: $settings.config.awayCaptureScale) {
                    Text("视网膜 (Retina)").tag(CGFloat(2))
                    Text("标准").tag(CGFloat(1))
                }
            } header: {
                Text("远程网络（异地连接）")
            } footer: {
                Footnote("当连接的设备均通过 VPN 或互联网远程访问时，使用此画质与分辨率，避免慢速网络下直接以局域网高码率启动。远程设备修改的是这组设置，上方的局域网画质与分辨率保持原值。"
                         + (model.coordinator?.status.snapshot.away == true ? " 当前正在使用此套参数串流。" : ""))
            }
            Section {
                Toggle("优先保证编码速度", isOn: $settings.config.prioritizeSpeed)
            } footer: {
                Footnote("在 Mac 高负载时降低画面延迟，画面细节会略微柔和。")
            }
            // The Mac's sound (docs/audio-plan.md §6), a beta: its switch and its footnote say so. A device's
            // Settings panel turns it on and off too, for every device, and mutes it for that device alone
            // (Q8 as Noah revised it on 2026-10-27).
            Section {
                Toggle("发送音频（测试版）", isOn: $settings.config.sendAudio)
                if settings.config.sendAudio, let problem = model.coordinator?.status.snapshot.audio?.problem {
                    Warning("Sill \(problem)。画面传输不受影响。")
                }
            } footer: {
                Footnote("测试版功能。将所选应用窗口或整个桌面的声音同步传输到 iPad/iPhone，Mac 本机也会继续播放声音。已连接的设备可在其设置面板中开启或关闭“发送音频”，也可仅将本设备静音。Sill 不会录制声音。")
            }
            if let snapshot = model.coordinator?.status.snapshot, snapshot.softwareEncoder {
                Section {
                    Label(snapshot.hardwareEncoderStuck
                          ? "硬件编码器卡住，当前使用软件编码（最高 60 fps、标准分辨率）。重启 Mac 可修复此问题。"
                          : "硬件编码器繁忙或无响应，当前使用软件编码（最高 60 fps、标准分辨率）。恢复空闲后将自动切回硬件编码。",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

// MARK: Virtual Display

private struct VirtualDisplayPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    /// The previews' status in place of the host's (DebugHooks).
    var previewStatus: HostStatusSnapshot?
    @State private var retrying = false

    var body: some View {
        let snapshot = previewStatus ?? model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        Form {
            Section {
                Toggle("使用虚拟显示器串流单窗口", isOn: $settings.config.virtualDisplay)
            } footer: {
                Footnote("串流期间，Sill 会将所选窗口从原屏幕移至为 iPad 或 iPhone 创建的隐藏虚拟显示器。窗口即使被遮挡也能持续刷新，文字会按设备的显示缩放绘制。停止串流或退出 Sill 时，窗口会自动移回原屏幕。")
            }
            Section {
                LabeledContent("状态") {
                    HStack(spacing: 8) {
                        Text(statusText(snapshot))
                            .multilineTextAlignment(.trailing)
                        if canRetry(snapshot) {
                            Button("重试") {
                                retrying = true
                                Task { @MainActor in
                                    // The guard for #380 first: it holds every display Sill makes.
                                    if snapshot.displayMakeHeld {
                                        model.coordinator?.tryDisplaysAgain()
                                    } else {
                                        await model.coordinator?.retryVirtualDisplay()
                                    }
                                    retrying = false
                                }
                            }
                            .disabled(retrying || model.coordinator == nil)
                        }
                    }
                }
                if settings.config.virtualDisplay, let failure = snapshot.lastStageFailure {
                    LabeledContent("最近窗口") {
                        Text("在原屏幕串流：\(failure)").multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                Footnote("使用 macOS 私有接口 (CGVirtualDisplay)。若系统更新导致不可用，Sill 会自动回退为直接在原屏幕捕获窗口。")
            }
            // The Virtual Desktop (phase 2b of docs/virtual-desktop-plan.md as revised 2026-11-18; HostConfig.virtualDesktop, off
            // by default): a desktop of Sill's own after this Mac's screens, its size and rate by default the device's (Noah,
            // 2026-11-18), which the person may choose instead ("allow the user to select resolution"); its status.
            VirtualDesktopSection(on: $settings.config.virtualDesktop, apps: $settings.config.virtualDesktopApps,
                                  size: $settings.config.virtualDesktopSize, hz: $settings.config.virtualDesktopHz, snapshot: snapshot,
                                  accessibility: model.permissions.accessibility,
                                  tryAgain: model.coordinator.map { c in { c.tryDisplaysAgain() } },
                                  known: settings.knownDevices)
            // A Mac with no working screen (PR #200, #61, #298): Sill's own display, on by default (Noah on #61), with a
            // switch of its own (Noah, 2026-11-18: "Anything that it would make sense to add a toggle to you should add a
            // toggle"), apart from "Stream from a virtual display", which is the windows'. A row while the display exists.
            Section {
                Toggle("Make a display when this Mac has no screen", isOn: $settings.config.headlessDisplay)
                if let line = StatusText.sillDisplayLine(snapshot.sillDisplay, showing: snapshot.stream?.onSillDisplay == true) {
                    LabeledContent("Sill’s display") {
                        Text(line).multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("A Mac with no screen")
            } footer: {
                Footnote(StatusText.noScreenFootnote)
            }
        }
    }

    private func statusText(_ s: HostStatusSnapshot) -> String {
        let sr = model.permissions.screenRecording, ax = model.permissions.accessibility
        if s.virtualDisplayAPIMissing, let problem = s.virtualDisplayProblem {
            return "当前 macOS 版本不可用：\(problem)"
        }
        if s.displayMakeHeld { return StatusText.displayGuardHeld }
        if !sr && !ax { return "需要“录屏与系统录音”和“辅助功能”权限" }
        if !ax { return "需要“辅助功能”权限" }
        if !sr { return "需要“录屏与系统录音”权限" }
        if let problem = s.virtualDisplayProblem { return "本次会话已停用：\(problem)" }
        return "可用"
    }

    /// A run-level disable (the system removed the display too often) can be retried; a missing
    /// API or permission cannot. The guard for #380 (DisplayMakeGuard) is lifted by Try Again alone.
    private func canRetry(_ s: HostStatusSnapshot) -> Bool {
        if s.virtualDisplayAPIMissing { return false }
        if s.displayMakeHeld { return true }
        return s.virtualDisplayProblem != nil && model.permissions.allGranted
    }
}

/// Settings › Displays' Virtual Desktop section: the switch, the size and rate the person may choose (This device by
/// default), and what it is doing now (VirtualDesktopWords: every sentence that names it). Resolution's Custom… (part B of
/// 2026-11-25; Noah, 2026-11-24: custom sizes and rates "up to 2x native resolution of device panel and 120Hz"): a width
/// and a height in pixels, Retina or not, a rate of 24 to 120 Hz (none: the device's), refused with one sentence over the
/// largest budget among the devices this Mac knows (VirtualDesktopBudget), each known device's line beside it (as it is,
/// or scaled for it), and what this Mac's encoder carries of the size in use (`encoderNote`). Under the switch, Open apps on
/// the Virtual Desktop (HostConfig.virtualDesktopApps, on by default; Noah, 2026-11-29): disabled while the Virtual Desktop is
/// off, which it needs, its footnote after the section's own.
struct VirtualDesktopSection: View {
    @Binding var on: Bool
    @Binding var apps: Bool
    @Binding var size: String
    @Binding var hz: Int
    let snapshot: HostStatusSnapshot
    let accessibility: Bool
    /// The coordinator's Try Again for the guard for #380; nil without one (the previews).
    let tryAgain: (() -> Void)?
    /// The devices this Mac knows (HostSettings.knownDevices), for Custom…'s ceiling and lines.
    var known: [VirtualDesktopBudget.Device] = []

    /// Custom…'s fields: what is typed, before Use This Size takes it.
    @State private var customOpen: Bool
    @State private var widthText: String
    @State private var heightText: String
    @State private var retina: Bool
    @State private var rateText: String

    /// Custom…'s tag in the Resolution picker.
    static let customTag = "custom"

    /// `draft`: Custom…'s fields as given (the previews: width, height, Retina, rate; "" for one not typed); nil: from the
    /// size in use when it is one typed, else empty.
    init(on: Binding<Bool>, apps: Binding<Bool>, size: Binding<String>, hz: Binding<Int>, snapshot: HostStatusSnapshot,
         accessibility: Bool, tryAgain: (() -> Void)?, known: [VirtualDesktopBudget.Device] = [],
         draft: (width: String, height: String, retina: Bool, hz: String)? = nil) {
        _on = on; _apps = apps; _size = size; _hz = hz
        self.snapshot = snapshot; self.accessibility = accessibility; self.tryAgain = tryAgain; self.known = known
        let typed = Self.isCustom(size.wrappedValue) ? VirtualDesktopBudget.fields(size.wrappedValue) : nil
        _customOpen = State(initialValue: draft != nil || typed != nil)
        _widthText = State(initialValue: draft?.width ?? typed.map { String($0.width) } ?? "")
        _heightText = State(initialValue: draft?.height ?? typed.map { String($0.height) } ?? "")
        _retina = State(initialValue: draft?.retina ?? typed?.retina ?? true)
        _rateText = State(initialValue: draft?.hz ?? (typed != nil && hz.wrappedValue != 0 ? String(hz.wrappedValue) : ""))
    }

    var body: some View {
        Section {
            Toggle(VirtualDesktopWords.macSwitch, isOn: $on)
            Toggle(VirtualDesktopWords.appsMacSwitch, isOn: $apps)
                .disabled(!on)
            Picker("Resolution", selection: resolution) {
                ForEach(VirtualDesktopSize.choiceIDs, id: \.self) { id in
                    Text(Self.sizeTitle(id)).tag(id)
                }
                Text("Custom…").tag(Self.customTag)
            }
            if customOpen {
                customEntry
            } else {
                Picker("Refresh Rate", selection: $hz) {
                    ForEach(Self.rates(including: hz), id: \.self) { hz in
                        Text(VirtualDesktopSize.rateWords(hz)).tag(hz)
                    }
                }
            }
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    Text(statusText).multilineTextAlignment(.trailing)
                    // The guard for #380 holds every display Sill makes: Try Again lifts it.
                    if snapshot.displayMakeHeld {
                        Button("Try Again") { tryAgain?() }
                            .disabled(tryAgain == nil)
                    }
                }
            }
        } header: {
            Text(VirtualDesktopWords.name)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Footnote(VirtualDesktopWords.macFootnote)
                Footnote(VirtualDesktopWords.appsMacFootnote)
                Footnote(VirtualDesktopWords.pickersFootnote)
                if !customOpen, Self.wide(size) { Footnote(VirtualDesktopWords.wideFootnote) }
            }
        }
    }

    /// Resolution's selection: the size in use, or Custom… while its fields show; Custom… fills them from the size in use.
    private var resolution: Binding<String> {
        Binding(get: { customOpen ? Self.customTag : size },
                set: { pick in
                    if pick == Self.customTag {
                        if let f = VirtualDesktopBudget.fields(size) {
                            widthText = String(f.width); heightText = String(f.height); retina = f.retina
                        }
                        rateText = hz == 0 ? "" : String(hz)
                        customOpen = true
                    } else {
                        customOpen = false
                        size = pick
                    }
                })
    }

    /// Custom…'s fields, its one sentence or its lines, and Use This Size.
    @ViewBuilder private var customEntry: some View {
        // Each field's word as its placeholder, inside it: a Form's TextField would put its title in the label column.
        LabeledContent("Size") {
            HStack(spacing: 6) {
                TextField("Width", text: $widthText, prompt: Text("Width")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("×")
                TextField("Height", text: $heightText, prompt: Text("Height")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("pixels")
            }
        }
        Toggle("Retina (half as many points each way)", isOn: $retina)
        LabeledContent("Refresh Rate") {
            HStack(spacing: 6) {
                TextField("Device’s", text: $rateText, prompt: Text("Device’s")).labelsHidden().frame(width: 72).multilineTextAlignment(.trailing)
                Text("Hz")
            }
        }
        let typed = entry
        LabeledContent {
            Button("Use This Size") {
                if case .success(let e) = typed {
                    size = VirtualDesktopSize.id(e.size)
                    hz = e.hz
                }
            }
            .disabled(!typed.ok || inUse)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines(typed).enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).foregroundStyle(typed.ok ? Color.secondary : Color.red)
                }
            }
        }
    }

    /// What is typed, judged: the size and rate, or why not (VirtualDesktopBudget.entry), the ceiling the largest budget
    /// among the devices this Mac knows. A rate left empty is the device's.
    private var entry: Result<(size: VirtualDesktopSize.Size, hz: Int), VirtualDesktopBudget.Refusal> {
        let rate = rateText.trimmingCharacters(in: .whitespaces)
        return VirtualDesktopBudget.entry(width: Int(widthText.trimmingCharacters(in: .whitespaces)),
                                          height: Int(heightText.trimmingCharacters(in: .whitespaces)), retina: retina,
                                          hz: rate.isEmpty ? 0 : Int(rate), ceiling: VirtualDesktopBudget.ceiling(known: known))
    }

    /// The entry is the size and rate in use already.
    private var inUse: Bool {
        if case .success(let e) = entry { return VirtualDesktopSize.id(e.size) == size && e.hz == hz }
        return false
    }

    /// Beside the entry: its one sentence when it is refused (nothing typed yet: what may be typed); else each device this
    /// Mac knows as it gets it, and what this Mac's encoder carries of it once it is in use and Sill has looked.
    private func lines(_ typed: Result<(size: VirtualDesktopSize.Size, hz: Int), VirtualDesktopBudget.Refusal>) -> [String] {
        let ceiling = VirtualDesktopBudget.ceiling(known: known)
        switch typed {
        case .failure(.missing) where widthText.isEmpty && heightText.isEmpty:
            return [VirtualDesktopBudget.upTo(ceiling, known: known)]
        case .failure(let r):
            return [VirtualDesktopBudget.sentence(r, known: known)]
        case .success(let e):
            let w = e.size.widthPt * e.size.scale, h = e.size.heightPt * e.size.scale
            var out = known.isEmpty ? [VirtualDesktopBudget.upTo(ceiling, known: [])]
                                    : known.map { VirtualDesktopBudget.deviceLine(width: w, height: h, hz: e.hz, device: $0, among: known) }
            let key = VirtualDesktopSize.id(e.size) + ":\(e.hz)"
            if snapshot.virtualDesktop.encoderFor == key, let enc = snapshot.virtualDesktop.encoder,
               let note = VirtualDesktopBudget.encoderNote(width: w, height: h, hz: e.hz, encoder: enc) {
                out.append(note)
            }
            return out
        }
    }

    /// A size typed (Custom…'s), not This device, the main display's or one of the list's.
    static func isCustom(_ id: String) -> Bool {
        !VirtualDesktopSize.choiceIDs.contains(id) && VirtualDesktopSize.custom(id) != nil
    }

    /// The Refresh Rate picker's rates: the list's, and a rate typed in Custom… while it is the one in use.
    static func rates(including hz: Int) -> [Int] {
        VirtualDesktopSize.rateChoices.contains(hz) || !VirtualDesktopSize.rateAllowed(hz) ? VirtualDesktopSize.rateChoices
            : VirtualDesktopSize.rateChoices + [hz]
    }

    /// "Match the device", "Same as main display (1512 × 982)", "1920 × 1080 (Retina)".
    private static func sizeTitle(_ id: String) -> String {
        guard id == VirtualDesktopSize.mainChoice, let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()), mode.width > 0,
              let main = VirtualDesktopSize.main(points: CGSize(width: mode.width, height: mode.height),
                                                 scale: max(1, Int((Double(mode.pixelWidth) / Double(mode.width)).rounded())))
        else { return VirtualDesktopSize.words(id) }
        return VirtualDesktopSize.words(id) + " (\(main.widthPt) × \(main.heightPt))"
    }

    /// A chosen size more than 4096 pixels wide (some Macs' encoders take none).
    private static func wide(_ id: String) -> Bool {
        if case .fixed(let s)? = VirtualDesktopSize.choice(id) { return s.widthPt * s.scale > 4096 }
        return false
    }

    /// What it is doing now: shown, made, or why it cannot be made; without Accessibility, that its windows stay where
    /// macOS puts them.
    private var statusText: String {
        let vd = snapshot.virtualDesktop
        if snapshot.displayMakeHeld { return StatusText.displayGuardHeld }
        if let note = vd.note { return note }
        if let d = snapshot.sillDisplay, d.virtualDesktop {
            return VirtualDesktopWords.status(widthPt: d.widthPt, heightPt: d.heightPt, hz: d.hz, device: d.device, shown: vd.shown)
        }
        if !accessibility { return VirtualDesktopWords.withoutAccessibility }
        return VirtualDesktopWords.available
    }
}

private extension Result {
    var ok: Bool { if case .success = self { return true } else { return false } }
}

// MARK: Permissions

private struct PermissionsPane: View {
    let model: AppModel

    var body: some View {
        let permissions = model.permissions
        let network = model.coordinator?.status.snapshot.network
        Form {
            Section {
                PermissionRow(title: "录屏与系统录音", allowed: permissions.screenRecording,
                              // Not "on this network": a device connected over Direct Wireless shares none.
                              explanation: "允许 Sill 捕获你在 iPad 或 iPhone 上选择的 Mac 窗口或桌面画面（以及开启“发送音频”时的系统声音）。所有画面与声音仅实时传输给你的设备，绝不录制或保存。",
                              button: model.settings.askedScreenRecording ? "打开系统设置…" : "授权…") {
                    permissions.requestScreenRecording()
                }
                PermissionRow(title: "辅助功能", allowed: permissions.accessibility,
                              explanation: "允许 iPad 或 iPhone 在此 Mac 上点击、滚动、使用 Apple Pencil 压感绘画以及手写/键盘输入文字，并允许 Sill 移动串流窗口、调整其大小，以及将窗口移出 Virtual Desktop（虚拟桌面）并移回。",
                              button: model.settings.askedAccessibility ? "打开系统设置…" : "授权…") {
                    permissions.requestAccessibility()
                }
            } footer: {
                Footnote("权限绑定于 Sill 应用本身。为运行 SillHost 命令行工具而授予“终端”的权限不会转给 Sill。")
            }
            if permissions.relaunchSuggested, !permissions.screenRecording {
                Section {
                    LabeledContent("重新打开 Sill 后录屏权限即可生效。") {
                        Button(permissions.canRelaunch ? "重新打开 Sill" : "退出 Sill") { permissions.relaunch() }
                    }
                }
            }
            if Self.networkNeedsHelp(network) {
                Section {
                    LabeledContent {
                        Button("打开本地网络设置…") { permissions.openPrivacyPane("Privacy_LocalNetwork") }
                    } label: {
                        Text("本地网络")
                        Text("如果 iPad 或 iPhone 找不到此 Mac，请在“隐私与安全性 › 本地网络”中允许 Sill。")
                    }
                }
            }
            if permissions.allGranted {
                Section {
                    Label("权限已全部就绪！请在 iPad 或 iPhone 上打开 Sill 连接。", systemImage: "checkmark.seal.fill")
                }
            }
        }
    }

    private static func networkNeedsHelp(_ network: HostStatusSnapshot.Network?) -> Bool {
        switch network {
        case .waiting, .failed: return true
        default: return false
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let allowed: Bool
    let explanation: String
    let button: String
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if allowed {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button(button, action: action)
                }
            }
        } label: {
            Text(title)
            Text(explanation)
        }
    }
}
