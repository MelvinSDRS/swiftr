import HerdrKit
import SwiftUI

/// Under the field: the agent's usage, the branch, the keys, and the
/// person's own status line. The agent's settings are in the field, as in the
/// Codex app (`AgentChips`).
struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.codeFamily) private var codeFamily
    let feed: TranscriptFeed
    let status: AgentStatus?
    let size: Double

    var body: some View {
        let facts = feed.facts
        let agent = ChatAgent(feed.agent)
        let showsStatusLine = model.prefs.showsStatusLine(of: agent)
        let lines = showsStatusLine ? statusLines(feed.footer, facts: facts) : nil
        Group {
            if let usage = UsageShown(feed: feed, model: model) {
                // The usage beside the branch; the status line under them.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        UsageStrip(shown: usage, feed: feed, status: status, size: size)
                        Spacer(minLength: 8)
                        trailing(facts)
                    }
                    if let lines { statusLine(lines) }
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    if let lines { statusLine(lines) } else { Spacer(minLength: 0) }
                    trailing(facts)
                }
            }
        }
        .font(.system(size: size * 0.8))
        .padding(.horizontal, 22)
        .padding(.bottom, 9)
        .contextMenu {
            if agent.hasStatusLine {
                Toggle("Show Status Line", isOn: Binding(get: { model.prefs.showsStatusLine(of: agent) },
                                                         set: { model.prefs.setShowsStatusLine($0, of: agent) }))
            }
            if let lines {
                Button("Copy Status Line") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                }
            }
            if agent.hasUsage {
                Toggle("Show Usage", isOn: Binding(get: { model.prefs.usage(of: agent).shown }, set: { shown in
                    var usage = model.prefs.usage(of: agent)
                    usage.shown = shown
                    model.prefs.setUsage(usage, of: agent)
                }))
            }
        }
    }

    // Not selectable: a right click on selectable text opens the text's own
    // menu, without the one below. Copy is in that one.
    private func statusLine(_ lines: [String]) -> some View {
        Text(lines.joined(separator: "\n"))
            .font(CodeFont.font(size * 0.74, family: codeFamily))
            .foregroundStyle(.secondary)
            .lineLimit(4)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .help(feed.isCodex ? "Codex's status line, as it draws it" : feed.isGemini ? "Gemini's footer, as it draws it" : "Your status line, as Claude Code draws it")
    }

    private func trailing(_ facts: SessionFacts) -> some View {
        HStack(spacing: 6) {
            if let branch = facts.gitBranch, !branch.isEmpty, branch != "HEAD" {
                Label(branch, systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help("Git branch")
            }
            KeysButton(agent: feed.agent, name: feed.agentName, size: size)
            QuitButton(feed: feed, size: size)
        }
        .fixedSize()
    }

    /// OpenCode's line under its input says what the chips say; Codex's
    /// says it too, but for what the person added to it.
    private func statusLines(_ footer: ClaudeFooter?, facts: SessionFacts) -> [String]? {
        guard !feed.isOpenCode, let shown = footer?.statusLine else { return nil }
        let lines = feed.isCodex ? CodexScreen.statusExtras(shown, model: facts.model ?? footer?.model) : shown
        return lines.isEmpty ? nil : lines
    }
}

/// The agent's settings in the field, as the Codex app has them: its mode
/// and the context left on the left (`.leading`), its model and effort on
/// the right (`.trailing`). Each is a menu to change it.
struct AgentChips: View {
    let feed: TranscriptFeed
    let status: AgentStatus?
    let size: Double
    let side: HorizontalEdge

    var body: some View {
        let facts = feed.facts
        let footer = feed.footer
        let idle = status.map { $0.state != "working" && $0.state != "blocked" } ?? false
        let left = side == .leading
        HStack(spacing: 1) {
            if feed.isCodex {
                CodexChips(feed: feed, facts: facts, footer: footer, idle: idle, left: left)
            } else if feed.isOpenCode {
                OpenCodeChips(feed: feed, facts: facts, footer: footer, idle: idle, blocked: status?.state == "blocked", left: left)
            } else if feed.isGemini {
                GeminiChips(feed: feed, facts: facts, footer: footer, idle: idle, blocked: status?.state == "blocked", left: left)
            } else if left {
                ModeChip(feed: feed, mode: footer?.mode ?? facts.permissionMode ?? "default", idle: idle, size: size)
                if let used = facts.contextTokens ?? (feed.nothingSent ? 0 : nil) {
                    ContextChip(feed: feed, used: used, model: facts.model ?? footer?.headerModel, idle: idle, size: size)
                }
                if let goal = facts.activeGoal {
                    GoalChip(feed: feed, goal: goal, idle: idle, size: size)
                }
                let running = feed.runningInBackground
                if !running.isEmpty {
                    BackgroundChip(feed: feed, tasks: running, idle: idle, size: size)
                }
            } else {
                // A new session's header names them until an answer does.
                // Each opens Claude's own menu, its card over the chip.
                if let model = facts.model ?? footer?.headerModel {
                    MenuChip(feed: feed, kind: .model, text: ClaudeModel.displayName(model), help: "Model: \(model)", strong: true, idle: idle, size: size)
                }
                if let effort = footer?.effort ?? facts.effort ?? footer?.headerEffort {
                    MenuChip(feed: feed, kind: .effort, text: effort.prefix(1).uppercased() + effort.dropFirst(), help: "Effort", chevron: true, idle: idle, size: size)
                }
            }
        }
        .font(.system(size: size * 0.92))
    }
}

extension TranscriptFeed {
    /// Nothing sent to the model yet: a new conversation, or one just
    /// cleared. Its context is all left; no answer names the model yet.
    var nothingSent: Bool {
        facts.contextTokens == nil && (phase == .empty || phase == .ready)
    }
}

/// A small menu in the field: its words, soft until the pointer is on it.
/// Its items show in a popover on the field's solid surface, not in a
/// Mac menu, which macOS draws as glass.
private struct Chip<Items: View>: View {
    let symbol: String?
    let text: String
    let help: String
    var tint: Color?
    var strong = false
    var chevron = false
    var detail: String?
    @ViewBuilder let items: Items
    @State private var hovering = false
    @State private var shown = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            ChipLabel(symbol: symbol, text: text, tint: tint, strong: strong, chevron: chevron, detail: detail, lit: hovering || shown)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(help)
        .popover(isPresented: $shown, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 0) {
                items
            }
            .buttonStyle(ChipMenuRow())
            .labelStyle(ChipMenuLabel())
            .font(.system(size: 13))
            .padding(5)
            .frame(minWidth: 160, alignment: .leading)
            .fixedSize()
            .popoverSurface()
        }
    }
}

