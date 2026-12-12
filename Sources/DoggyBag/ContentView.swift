import DoggyBagKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var queue: DownloadQueue
    @ObservedObject var browser: Browser
    @State private var isAddingParts = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                addressBar
                Divider()
                if queue.signInPart != nil { signInBanner }
                BrowserView(webView: browser.webView)
            }
            .frame(minWidth: 420, idealWidth: 700, maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                summary
                Divider()
                if queue.parts.isEmpty { empty } else { list }
                Divider()
                footer
            }
            .frame(minWidth: 380, idealWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar { toolbar }
        .sheet(isPresented: $isAddingParts) { AddPartsView(queue: queue) }
        .alert("Doggy Bag", isPresented: Binding(get: { browser.message != nil }, set: { if !$0 { browser.message = nil } })) {
            Button("OK") {}
        } message: { Text(browser.message ?? "") }
    }

    // MARK: Browser side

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
        ToolbarItemGroup {
            Button("Grab All Links", systemImage: "takeoutbag.and.cup.and.straw") { Task { await browser.grabLinks() } }
                .help("Add every part listed on the open Takeout page")
            Button("Add Parts…", systemImage: "plus.rectangle.on.rectangle") { isAddingParts = true }
                .disabled(!queue.parts.contains { $0.job != "file" })
                .help("Add a run of parts by number, using a part already in the list")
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
                Text(queue.parts.isEmpty ? "No parts yet" : "\(done) of \(queue.parts.count) done").font(.headline)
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
            Label("Nothing to download yet", systemImage: "takeoutbag.and.cup.and.straw")
        } description: {
            Text("Sign in to Google on the left and open your export. When its parts are listed, click Grab All Links.")
        } actions: {
            Button("Grab All Links") { Task { await browser.grabLinks() } }
        }
        .frame(maxHeight: .infinity)
    }

    private var list: some View {
        List(queue.parts) { part in
            PartRow(part: part, queue: queue, showPage: { browser.show(part) })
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
                    .help(model.canMoveFolder ? "Choose another folder" : "Finish or remove the unfinished parts first")
                Spacer()
                Picker("At once", selection: Binding(get: { queue.maxActive }, set: { model.setMaxActive($0) })) {
                    ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()
            }
            HStack {
                Text("Skip parts already in")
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
        .font(.callout)
        .padding(12)
    }
}

struct PartRow: View {
    let part: Part
    let queue: DownloadQueue
    let showPage: () -> Void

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
        .contextMenu {
            Button("Show on Google's Page", action: showPage)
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
        if part.status == .checking, part.note == nil { pieces.append("Checking every file inside") }
        if part.status == .paused { pieces.append("Paused") }
        if part.resumes > 0 { pieces.append("picked up \(part.resumes)×") }
        if part.fullStarts > 1 { pieces.append("\(part.fullStarts) of Google's \(DownloadQueue.googleLimit) downloads used") }
        if let note = part.note { pieces.append(note) }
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

struct AddPartsView: View {
    let queue: DownloadQueue
    @Environment(\.dismiss) private var dismiss
    @State private var model: Part.ID?
    @State private var first = 1
    @State private var last = 50

    private var sources: [Part] {
        var seen: Set<String> = []
        return queue.parts.filter { $0.job != "file" && seen.insert($0.job).inserted }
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
