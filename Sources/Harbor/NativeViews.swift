import SwiftUI
import AppKit
import HarborCore

extension NativeOperation {
    var symbol: String {
        switch path.last ?? "" {
        case "list", "df": "list.bullet"
        case "inspect", "status", "version", "property": "info.circle"
        case "create", "run": "plus.circle"
        case "delete", "prune", "clean": "trash"
        case "start": "play.circle"
        case "stop", "kill": "stop.circle"
        case "logs": "text.alignleft"
        case "login": "person.badge.key"
        case "logout": "rectangle.portrait.and.arrow.right"
        case "pull", "load": "arrow.down.circle"
        case "push", "save", "export": "arrow.up.circle"
        case "build": "hammer"
        case "exec": "terminal"
        case "copy": "doc.on.doc"
        case "tag": "tag"
        default: "chevron.left.forwardslash.chevron.right"
        }
    }
}

struct OperationTile: View {
    @Environment(Store.self) private var store
    let operation: NativeOperation
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button { store.present(.operation(NativeRequest(operation))) } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: operation.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(operation.destructive ? Color.sbInk2 : Color.sbAccent)
                    .frame(width: 18)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(operation.title)
                        .font(SBFont.bodySemibold)
                        .foregroundStyle(Color.sbInk)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("container " + operation.id)
                        .font(SBFont.monoSmall)
                        .foregroundStyle(Color.sbInk2)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if operation.admin {
                    Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Color.sbInk2)
                        .padding(.top, 2)
                        .help("Asks for an administrator password in Terminal")
                        .accessibilityLabel("Runs with administrator privileges in Terminal")
                } else if operation.terminal {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 11)).foregroundStyle(Color.sbInk2)
                        .padding(.top, 2)
                        .help("Opens in Terminal")
                        .accessibilityLabel("Opens in Terminal")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(hovering ? Color.sbHover : Color.sbSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(contrast == .increased ? Color.sbWire : (hovering ? Color.sbBorder : Color.sbHairline), lineWidth: 1)
            }
            .sbFocusRing(isFocused, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}

/// Modal catalog of all 67 native Apple Container CLI commands + custom command launcher.
struct CatalogModalView: View {
    @Environment(Store.self) private var store
    @ViewState<String> private var search = ""
    @ViewState<String> private var custom = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var customFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.sbInk2)
                        .accessibilityHidden(true)
                    TextField("Search commands", text: $search, prompt: Text("Search \(NativeOperation.all.count) commands…").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain)
                        .font(SBFont.body)
                        .foregroundStyle(Color.sbInk)
                        .focused($searchFocused)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5, weight: .medium))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(Color.sbInk2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.sbWire, lineWidth: 1) }
                .sbFocusRing(searchFocused, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                HStack(spacing: 6) {
                    Text("container")
                        .font(SBFont.monoMedium)
                        .foregroundStyle(Color.sbInk2)
                    TextField("Custom arguments", text: $custom, prompt: Text("custom args (e.g. system status)").foregroundStyle(Color.sbPlaceholder))
                        .textFieldStyle(.plain)
                        .font(SBFont.mono)
                        .foregroundStyle(Color.sbInk)
                        .focused($customFocused)
                        .onSubmit(openCustom)
                    Button("Open", action: openCustom)
                        .buttonStyle(SBButtonStyle(tone: .primary, compact: true))
                        .disabled(custom.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.sbWire, lineWidth: 1) }
                .sbFocusRing(customFocused, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .padding(12)
            .background(Color.sbSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.sbDivider).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(NativeOperation.groups, id: \.self) { group in
                        let ops = NativeOperation.operations(in: group).filter {
                            search.isEmpty || ($0.title + " " + $0.id + " " + group).localizedCaseInsensitiveContains(search)
                        }
                        if !ops.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                SBSectionHeader(group)
                                    .padding(.horizontal, 6).padding(.bottom, 2)
                                ForEach(ops) { CatalogRow(operation: $0) }
                            }
                            .padding(8)
                            .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbHairline, lineWidth: 1) }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func openCustom() {
        let text = custom.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        store.present(.operation(NativeRequest(NativeOperation("Custom", "Custom command", "", text))))
    }
}