/// A line of a chip's menu: the accent under the pointer, as a Mac menu's;
/// a click closes the menu, then does what it says.
private struct ChipMenuRow: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.dismiss) private var dismiss
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            let lit = hovering && enabled
            Button {
                dismiss()
                configuration.trigger()
            } label: {
                configuration.label
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(lit ? AnyShapeStyle(.white) : enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .background(lit ? Color.accentColor : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }
}

/// A chip menu's icon in a column of its own, so the words line up.
private struct ChipMenuLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .frame(width: 16)
            configuration.title
        }
    }
}

/// Words in a chip's menu, not a choice: softer, wrapped.
private struct ChipMenuNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: 260, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }
}

/// A line between a chip menu's groups.
private struct ChipMenuDivider: View {
    var body: some View {
        Divider().padding(.horizontal, 8).padding(.vertical, 4)
    }
}

/// A chip's words: soft until lit.
private struct ChipLabel: View {
    let symbol: String?
    /// A mark in place of a symbol: Claude's `⏸` or `⏵⏵`.
    var mark: String?
    /// The mark's own color: the mode's, as Claude's footer has it.
    var markTint: Color?
    let text: String
    var tint: Color?
    /// A color for the words as it is, not darkened in light mode: a
    /// mode's own, picked for the theme.
    var textTint: Color?
    /// The model's name reads as the field's text; the rest is softer.
    var strong = false
    /// A chevron after it, as the Codex app's model menu has.
    var chevron = false
    /// Softer words after `text`: the effort after the model.
    var detail: String?
    /// Under the pointer, or its popover open.
    let lit: Bool

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol) }
            if let mark, let markTint {
                Text(mark).foregroundStyle(markTint)
            } else if let mark {
                Text(mark)
            }
            Text(text)
                .lineLimit(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(textTint.map { AnyShapeStyle($0) }
            ?? tint.map { AnyShapeStyle(.readable($0)) }
            ?? (strong || lit ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(lit ? 0.07 : 0), in: .capsule)
        .contentShape(.capsule)
    }
}

/// A chip that opens one of Claude Code's own menus (`/model`, `/effort`),
/// its card in a popover over the chip: the command, a click away.
private struct MenuChip: View {
    @Environment(AppModel.self) private var model
    let feed: TranscriptFeed
    let kind: ClaudeMenuKind
    let text: String
    let help: String
    var strong = false
    var chevron = false
    let idle: Bool
    let size: Double
    @State private var hovering = false

    var body: some View {
        let menus = feed.menus
        let open = menus.inPopover == kind
        Button {
            menus.openInPopover(kind)
        } label: {
            ChipLabel(symbol: nil, text: text, strong: strong, chevron: chevron, lit: hovering || open)
        }
        .buttonStyle(.plain)
        // Not while another of Claude's menus shows: the command would go into it.
        .disabled(!open && (!idle || feed.acting || menus.kind != nil || feed.dialog != nil))
        .fixedSize()
        .onHover { hovering = $0 }
        .help(idle ? "\(help) · \(kind.command)" : "\(help) · change it once \(feed.agentName) is done")
        // Outside `disabled`: the card in it stays live.
        .popover(isPresented: Binding(get: { menus.inPopover == kind }, set: { if !$0 { menus.popoverClosed(kind) } }), arrowEdge: .top) {
            ClaudeMenuCard(feed: feed, kind: kind, size: size, focusedPane: true) {
                menus.leavePopover()
                model.setPaneMode(.terminal, for: feed.address)
            }
            .environment(\.cardInPopover, true)
            // The effort card is a stair and two buttons: narrower.
            .frame(width: size * (kind == .effort ? 26 : 32))
            .popoverSurface()
        }
        // The pane shows its terminal: Claude's menu is there to see.
        .onChange(of: feed.paneShowsMessages) { _, shown in
            if !shown, menus.inPopover == kind { menus.leavePopover() }
        }
    }
}

/// Runs a slash command in Claude, as if typed.
@MainActor private func run(_ feed: TranscriptFeed, _ command: String) {
    Task { try? await feed.send(command) }
}

/// Claude's permission mode, named and marked as Claude's footer has it
/// (`⏸` stops to ask, `⏵⏵` goes ahead), the mark in the mode's color; a
/// click opens `ModeCard`. Bypass Permissions is red, words and all.
private struct ModeChip: View {
    @Environment(\.colorScheme) private var scheme
    let feed: TranscriptFeed
    let mode: String
    let idle: Bool
    let size: Double
    @State private var hovering = false
    @State private var shown = false

    struct Mode: Identifiable {
        let id: String
        let name: String
        /// Claude Code's mark for it under its input box.
        let mark: String
        /// What it lets Claude do.
        let about: String
        /// Claude asks nothing: red.
        var danger = false
    }

    static let stops = "⏸\u{FE0E}"
    static let goes = "⏵\u{FE0E}⏵\u{FE0E}"

    /// The modes Claude's mode key goes through, in its order.
    static let modes: [Mode] = [
        Mode(id: "default", name: "Manual", mark: stops, about: "Asks before each edit and command"),
        Mode(id: "acceptEdits", name: "Accept edits", mark: goes, about: "Edits files freely; asks before commands"),
        Mode(id: "plan", name: "Plan", mark: stops, about: "Plans without changing anything"),
        Mode(id: "auto", name: "Auto", mark: goes, about: "Goes ahead; a check stops risky steps"),
    ]

    /// In the key's round only for a Claude started with a flag for it.
    static let bypass = Mode(id: "bypassPermissions", name: "Bypass permissions", mark: goes, about: "Asks nothing", danger: true)
    /// Only from Claude's settings or flags.
    static let dontAsk = Mode(id: "dontAsk", name: "Don't ask", mark: goes, about: "Runs only what your rules allow")

    static func info(_ mode: String) -> Mode {
        (modes + [bypass, dontAsk]).first { $0.id == mode } ?? Mode(id: mode, name: mode, mark: stops, about: "")
    }

