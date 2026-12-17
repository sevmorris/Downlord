import DernlerdKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var queue: DownloadQueue
    @ObservedObject var browser: Browser
    @State private var isAddingParts = false
    @State private var checksumFor: Part?
    @State private var isDropTarget = false

    /// Google asking for a password opens the pane whether or not you had it open.
    private var showsTakeout: Bool { model.showsTakeout || queue.signInPart != nil }

    var body: some View {
        HSplitView {
            if showsTakeout {
                VStack(spacing: 0) {
                    addressBar
                    Divider()
                    if queue.signInPart != nil { signInBanner }
                    BrowserView(webView: browser.webView)
                }
                .frame(minWidth: 420, idealWidth: 700, maxWidth: .infinity, maxHeight: .infinity)
            }

            VStack(spacing: 0) {
                summary
                Divider()
                if queue.parts.isEmpty { empty } else { list }
                Divider()
                footer
            }
            .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isDropTarget {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.addDropped(urls)
                return true
            } isTargeted: { isDropTarget = $0 }
        }
        .frame(minWidth: showsTakeout ? 900 : 460, minHeight: 520)
        .toolbar { toolbar }
        .sheet(isPresented: $model.isAddingLinks) { AddLinksView(model: model, text: model.clipboardLinks) }
        .sheet(isPresented: $isAddingParts) { AddPartsView(queue: queue) }
        .sheet(item: $checksumFor) { part in ChecksumView(queue: queue, part: part) }
        .alert("Dernlerd", isPresented: Binding(get: { browser.message != nil }, set: { if !$0 { browser.message = nil } })) {
            Button("OK") {}
        } message: { Text(browser.message ?? "") }
        .alert("Dernlerd", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
    }

    // MARK: Takeout side

    private var addressBar: some View {
        HStack(spacing: 10) {
            Button("Back", systemImage: "chevron.left") { browser.webView.goBack() }
            Button("Reload", systemImage: "arrow.clockwise") { browser.webView.reload() }
            Button("Takeout", systemImage: "house") { browser.goHome() }
            // The host is what tells you whether a password page is really Google's.
            Label(browser.address?.host ?? "", systemImage: browser.address?.scheme == "https" ? "lock.fill" : "globe")
                .labelStyle(.titleAndIcon).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if browser.isLoading { ProgressView().controlSize(.small) }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var signInBanner: some View {
        Label(browser.isSignInPage
              ? "Google wants you to sign in again. Do that below and the downloads carry on from where they stopped."
              : "Getting a fresh link from Google…",
              systemImage: browser.isSignInPage ? "person.badge.key.fill" : "arrow.triangle.2.circlepath")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.orange.opacity(0.18))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Toggle(isOn: $model.showsTakeout) { Label("Google Takeout", systemImage: "sidebar.left") }
                .disabled(queue.signInPart != nil)
                .help(model.showsTakeout ? "Hide the Google Takeout pane" : "Show the Google Takeout pane, to sign in and grab an export's links")
        }
        ToolbarItemGroup {
            Button("Add Links…", systemImage: "plus") { model.isAddingLinks = true }
                .help("Paste links to download (⌘N), or drop them on the list")
            if showsTakeout {
                Button("Grab All Links", systemImage: "takeoutbag.and.cup.and.straw") { Task { await browser.grabLinks() } }
                    .help("Add every part listed on the open Takeout page")
                Button("Add Parts…", systemImage: "plus.rectangle.on.rectangle") { isAddingParts = true }
                    .disabled(!queue.parts.contains { $0.isTakeout })
                    .help("Add a run of Takeout parts by number, using a part already in the list")
            }
        }
        ToolbarItemGroup {
            if queue.isPaused {
                Button("Resume All", systemImage: "play.fill") { queue.resumeAll() }
            } else {
                Button("Pause All", systemImage: "pause.fill") { queue.pauseAll() }.disabled(queue.activeCount == 0)
            }
        }
    }

    // MARK: Queue side

    private var summary: some View {
        let done = queue.parts.filter { $0.status == .done }.count
        let failed = queue.parts.filter { $0.status == .failed }.count
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(queue.parts.isEmpty ? "Nothing in the list" : "\(done) of \(queue.parts.count) done").font(.headline)
                Group {
                    if queue.isPaused {
                        Text("Paused")
                    } else if queue.activeCount > 0 {
                        Text("\(queue.activeCount) active, \(Int64(queue.bytesPerSecond).formatted(.byteCount(style: .file))) per second")
                    } else if failed > 0 {
                        Text("\(failed) need\(failed == 1 ? "s" : "") your attention")
                    } else if done > 0, done == queue.parts.count {
                        Text("All checked and saved")
                    }
                }
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if failed > 0 {
                Button("Retry Failed") { for part in queue.parts where part.status == .failed { queue.resume(part.id) } }
            }
            if done > 0 { Button("Clear Done") { queue.clearFinished() } }
        }
        .padding(12)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing to download yet", systemImage: "arrow.down.circle")
        } description: {
            Text("Paste links with Add Links, or drop them here. A dropped text file adds every link in it.\nFor a Google Takeout export, open the Takeout pane, sign in, and click Grab All Links.")
        } actions: {
            Button("Add Links…") { model.isAddingLinks = true }
            if !showsTakeout { Button("Show Google Takeout") { model.showsTakeout = true } }
        }
        .frame(maxHeight: .infinity)
    }

    private var list: some View {
        List(queue.parts) { part in
            PartRow(part: part, queue: queue, showPage: { model.showsTakeout = true; browser.show(part) },
                    setChecksum: { checksumFor = part })
        }
        .listStyle(.inset)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Saving to")
                Button(model.folder.lastPathComponent) {
                    try? FileManager.default.createDirectory(at: model.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.folder)
                }
                .buttonStyle(.link).help(model.folder.path)
                Button("Change…") { model.chooseFolder() }
                    .disabled(!model.canMoveFolder)
                    .help(model.canMoveFolder ? "Choose another folder" : "Finish or remove the unfinished downloads first")
                Spacer()
            }
            HStack {
                Picker("Files at once", selection: Binding(get: { queue.maxActive }, set: { model.setMaxActive($0) })) {
                    ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()
                Picker("Connections per file", selection: Binding(get: { queue.connectionsPerFile }, set: { model.setConnections($0) })) {
                    ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()
                .help("A large file whose server can send it in pieces downloads over this many connections. Takeout always uses one.")
                Spacer()
            }
            if showsTakeout {
                HStack {
                    Text("Skip Takeout parts already in")
                    Menu(model.ownedFolders.isEmpty ? "Downloads" : "Downloads and \(model.ownedFolders.count) more") {
                        ForEach(model.ownedFolders, id: \.self) { folder in
                            Button("Stop looking in \(folder.lastPathComponent)") { model.ownedFolders.removeAll { $0 == folder } }
                        }
                        if !model.ownedFolders.isEmpty { Divider() }
                        Button("Add Folder…") { model.addOwnedFolder() }
                    }
                    .fixedSize()
                }
            }
        }
        .font(.callout)
        .padding(12)
    }
}

