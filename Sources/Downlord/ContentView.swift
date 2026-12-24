import DownlordKit
import SwiftUI

/// The main window: the download list and nothing else.
struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var queue: DownloadQueue
    @State private var checksumFor: Part?
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            summary
            Divider()
            if queue.parts.isEmpty { empty } else { list }
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 360)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addDropped(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .toolbar { toolbar }
        .sheet(isPresented: $model.isAddingLinks) { AddLinksView(model: model, text: model.clipboardLinks) }
        .sheet(item: $checksumFor) { part in ChecksumView(queue: queue, part: part) }
        .alert("Downlord", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button("Add Links…", systemImage: "plus") { model.isAddingLinks = true }
                .help("Paste links to download (⌘N), or drop them on the list")
        }
        ToolbarItemGroup {
            if queue.isPaused {
                Button("Resume All", systemImage: "play.fill") { queue.resumeAll() }
            } else {
                Button("Pause All", systemImage: "pause.fill") { queue.pauseAll() }.disabled(queue.activeCount == 0)
            }
        }
    }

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
            Text("Paste links with Add Links, or drop them here. A dropped text file adds every link in it.")
        } actions: {
            Button("Add Links…") { model.isAddingLinks = true }
        }
        .frame(maxHeight: .infinity)
    }

    private var list: some View {
        List(queue.parts) { part in
            PartRow(part: part, queue: queue, setChecksum: { checksumFor = part })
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
                .help("A large file whose server can send it in pieces downloads over this many connections.")
                Spacer()
            }
        }
        .font(.callout)
        .padding(12)
    }
}

struct PartRow: View {
    let part: Part
    let queue: DownloadQueue
    let setChecksum: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol.name).foregroundStyle(symbol.color).frame(width: 20).accessibilityLabel(part.status.rawValue)
            VStack(alignment: .leading, spacing: 4) {
                Text(part.title).lineLimit(1).truncationMode(.middle)
                if [.downloading, .retrying, .paused, .failed].contains(part.status), part.received > 0, let fraction = part.fraction {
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
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(part.entryURL.absoluteString, forType: .string)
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
            pieces.append(part.fileName?.lowercased().hasSuffix(".zip") == true ? "Checking every file inside" : "Checking")
        }
        if part.status == .paused { pieces.append("Paused") }
        if part.status == .downloading, let segments = part.segments {
            let open = segments.filter { !$0.isFinished }.count
            pieces.append("\(open) connection\(open == 1 ? "" : "s")")
        }
        if part.resumes > 0 { pieces.append("picked up \(part.resumes)×") }
        if let checksum = part.checksum, part.status != .done, part.note == nil { pieces.append("\(checksum.algorithm.rawValue) to check") }
        if let note = part.note { pieces.append(note) }
        if pieces.isEmpty, part.fileName != nil, let host = part.entryURL.host { return "Waiting · \(host)" }
        return pieces.isEmpty ? "Waiting" : pieces.joined(separator: " · ")
    }

    @ViewBuilder private var buttons: some View {
        switch part.status {
        case .downloading, .waiting, .checking:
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