    var body: some View {
        let m = Self.info(mode)
        Button {
            shown.toggle()
        } label: {
            let tint = ClaudeLook.mode(m.id, dark: scheme == .dark)
            ChipLabel(symbol: nil, mark: m.mark, markTint: tint, text: m.name,
                      textTint: m.danger ? tint : nil, lit: hovering || shown)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(m.about.isEmpty ? "Mode" : "\(m.name): \(m.about)")
        .popover(isPresented: $shown, arrowEdge: .top) {
            ModeCard(feed: feed, mode: mode, idle: idle, size: size)
                .popoverSurface()
        }
    }
}

/// Claude's modes, each with Claude's mark for it in the color its footer
/// gives it, and its digit as a small key at the end of its row; the one
/// in use is washed in that color. ↑ ↓ point at a row as the pointer does,
/// and one line under them says what the mode pointed at (else the one in
/// use) lets Claude do. A click, Return or a row's digit presses Claude's
/// mode key until Claude gets there, then the card closes. When the
/// person's keybindings give Shift-Tab another job, no key switches the
/// mode: Plan still goes by `/plan`, and the card offers a key of its own
/// for the rest. Bypass Permissions sits apart, in red:
/// Claude restarts into it (↻) unless it was started with a flag that puts
/// it in the key's round.
private struct ModeCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let feed: TranscriptFeed
    let mode: String
    let idle: Bool
    let size: Double
    @Namespace private var mark
    /// The mode a click asked for, while Claude gets there.
    @State private var asked: String?
    /// The row under the pointer, or the one ↑ ↓ moved to: its line shows
    /// under the rows, and Return takes it.
    @State private var hovered: String?
    @FocusState private var focused: Bool

    /// The key's modes, then Bypass Permissions; Don't Ask only while Claude is in it.
    private var rows: [ModeChip.Mode] {
        ModeChip.modes + [ModeChip.bypass] + (mode == ModeChip.dontAsk.id ? [ModeChip.dontAsk] : [])
    }