struct PartRow: View {
    let part: Part
    let queue: DownloadQueue
    let showPage: () -> Void
    let setChecksum: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol.name).foregroundStyle(symbol.color).frame(width: 20).accessibilityLabel(part.status.rawValue)
            VStack(alignment: .leading, spacing: 4) {
                Text(part.title).lineLimit(1).truncationMode(.middle)
                if [.downloading, .retrying, .paused, .needsBrowser, .failed].contains(part.status), part.received > 0, let fraction = part.fraction {
                    ProgressView(value: fraction)
                }
                Text(detail).font(.caption).foregroundStyle(part.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            buttons.buttonStyle(.borderless).labelStyle(.iconOnly)
        }
        .padding(.vertical, 4)
        .help(part.entryURL.absoluteString)
        .contextMenu {
            if queue.isGoogle(part) {
                Button("Show on Google's Page", action: showPage)
            } else {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(part.entryURL.absoluteString, forType: .string)
                }
            }
            if part.status != .done && part.status != .checking {
                Button(part.checksum == nil ? "Add Checksum…" : "Change Checksum…", action: setChecksum)
            }
            if part.status == .failed || part.status == .paused { Button("Start Over from Zero") { queue.startOver(part.id) } }
            Button("Remove from List", role: .destructive) { queue.remove(part.id) }
        }
    }

    private var symbol: (name: String, color: Color) {
        switch part.status {
        case .waiting: ("clock", .secondary)
        case .downloading: ("arrow.down.circle.fill", .accentColor)
        case .retrying: ("arrow.clockwise.circle.fill", .orange)
        case .checking: ("checkmark.magnifyingglass", .accentColor)
        case .needsBrowser: ("person.badge.key.fill", .orange)
        case .paused: ("pause.circle.fill", .secondary)
        case .failed: ("exclamationmark.triangle.fill", .red)
        case .done: ("checkmark.circle.fill", .green)
        }
    }

    private var detail: String {
        var pieces: [String] = []
        if part.received > 0 {
            let have = part.received.formatted(.byteCount(style: .file))
            if part.status != .done, let total = part.total {
                pieces.append("\(have) of \(total.formatted(.byteCount(style: .file)))")
            } else {
                pieces.append(have)
            }
        }
        if part.status == .checking, part.note == nil {
            pieces.append(part.isTakeout || part.fileName?.lowercased().hasSuffix(".zip") == true ? "Checking every file inside" : "Checking")
        }
        if part.status == .paused { pieces.append("Paused") }
        if part.status == .downloading, let segments = part.segments {
            let open = segments.filter { !$0.isFinished }.count
            pieces.append("\(open) connection\(open == 1 ? "" : "s")")
        }
        if part.resumes > 0 { pieces.append("picked up \(part.resumes)×") }
        if queue.isGoogle(part), part.fullStarts > 1 { pieces.append("\(part.fullStarts) of Google's \(DownloadQueue.googleLimit) downloads used") }
        if let checksum = part.checksum, part.status != .done, part.note == nil { pieces.append("\(checksum.algorithm.rawValue) to check") }
        if let note = part.note { pieces.append(note) }
        if pieces.isEmpty, !part.isTakeout, part.fileName != nil, let host = part.entryURL.host { return "Waiting · \(host)" }
        return pieces.isEmpty ? "Waiting" : pieces.joined(separator: " · ")
    }

    @ViewBuilder private var buttons: some View {
        switch part.status {
        case .downloading, .waiting, .needsBrowser, .checking:
            Button("Pause", systemImage: "pause.fill") { queue.pause(part.id) }.help("Pause")
        case .retrying:
            Button("Try Now", systemImage: "arrow.clockwise") { queue.resume(part.id) }.help("Try now")
        case .paused, .failed:
            Button("Resume", systemImage: "play.fill") { queue.resume(part.id) }.help("Carry on from here")
        case .done:
            Button("Show in Finder", systemImage: "magnifyingglass") {
                if let path = part.finishedPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            }.help("Show in Finder")
        }
    }
}