private struct CatalogRow: View {
    @Environment(Store.self) private var store
    let operation: NativeOperation
    @ViewState<Bool> private var hovering = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button { store.present(.operation(NativeRequest(operation))) } label: {
            HStack(spacing: 10) {
                Image(systemName: operation.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(operation.destructive ? Color.sbInk2 : Color.sbAccent)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(operation.title)
                    .font(SBFont.bodyMedium)
                    .foregroundStyle(Color.sbInk)
                Spacer()
                Text("container " + operation.id)
                    .font(SBFont.monoSmall)
                    .foregroundStyle(Color.sbInk2)
                if operation.admin {
                    Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(Color.sbInk2)
                        .accessibilityLabel("Runs with administrator privileges in Terminal")
                } else if operation.terminal {
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 11)).foregroundStyle(Color.sbInk2)
                        .accessibilityLabel("Opens in Terminal")
                }
            }
            .padding(.horizontal, 8).frame(height: 29)
            .background(hovering ? Color.sbHover : Color.clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .sbFocusRing(isFocused, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}

/// Edit a native command's arguments, check them against local `--help`, then run it.
struct NativeOperationSheet: View {
    enum HelpState { case loading, verified, unavailable }
    @Environment(Store.self) private var store
    let request: NativeRequest
    @ViewState<String> private var arguments = ""
    @ViewState<String> private var directory = ""
    @ViewState<String> private var help = ""
    @ViewState<HelpState> private var helpState: HelpState = .loading
    @ViewState<Bool> private var terminal = false
    @ViewState<String?> private var validation: String?
    private var operation: NativeOperation { request.operation }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    SBSectionHeader("Arguments")
                    Spacer()
                    helpBadge
                }
                SBFormTextField("Arguments", text: $arguments, monospaced: true)
                HStack(spacing: 8) {
                    SBFormTextField("Working directory (optional)", text: $directory, monospaced: true)
                    Button("Choose…", action: chooseDirectory)
                        .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
                }
                Toggle("Run in Terminal, for interactive input or streaming logs", isOn: $terminal)
                    .font(SBFont.body)
                    .disabled(operation.terminal)
                notes
            }
            .padding(12)
            .background(Color.sbWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.sbBorder, lineWidth: 1) }

            if let validation {
                HStack(spacing: 6) {
                    SBStatusGlyph(status: .warn, size: 9, decorative: true)
                    Text(validation).font(SBFont.body).foregroundStyle(Color.sbWarn)
                }
            }

            OutputPanel(text: help, source: operation.id, followsEnd: false, placeholder: "Reading local help…", showLineChrome: false)

            HStack(spacing: 8) {
                Button("Copy command", action: copyCommand)
                    .buttonStyle(SBButtonStyle(tone: .normal))
                Spacer()
                Button("Cancel", role: .cancel) { store.dismissSheet() }
                    .buttonStyle(SBButtonStyle(tone: .normal))
                    .keyboardShortcut(.cancelAction)
                Button(terminal ? "Open in Terminal" : "Run", action: attempt)
                    .buttonStyle(SBButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(helpState != .verified)
            }
        }
        .padding(14)
        .task { arguments = request.arguments; terminal = operation.terminal; await loadHelp() }
    }

    @ViewBuilder private var helpBadge: some View {
        switch helpState {
        case .loading:
            ProgressView().controlSize(.small)
        case .verified:
            HStack(spacing: 4) {
                SBStatusGlyph(status: .ok, size: 8, decorative: true)
                Text("Help verified").font(SBFont.secondaryMedium).foregroundStyle(Color.sbOk)
            }
        case .unavailable:
            HStack(spacing: 6) {
                SBStatusGlyph(status: .warn, size: 8, decorative: true)
                Text("Not available in this CLI").font(SBFont.secondaryMedium).foregroundStyle(Color.sbWarn)
                Button("Retry") { Task { await loadHelp() } }
                    .buttonStyle(SBButtonStyle(tone: .normal, compact: true))
            }
        }
    }

    @ViewBuilder private var notes: some View {
        if operation.admin {
            Text("Runs with sudo in Terminal, where macOS asks for your password. Harbor never sees it.")
                .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
        }
        if operation.path == ["cluster", "create"] || operation.path == ["cluster", "write-config"] {
            Text("Updates your kubeconfig as the official CLI does; check the cluster name.")
                .font(SBFont.secondary).foregroundStyle(Color.sbInk2)
        }
    }

    private func loadHelp() async {
        helpState = .loading; help = ""
        do {
            let text = try await store.read(operation.path + ["--help"], timeout: 10)
            if NativeHelp.matches(text, path: operation.path) { help = text; helpState = .verified }
            else { help = "The CLI did not return help for this command. Check the version, engine status or plugins.\n\n" + text; helpState = .unavailable }
        } catch {
            help = error.localizedDescription + "\n\nCould not read help for this command. Check the CLI path, version and plugins."
            helpState = .unavailable
        }
    }

    private func makeCommand() throws -> Command {
        var command = store.config.nativeCommand(operation.path + (try ArgumentTokenizer.split(arguments)))
        guard !command.arguments.isEmpty else { throw HarborError.message("Enter a subcommand, for example: system status") }
        let folder = directory.trimmingCharacters(in: .whitespaces)
        if !folder.isEmpty {
            var isDirectory: ObjCBool = false
            guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw HarborError.message("The working directory must be an existing folder, given as an absolute path.")
            }
            command.directory = folder
        }
        return command
    }

    private func copyCommand() {
        do {
            store.copy(TerminalScript.shellLine(try makeCommand(), admin: operation.admin))
            validation = nil
            store.showToast("Copied command")
        } catch {
            validation = error.localizedDescription
        }
    }

    private func attempt() {
        do { _ = try makeCommand(); validation = nil } catch { validation = error.localizedDescription; return }
        if operation.destructive {
            store.confirm(
                title: "Run “\(operation.title)”?",
                message: "This stops services or deletes resources. Check the names in the arguments.",
                confirmTitle: "Run",
                destructive: true
            ) { execute() }
        } else {
            execute()
        }
    }

    private func execute() {
        guard let command = try? makeCommand() else { return }
        if terminal {
            store.dismissSheet()
            store.openInTerminal(command, admin: operation.admin, title: operation.title)
        } else {
            store.perform(operation.title, command: command, showOutput: true, timeout: 1800)
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }
}