    var body: some View {
        let key = feed.modeKey
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("Mode")
                    .font(.system(size: size, weight: .semibold))
                Spacer(minLength: 8)
                if let key {
                    KeyChip(key: Self.keyLabel(key), size: size)
                        .help("\(Self.keyLabel(key)) switches the mode in Claude's terminal too")
                        // Its right edge on the rows' keys.
                        .padding(.trailing, size * 0.6)
                }
            }
            VStack(spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, m in
                    if m.id == ModeChip.bypass.id {
                        Divider()
                            .opacity(0.6)
                            .padding(.vertical, 4)
                    }
                    row(m, number: i + 1, key: key)
                }
            }
            .contentShape(.rect)
            .onHover { if !$0 { hovered = nil } }
            .animation(.snappy(duration: 0.22), value: mode)
            let shown = rows.first { $0.id == hovered } ?? ModeChip.info(mode)
            Text(about(shown, key: key))
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, size * 0.6)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.15), value: shown.id)
            if key == nil {
                keySetup
                    .transition(.opacity)
            }
            ActionProblem(feed: feed, size: size)
        }
        .animation(.snappy(duration: 0.22), value: key == nil)
        .padding(16)
        .frame(width: size * 24)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            switch press.key {
            case .upArrow:
                step(-1, key: key)
                return .handled
            case .downArrow:
                step(1, key: key)
                return .handled
            // Return, or the keypad's Enter.
            case .return, KeyEquivalent("\u{3}"):
                enter(key: key)
                return .handled
            default:
                break
            }
            guard let n = Int(press.characters), rows.indices.contains(n - 1) else { return .ignored }
            if can(rows[n - 1], key: key) { choose(rows[n - 1], key: key) }
            return .handled
        }
        .onAppear { focused = true }
        .onDisappear { model.requestFocus() }
        // Claude got there: the card has done its job.
        .onChange(of: mode) { _, now in
            guard now == asked else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(280))
                dismiss()
            }
        }
    }

    /// Bypass Permissions is in the mode key's round: Claude was started with a flag for it.
    private func bypassByKey(_ key: String?) -> Bool {
        key != nil && feed.bypassInCycle
    }

    /// Claude can restart into Bypass Permissions now: its turn is over,
    /// nothing of it runs in the background, and its conversation is known.
    private var canRestart: Bool {
        idle && feed.runningInBackground.isEmpty && (feed.session != nil || feed.nothingSent)
    }

    /// Within reach here, a switch under way or not.
    private func reachable(_ m: ModeChip.Mode, key: String?) -> Bool {
        switch m.id {
        case ModeChip.bypass.id: bypassByKey(key) || canRestart
        case "plan": key != nil || idle
        default: key != nil
        }
    }

    private func can(_ m: ModeChip.Mode, key: String?) -> Bool {
        m.id != mode && !feed.acting && asked == nil && reachable(m, key: key)
    }

    /// Claude restarts to get to `m`.
    private func restarts(_ m: ModeChip.Mode, key: String?) -> Bool {
        m.id == ModeChip.bypass.id && m.id != mode && !bypassByKey(key)
    }

    private func about(_ m: ModeChip.Mode, key: String?) -> String {
        restarts(m, key: key) ? m.about + " · Claude restarts for it" : m.about
    }

    private func help(_ m: ModeChip.Mode, key: String?) -> String {
        guard restarts(m, key: key) else { return "\(m.name): \(m.about)" }
        if !idle { return "Claude restarts for this: once it's done" }
        if !feed.runningInBackground.isEmpty { return "Claude restarts for this, which would stop its background jobs" }
        return "Quits Claude and resumes this conversation with \(ClaudeModes.bypassFlag), with the same model and effort"
    }

    /// ↑ ↓: the row above or below the one pointed at (else the one in
    /// use), past those out of reach; no further than the ends.
    private func step(_ by: Int, key: String?) {
        let open = rows.filter { $0.id == mode || reachable($0, key: key) }
        guard let from = open.firstIndex(where: { $0.id == hovered }) ?? open.firstIndex(where: { $0.id == mode }) else { return }
        hovered = open[min(max(from + by, 0), open.count - 1)].id
    }

    /// Return: the row pointed at; the one in use closes the card, as a
    /// menu closes on the item already ticked.
    private func enter(key: String?) {
        let m = rows.first { $0.id == hovered } ?? ModeChip.info(mode)
        if m.id == mode {
            dismiss()
        } else if can(m, key: key) {
            choose(m, key: key)
        }
    }

    private func row(_ m: ModeChip.Mode, number: Int, key: String?) -> some View {
        let here = m.id == mode
        let pointed = hovered == m.id
        let tint = ClaudeLook.mode(m.id, dark: scheme == .dark)
        return Button {
            choose(m, key: key)
        } label: {
            HStack(spacing: size * 0.6) {
                Text(m.mark)
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(tint)
                    .frame(width: size * 1.3)
                Text(m.name)
                    .font(.system(size: size * 0.95, weight: here ? .medium : .regular))
                    .foregroundStyle(m.danger ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if asked == m.id {
                    ProgressView()
                        .controlSize(.small)
                } else if here {
                    Image(systemName: "checkmark")
                        .font(.system(size: size * 0.8, weight: .semibold))
                        .foregroundStyle(tint)
                } else if restarts(m, key: key) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: size * 0.75, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                RowKey(number: number, lit: pointed && !here, size: size)
            }
        }
        .buttonStyle(ModeRowStyle(marked: here, pointed: pointed, tint: tint, mark: mark, size: size))
        .disabled(!can(m, key: key) && !here)
        // Out of reach; not merely while a switch is under way.
        .opacity(here || reachable(m, key: key) ? 1 : 0.4)
        // Cleared only when the pointer leaves the rows, so the line under
        // them doesn't flick back between two rows.
        .onHover { if $0 { hovered = m.id } }
        .help(help(m, key: key))
        .accessibilityLabel(m.name)
        .accessibilityHint(about(m, key: key))
        .accessibilityAddTraits(here ? .isSelected : [])
    }

    private func choose(_ m: ModeChip.Mode, key: String?) {
        guard can(m, key: key) else { return }
        asked = m.id
        Task {
            if m.id == ModeChip.bypass.id, !bypassByKey(key) {
                // Claude starts again in it: what comes next shows in the conversation.
                do {
                    try await feed.restartInBypass()
                    dismiss()
                } catch {
                    asked = nil
                }
                return
            }
            if let key {
                try? await feed.setMode(m.id, key: key)
            } else {
                try? await feed.send("/plan")
            }
            // Not there: what went wrong shows in the card.
            if mode != m.id {
                try? await Task.sleep(for: .seconds(2))
                if asked == m.id, mode != m.id { asked = nil }
            }
        }
    }

    /// No key switches the mode: why, and a key of its own for it.
    private var keySetup: some View {
        let job = feed.shiftTabJob.map { job -> String in
            if job.isEmpty { return "Your keybindings turn Shift-Tab off" }
            if job.hasPrefix("command:") { return "Shift-Tab runs /\(job.dropFirst(8))" }
            return "Shift-Tab does \(job)"
        } ?? "No key switches Claude's mode"
        let add = feed.modeKeyToAdd.map(Self.keyLabel)
        return HStack(alignment: .center, spacing: 10) {
            Text(job)
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let add, let raw = feed.modeKeyToAdd {
                Button("Add \(add)") { Task { await feed.addModeKey() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(feed.acting)
                    .help("No key switches Claude's mode: this adds \"\(raw)\": \"chat:cycleMode\" to Claude Code's keybindings.json. Shift-Tab keeps its job.")
            }
        }
        .padding(.horizontal, size * 0.8)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: size * 0.8, style: .continuous))
    }

    /// A row of the card, drawn as `PickListRow` draws the menu cards'
    /// rows: the mode in use washed in its color, under the sliding mark;
    /// the one pointed at (pointer or ↑ ↓) a faint fill. A button, so a
    /// click from anywhere takes it.
    private struct ModeRowStyle: ButtonStyle {
        let marked: Bool
        let pointed: Bool
        let tint: Color
        let mark: Namespace.ID
        let size: Double

        func makeBody(configuration: Configuration) -> some View {
            Row(configuration: configuration, marked: marked, pointed: pointed, tint: tint, mark: mark, size: size)
        }

        private struct Row: View {
            let configuration: Configuration
            let marked: Bool
            let pointed: Bool
            let tint: Color
            let mark: Namespace.ID
            let size: Double
            @Environment(\.isEnabled) private var enabled

            var body: some View {
                let shape = RoundedRectangle(cornerRadius: size * 0.7, style: .continuous)
                configuration.label
                    .padding(.horizontal, size * 0.6)
                    .padding(.vertical, size * 0.45)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        if marked {
                            shape.fill(tint.opacity(0.14))
                                .overlay { shape.strokeBorder(tint.opacity(0.3), lineWidth: 0.5) }
                                .matchedGeometryEffect(id: "mode", in: mark)
                        } else if enabled, pointed || configuration.isPressed {
                            shape.fill(Color.primary.opacity(configuration.isPressed ? 0.08 : 0.045))
                        }
                    }
                    .contentShape(shape)
            }
        }
    }

    /// A row's digit as a small key, quiet beside the mode's name; a little
    /// brighter on the row pointed at, which the key or Return would take.
    private struct RowKey: View {
        let number: Int
        let lit: Bool
        let size: Double

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            Text("\(number)")
                .font(.system(size: size * 0.64, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.primary.opacity(lit ? 0.6 : 0.38))
                .frame(width: size * 1.2, height: size * 1.2)
                .background(Color.primary.opacity(lit ? 0.07 : 0.035), in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(lit ? 0.2 : 0.13), lineWidth: 0.5) }
                .accessibilityHidden(true)
        }
    }

    /// `ctrl+x m` → `⌃X M`.
    static func keyLabel(_ key: String) -> String {
        key.split(separator: " ").map { stroke in
            var parts = stroke.split(separator: "+").map(String.init)
            let last = parts.removeLast()
            let mods = parts.map { m in
                switch m {
                case "ctrl", "control": "⌃"
                case "shift": "⇧"
                case "meta", "alt", "option": "⌥"
                case "cmd", "command": "⌘"
                default: m
                }
            }
            let name = switch last {
            case "tab": "⇥"
            case "enter", "return": "↩"
            case "escape", "esc": "esc"
            default: last.uppercased()
            }
            return mods.joined() + name
        }
        .joined(separator: " ")
    }
}

struct ContextChip: View {
    let feed: TranscriptFeed
    let used: Int
    let model: String?
    let idle: Bool
    let size: Double