struct AddLinksView: View {
    let model: AppModel
    @State var text: String
    @Environment(\.dismiss) private var dismiss

    private var links: [NewLink] { NewLink.read(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Links").font(.headline)
            Text("One link per line. To have a download checked, put its SHA-256, SHA-1, SHA-512 or MD5 after the link, on the same line.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
            HStack {
                let count = links.count, checked = links.filter { $0.checksum != nil }.count
                Text(count == 0 ? "No links yet" : "\(count) link\(count == 1 ? "" : "s")" + (checked > 0 ? ", \(checked) with a checksum" : ""))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    model.add(text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(links.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

struct ChecksumView: View {
    let queue: DownloadQueue
    let part: Part
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Checksum", text: $text, prompt: Text("SHA-256, SHA-1, SHA-512 or MD5, in hex"))
                .font(.body.monospaced())
            if !text.isEmpty {
                if let checksum = Checksum(text) {
                    Text("\(checksum.algorithm.rawValue). \(part.title) must match it before it counts as done.").foregroundStyle(.secondary)
                } else {
                    Text("That isn't a checksum: it should be 32, 40, 64 or 128 hex digits.").foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped).frame(width: 520)
        .onAppear { text = part.checksum?.value ?? "" }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if part.checksum != nil {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Remove") { queue.setChecksum(nil, for: part.id); dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Set") { queue.setChecksum(Checksum(text), for: part.id); dismiss() }
                    .disabled(Checksum(text) == nil)
            }
        }
    }
}

struct AddPartsView: View {
    let queue: DownloadQueue
    @Environment(\.dismiss) private var dismiss
    @State private var model: Part.ID?
    @State private var first = 1
    @State private var last = 50

    private var sources: [Part] {
        var seen: Set<String> = []
        return queue.parts.filter { $0.isTakeout && seen.insert($0.job).inserted }
    }

    var body: some View {
        Form {
            Picker("Same export as", selection: $model) {
                ForEach(sources) { Text($0.title).tag(Optional($0.id)) }
            }
            TextField("First part", value: $first, format: .number)
            TextField("Last part", value: $last, format: .number)
        }
        .formStyle(.grouped).frame(width: 440)
        .onAppear { model = sources.first?.id }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add Parts") {
                    if let part = model.flatMap(queue.part) { queue.addParts(first...last, like: part) }
                    dismiss()
                }
                .disabled(model == nil || first < 1 || last < first || last - first > 2000)
            }
        }
    }
}