    var body: some View {
        let window = ClaudeModel.contextWindow(model, used: used)
        let left = max(0, 1 - Double(used) / Double(window))
        let percent = Int((left * 100).rounded())
        let tint: Color? = left < 0.1 ? .red : left < 0.2 ? .orange : nil
        Chip(symbol: "circle.lefthalf.filled", text: "\(percent)% left", help: used == 0 ? Self.nothingSent : "Context: \(Self.tokens(used)) of \(Self.tokens(window)) tokens used", tint: tint) {
            Button("Compact Now") { run(feed, "/compact") }
                .disabled(!idle)
            Button("Show Context Use") { run(feed, "/context") }
                .disabled(!idle)
        }
    }

    static let nothingSent = "Context: nothing sent yet"

    /// OpenCode's and Gemini's context left and its words, from what the
    /// last reply used of the model's window; all of it while nothing was sent.
    static func left(_ facts: SessionFacts, feed: TranscriptFeed) -> (Double, String)? {
        if let used = facts.contextTokens, let window = facts.contextWindow, window > 0 {
            return (max(0, 1 - Double(used) / Double(window)), "Context: \(tokens(used)) of \(tokens(window)) tokens used")
        }
        return feed.nothingSent ? (1, nothingSent) : nil
    }

    /// 1.2k, 262k, 2.5M.
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return "\(Int((Double(n) / 1000).rounded()))k" }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }
}

/// The goal Claude works toward (`/goal`): what it is, what the last check
/// said, and a way to clear it.
private struct GoalChip: View {
    let feed: TranscriptFeed
    let goal: GoalStatus
    let idle: Bool
    let size: Double
    @State private var shown = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "target")
                Text("Goal")
            }
            .foregroundStyle(.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Goal: \(goal.condition)")
        .popover(isPresented: $shown, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Goal", systemImage: "target")
                    .font(.system(size: size * 0.95, weight: .semibold))
                Text(goal.condition)
                    .font(.system(size: size * 0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if goal.state == .notMet, let reason = goal.reason {
                    Divider()
                    Text("Last check: not met yet")
                        .font(.system(size: size * 0.8, weight: .medium))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        MarkdownView(reason, size: size * 0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Claude Code checks it each time Claude would stop, and sends Claude back to work until it is met.")
                        .font(.system(size: size * 0.8))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if !idle {
                        Text("Stop Claude first.")
                            .font(.system(size: size * 0.8))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Goal") {
                        shown = false
                        run(feed, "/goal clear")
                    }
                    .disabled(!idle || feed.acting)
                }
            }
            .padding(14)
            .frame(width: 380)
            .popoverSurface()
        }
    }
}

// MARK: - Codex

/// Codex's settings: Plan mode, permissions, model and effort, context
/// left. Each opens Codex's own menu for it.
private struct CodexChips: View {
    let feed: TranscriptFeed
    let facts: SessionFacts
    /// Its status line: the model and effort in a new chat.
    let footer: ClaudeFooter?
    let idle: Bool
    /// The chips of the field's left side, else its right side's.
    let left: Bool

    var body: some View {
        if left {
            leading
        } else if let model = facts.model ?? footer?.model {
            let effort = facts.model != nil ? facts.effort : footer?.effort
            Chip(symbol: nil, text: model, help: "Model and reasoning effort", strong: true, chevron: true, detail: effort.map { $0.prefix(1).uppercased() + $0.dropFirst() }) {
                Button("Choose…") { run(feed, "/model") }
                    .disabled(!idle)
            }
        }
    }

    @ViewBuilder private var leading: some View {
        if facts.collaborationMode == "plan" {
            Chip(symbol: "list.bullet.clipboard", text: "Plan", help: "Plan mode: Codex plans before it changes anything", tint: .purple) {
                ChipMenuNote("Codex leaves Plan mode when you accept its plan.")
            }
        }
        if let p = Self.permissions(facts) {
            Chip(symbol: p.symbol, text: p.name, help: "Permissions: \(p.detail)", tint: p.tint) {
                Button("Choose…") { run(feed, "/permissions") }
                    .disabled(!idle)
                ChipMenuDivider()
                ChipMenuNote(p.detail)
            }
        }
        if let (left, help) = context {
            let percent = Int((left * 100).rounded())
            Chip(symbol: "circle.lefthalf.filled", text: "\(percent)% left", help: help,
                 tint: left < 0.1 ? .red : left < 0.2 ? .orange : nil) {
                Button("Compact Now") { run(feed, "/compact") }
                    .disabled(!idle)
            }
        }
    }

    /// The context left and its words; all of it in a new chat.
    private var context: (Double, String)? {
        if let used = facts.contextTokens, let window = facts.contextWindow {
            return (Self.contextLeft(used: used, window: window), "Context: \(ContextChip.tokens(used)) of \(ContextChip.tokens(window)) tokens used")
        }
        return feed.nothingSent ? (1, ContextChip.nothingSent) : nil
    }

    /// As Codex counts it: its own instructions, about 12,000 tokens, left
    /// out of what is used and of the room there is.
    static func contextLeft(used: Int, window: Int) -> Double {
        let baseline = 12_000
        let room = max(1, window - baseline)
        return max(0, min(1, 1 - Double(max(0, used - baseline)) / Double(room)))
    }

    /// The permissions preset the sandbox and approval settings make, as
    /// Codex's `/permissions` names and describes it.
    static func permissions(_ f: SessionFacts) -> (name: String, symbol: String, detail: String, tint: Color?)? {
        switch f.sandbox {
        case "read-only":
            return ("Read Only", "lock", "Read workspace files, with approval required for edits or internet access", nil)
        case "danger-full-access":
            return ("Full Access", "exclamationmark.shield", "Codex can edit files outside this workspace and access the internet without approval", .orange)
        case "workspace-write":
            if f.reviewer == "auto_review" {
                return ("Approve for me", "checkmark.shield", "Only ask for actions detected as potentially unsafe", nil)
            }
            if f.permissionMode == "never" {
                return ("Custom", "folder", "Read and edit workspace files and run commands, never asking", nil)
            }
            return ("Ask for approval", "hand.raised", "Read and edit workspace files and run commands, with approval required for internet access or edits outside the workspace", nil)
        default:
            return nil
        }
    }
}

// MARK: - OpenCode

/// OpenCode's agent (Build, Plan…), model and variant, context left. Each
/// opens OpenCode's own picker for it; the agent chip also switches to the
/// next agent, as Shift-Tab does.
private struct OpenCodeChips: View {
    let feed: TranscriptFeed
    let facts: SessionFacts
    let footer: ClaudeFooter?
    let idle: Bool
    let blocked: Bool
    /// The chips of the field's left side, else its right side's.
    let left: Bool

    /// The model in use: as the screen names it, without its provider's
    /// name (`Flint 40B Free OpenCode`), else as the last reply names it.
    private var shownModel: String? {
        if let shown = footer?.model, !shown.isEmpty {
            if let provider = facts.providerName, shown.hasSuffix(" " + provider) { return String(shown.dropLast(provider.count + 1)) }
            return shown
        }
        return facts.modelName ?? facts.model
    }

    var body: some View {
        if left {
            leading
        } else if let model = shownModel {
            // Its screen shows no variant for the default one.
            let variant = footer != nil ? footer?.effort : facts.effort
            Chip(symbol: nil, text: model, help: "Model and variant", strong: true, chevron: true, detail: variant) {
                Button("Choose Model…") { run(feed, "/models") }
                    .disabled(!idle)
                Button("Choose Variant…") { run(feed, "/variants") }
                    .disabled(!idle)
            }
        }
    }

    @ViewBuilder private var leading: some View {
        if let agent = footer?.mode ?? facts.agent, !agent.isEmpty {
            let name = agent.prefix(1).uppercased() + agent.dropFirst()
            Chip(symbol: agent == "plan" ? "list.bullet.clipboard" : agent == "build" ? "hammer" : "person.crop.circle", text: name,
                 help: "OpenCode's agent", tint: agent == "plan" ? .purple : nil) {
                Button("Next Agent (⇧⇥)") { Task { try? await feed.nextAgent() } }
                    .disabled(blocked)
                Button("Choose…") { run(feed, "/agents") }
                    .disabled(!idle)
                ChipMenuDivider()
                ChipMenuNote(Self.about(agent))
            }
        }
        if let (left, help) = ContextChip.left(facts, feed: feed) {
            let percent = Int((left * 100).rounded())
            Chip(symbol: "circle.lefthalf.filled", text: "\(percent)% left", help: help,
                 tint: left < 0.1 ? .red : left < 0.2 ? .orange : nil) {
                Button("Compact Now") { run(feed, "/compact") }
                    .disabled(!idle)
            }
        }
    }

    static func about(_ agent: String) -> String {
        switch agent {
        case "build": "Build: uses every tool, as allowed"
        case "plan": "Plan: reads and plans, changes nothing"
        default: "One of your agents"
        }
    }
}

// MARK: - Gemini

/// Gemini's approval mode (Manual, Auto-Accept Edits, Plan, YOLO), its
/// model and the context left, each a menu.
private struct GeminiChips: View {
    let feed: TranscriptFeed
    let facts: SessionFacts
    let footer: ClaudeFooter?
    let idle: Bool
    let blocked: Bool
    /// The chips of the field's left side, else its right side's.
    let left: Bool

    /// Shift-Tab goes round the first three, in this order; ⌃Y turns YOLO on and off.
    static let modes: [(id: String, name: String, symbol: String, about: String)] = [
        ("default", "Manual", "hand.raised", "Asks before it edits a file or runs a command"),
        ("acceptEdits", "Auto-Accept Edits", "pencil.and.list.clipboard", "Edits files without asking"),
        ("plan", "Plan", "list.bullet.clipboard", "Reads and plans, changes nothing"),
        ("bypassPermissions", "YOLO", "exclamationmark.shield", "Runs every tool without asking"),
    ]

    var body: some View {
        if left {
            leading
        } else if let model = footer?.model ?? facts.model {
            // `Auto`: Gemini picks the model for each request; the last one used tells which.
            let used = facts.model.flatMap { $0 == model ? nil : $0 }
            Chip(symbol: nil, text: model, help: used.map { "Model: \(model), last \($0)" } ?? "Model: \(model)", strong: true, chevron: true) {
                Button("Choose…") { run(feed, "/model") }
                    .disabled(!idle)
                Button("Usage by Model") { run(feed, "/stats model") }
                    .disabled(!idle)
                if let used {
                    ChipMenuDivider()
                    ChipMenuNote("Last reply: \(used)")
                }
            }
        }
    }

    @ViewBuilder private var leading: some View {
        let mode = footer?.mode ?? "default"
        let shown = Self.modes.first { $0.id == mode } ?? Self.modes[0]
        Chip(symbol: shown.symbol, text: shown.name, help: "Approval mode: \(shown.about)", tint: mode == "default" ? nil : mode == "plan" ? .purple : .orange) {
            ForEach(Self.modes, id: \.id) { m in
                Button {
                    Task { try? await feed.setMode(m.id, key: "shift+tab") }
                } label: {
                    Label(m.name, systemImage: m.id == mode ? "checkmark" : m.symbol)
                }
                .disabled(feed.acting || blocked)
            }
            ChipMenuDivider()
            ChipMenuNote(shown.about)
        }
        if let (left, help) = ContextChip.left(facts, feed: feed) {
            let percent = Int((left * 100).rounded())
            Chip(symbol: "circle.lefthalf.filled", text: "\(percent)% left", help: help,
                 tint: left < 0.1 ? .red : left < 0.2 ? .orange : nil) {
                Button("Compress Now") { run(feed, "/compress") }
                    .disabled(!idle)
                Button("Session Stats") { run(feed, "/stats") }
                    .disabled(!idle)
            }
        }
    }
}

// MARK: - To-dos

/// Claude's to-do list over the field: what it does now and how far it is,
/// the whole list on click.
struct TodoStrip: View {
    let todos: [TodoItem]
    let size: Double
    /// ⌃T in the field opens and closes it too.
    @Binding var open: Bool

    var body: some View {
        let done = todos.filter { $0.status == .completed }.count
        let current = todos.first { $0.status == .inProgress }
        VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    ProgressRing(fraction: Double(done) / Double(max(todos.count, 1)), size: size)
                    Text(current.map { $0.active ?? $0.text } ?? (done == todos.count ? "All done" : "\(todos.count - done) to do"))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text("\(done) of \(todos.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up")
                        .font(.system(size: size * 0.7, weight: .semibold))
                        .rotationEffect(.degrees(open ? 180 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the to-do list (⌃T)" : "Show the to-do list (⌃T)")
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(todos) { todo in
                            Label {
                                Text(todo.text)
                                    .strikethrough(todo.status == .completed)
                                    .foregroundStyle(todo.status == .completed ? .secondary : .primary)
                                    .fontWeight(todo.status == .inProgress ? .medium : .regular)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: todo.status == .completed ? "checkmark.circle.fill" : todo.status == .inProgress ? "circle.dotted.circle" : "circle")
                                    .foregroundStyle(todo.status == .completed ? Color.green : todo.status == .inProgress ? Color.accentColor : Color.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: size * 0.88))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .paneGlass(.regular, in: .rect(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

private struct ProgressRing: View {
    let fraction: Double
    let size: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size * 0.95, height: size * 0.95)
        .animation(.smooth(duration: 0.3), value: fraction)
    }
}

/// What runs in the background, as Claude Code's `/tasks` lists it. Its
/// mark says what runs: the agent's own while sub-agents do (they are more
/// of it: Claude's spark, in its orange), a terminal for commands alone.
/// A click lists each sub-agent and command.
private struct BackgroundChip: View {
    let feed: TranscriptFeed
    let tasks: [BackgroundJob]
    let idle: Bool
    let size: Double
    @State private var shown = false
    @State private var hovering = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            HStack(spacing: 5) {
                mark
                Text("\(tasks.count) in background")
                    .fontWeight(.medium)
                    .lineLimit(1)
                Image(systemName: shown ? "chevron.down" : "chevron.up")
                    .font(.system(size: size * 0.6, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(hovering || shown ? 0.1 : 0.06), in: .capsule)
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.leading, 3)
        .onHover { hovering = $0 }
        .help("In the background: \(BackgroundList.counts(tasks)). Click to see them.")
        .accessibilityLabel("\(tasks.count) in background: \(BackgroundList.counts(tasks))")
        .popover(isPresented: $shown, arrowEdge: .top) {
            BackgroundList(feed: feed, tasks: tasks, idle: idle, size: size) { shown = false }
                .popoverSurface()
        }
    }

    /// Sub-agents among them: the agent's own mark, as the sidebar shows
    /// it. Commands alone: a terminal, as their rows in the chat have.
    @ViewBuilder private var mark: some View {
        if tasks.contains(where: { $0.kind == .agent }) {
            ProgramIcon(key: programKey, size: size * 0.92)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private var programKey: String {
        switch feed.agent {
        case .claude: "claude"
        case .codex: "codex"
        case .opencode: "opencode"
        case .gemini: "gemini"
        }
    }
}

/// The chip's popover: each sub-agent and command, how long it has run, a
/// click to see where it started; Claude Code's task list, and a way to
/// stop the sub-agents.
private struct BackgroundList: View {
    @Environment(\.codeFamily) private var codeFamily
    let feed: TranscriptFeed
    let tasks: [BackgroundJob]
    let idle: Bool
    let size: Double
    let close: () -> Void
    @State private var hovered: String?
    @State private var confirming = false

    /// "2 sub-agents, 1 command".
    static func counts(_ tasks: [BackgroundJob]) -> String {
        let agents = tasks.filter { $0.kind == .agent }.count
        let commands = tasks.count - agents
        return [agents == 0 ? nil : agents == 1 ? "1 sub-agent" : "\(agents) sub-agents",
                commands == 0 ? nil : commands == 1 ? "1 command" : "\(commands) commands"]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        let subAgents = tasks.filter { $0.kind == .agent }
        let commands = tasks.filter { $0.kind != .agent }
        let both = !subAgents.isEmpty && !commands.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
            ScrollView {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 2) {
                        section(both ? "Sub-agents" : nil, subAgents, now: context.date)
                        section(both ? "Commands" : nil, commands, now: context.date)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: size * 26)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
        }
        .frame(width: size * 28)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 7) {
                Text("Background Tasks")
                    .font(.system(size: size * 1.02, weight: .semibold))
                Text("\(tasks.count)")
                    .font(.system(size: size * 0.75, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.15), in: .capsule)
            }
            Text("\(feed.agentName) goes on while these run. Click one to see where it started.")
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func section(_ title: String?, _ list: [BackgroundJob], now: Date) -> some View {
        if !list.isEmpty {
            if let title {
                Text(title)
                    .font(.system(size: size * 0.75, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
            }
            ForEach(list) { task in
                Button {
                    NotificationCenter.default.post(name: .swiftrReveal, object: feed.address, userInfo: ["call": task.id])
                    close()
                } label: {
                    row(task, now: now)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? task.id : hovered == task.id ? nil : hovered }
                .help("Show where \(feed.agentName) started it")
            }
        }
    }

    private func row(_ task: BackgroundJob, now: Date) -> some View {
        let agent = task.kind == .agent
        let tint: Color = agent ? .purple : .blue
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: agent ? "person.2.fill" : "apple.terminal.fill")
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(.readable(tint))
                .frame(width: size * 2, height: size * 2)
                .background(tint.opacity(0.15), in: .rect(cornerRadius: size * 0.5))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(task.title)
                        .font(.system(size: size * 0.92, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    if let started = task.started {
                        Text(TurnHeader.duration(Int(max(0, now.timeIntervalSince1970 - started) * 1000)))
                            .font(.system(size: size * 0.78).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                // The sub-agent's type: Explore, general-purpose…
                if agent, let type = task.detail, type != task.title {
                    Text(type)
                        .font(.system(size: size * 0.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !agent, let command = task.detail, command != task.title {
                    Text(command)
                        .font(CodeFont.font(size * 0.76, family: codeFamily))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 6))
                }
            }
            Image(systemName: "chevron.right")
                .font(.system(size: size * 0.65, weight: .semibold))
                .foregroundStyle(.tertiary)
                .opacity(hovered == task.id ? 1 : 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .background(hovered == task.id ? Color.primary.opacity(0.07) : .clear, in: .rect(cornerRadius: 9))
        .contentShape(.rect)
    }

    /// Sub-agents among them: Claude Code stops those at ⌃X ⌃K.
    private var agents: Int {
        feed.agent == .claude ? tasks.filter { $0.kind == .agent }.count : 0
    }

    @ViewBuilder private var footer: some View {
        if confirming {
            // Asked twice, as Claude Code asks for ⌃X ⌃K twice.
            VStack(alignment: .leading, spacing: 9) {
                Label {
                    Text(agents == 1 ? "Stop the sub-agent?" : "Stop \(agents) sub-agents?")
                        .font(.system(size: size * 0.9, weight: .semibold))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.readable(.orange))
                }
                Text(agents == 1 ? "What it found so far is lost. Commands keep running." : "What they found so far is lost. Commands keep running.")
                    .font(.system(size: size * 0.8))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel") { confirming = false }
                    Button {
                        Task { try? await feed.stopBackgroundAgents() }
                        close()
                    } label: {
                        Text(agents == 1 ? "Stop Sub-agent" : "Stop \(agents) Sub-agents")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        } else {
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 8) {
                    if agents > 0 {
                        Button {
                            confirming = true
                        } label: {
                            Label(agents == 1 ? "Stop Sub-agent…" : "Stop Sub-agents…", systemImage: "stop.circle")
                        }
                        .fixedSize()
                        .help("Claude Code's ⌃X ⌃K, twice: its sub-agents in the background stop")
                    }
                    Spacer(minLength: 8)
                    Button {
                        Task { try? await feed.send("/tasks") }
                        close()
                    } label: {
                        Label("Task List", systemImage: "list.bullet.rectangle")
                    }
                    .fixedSize()
                    .disabled(!idle)
                    .help(idle ? "Runs /tasks: Claude Code's list shows each task's output and can stop it" : "Opens once \(feed.agentName) is done")
                }
                if !idle {
                    Text("The task list opens once \(feed.agentName) is done.")
                        .font(.system(size: size * 0.78))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Quits the agent, as ⌃C twice in an empty field does; asked first, in a
/// popover, as a click can't be taken back.
private struct QuitButton: View {
    @Environment(AppModel.self) private var model
    let feed: TranscriptFeed
    let size: Double
    @State private var shown = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            Image(systemName: "power")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Quit \(feed.agentName) (⌃C twice in an empty field)")
        .popover(isPresented: $shown, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Quit \(feed.agentName)?")
                    .font(.system(size: size * 0.95, weight: .semibold))
                Text("\(feed.agentName) ends in this terminal, even while it works, and the pane goes back to the terminal. The conversation stays saved.")
                    .font(.system(size: size * 0.85))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel") { shown = false }
                        .keyboardShortcut(.cancelAction)
                    Button {
                        shown = false
                        Task {
                            try? await feed.quit()
                            model.requestFocus()
                        }
                    } label: {
                        Text("Quit").foregroundStyle(.red)
                    }
                }
            }
            .padding(14)
            .frame(width: size * 22)
            .popoverSurface()
        }
    }
}

/// The keys the Messages view knows, in a popover from the status bar.
private struct KeysButton: View {
    let agent: TranscriptFeed.Agent
    let name: String
    let size: Double
    @State private var shown = false

    var body: some View {
        Button {
            shown.toggle()
        } label: {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Keyboard shortcuts")
        .popover(isPresented: $shown, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Keyboard Shortcuts")
                    .font(.system(size: size * 0.95, weight: .semibold))
                // One grid, so the keys line up from section to section.
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    section("In the field", rows)
                    section("When \(name) asks", [
                        ("1 – 9", "Choose that answer"),
                        ("Esc", "Cancel, or say no"),
                    ])
                    section("Conversation", [
                        ("⌘F", "Find in the conversation"),
                        ("⌘G  ⇧⌘G", "Next and previous match"),
                        ("⇧⌘M", "Show the terminal instead"),
                    ])
                }
            }
            .padding(14)
            .fixedSize()
            .popoverSurface()
        }
    }

    private var rows: [(String, String)] {
        var out: [(String, String)] = [
            ("↩", "Send"),
            ("⇧↩  ⌥↩", "New line"),
            ("Esc", "Stop \(name) while it works"),
            ("⌃C", "Stop \(name) while it works, else clear the field"),
            ("⌃C ⌃C", "Quit \(name), from an empty field"),
        ]
        if agent != .opencode { out.append(("Esc Esc", "Go back to an earlier message")) }
        out += [
            ("↑  ↓", "Your earlier messages"),
            ("⌃R", "Search your earlier messages"),
            ("⌃O", "Show or hide every step's details"),
            ("⌃T", "Show or hide the to-do list"),
            ("⌃S", "Set the draft aside; it comes back after you send"),
            ("Tab", "Complete a command or file"),
            ("⇧Tab", agent == .opencode ? "OpenCode's next agent" : agent == .gemini ? "Gemini's next mode" : "\(name)'s next mode, or what you bound it to"),
            ("/", "Commands"),
            ("@", "Files"),
        ]
        if agent != .opencode, agent != .gemini { out.append(("!", "A shell command")) }
        out.append(("⌃L", "Clear the field (⌘Z brings the text back)"))
        out.append(("⌃G", "Write the message in your text editor; each save comes back here"))
        out.append(("⌥P", agent == .claude ? "Pick the model, in an empty field" : "Pick the model, in an empty field, between turns"))
        if agent == .claude {
            out.append(("⌃B", "Send the command or agent running to the background"))
            out.append(("⌃X ⌃S", "Send the waiting message now"))
            out.append(("⌃X ⌃K ×2", "Stop the agents running in the background"))
            out.append(("Tab  →", "Take Claude's suggestion, in an empty field"))
            out.append(("⌥T", "Thinking on or off"))
            out.append(("⌥O", "Fast mode on or off, in an empty field"))
            out.append(("⌃X ↩", "While Claude works: Claude Code's queue key (as ↩: Claude reads it once its steps under way end)"))
        }
        if agent == .gemini {
            out.append(("⌃Y", "YOLO mode on or off: Gemini runs every tool without asking"))
        }
        if agent == .codex {
            out.append(("Tab", "While Codex works: send after this turn, not now"))
            out.append(("⌥,  ⌥.", "Codex reasons less or more"))
        }
        out.append(("⌘V", "Paste a picture, or drop one"))
        return out
    }

    @ViewBuilder private func section(_ title: String, _ rows: [(String, String)]) -> some View {
        GridRow {
            Text(title)
                .font(.system(size: size * 0.78, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.top, 6)
                .gridCellColumns(2)
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            GridRow {
                Text(row.0)
                    .font(.system(size: size * 0.82, weight: .medium).monospaced())
                    .gridColumnAlignment(.trailing)
                Text(row.1)
                    .font(.system(size: size * 0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: size * 19, alignment: .leading)
            }
        }
    }
}
