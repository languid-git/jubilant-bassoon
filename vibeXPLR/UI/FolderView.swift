import SwiftUI
import AVKit
import QuickLook

struct VideoItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct FolderView: View {
    let backend: FileBackend
    let directory: String
    let title: String

    @Environment(TransferManager.self) private var transfers
    @Environment(AudioPlayerService.self) private var player
    @State private var model: FolderModel

    @State private var isSelecting = false
    @State private var selection = Set<FileItem.ID>()
    @State private var search = ""

    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var showRename = false
    @State private var renameTarget: FileItem?
    @State private var renameText = ""
    @State private var confirmDelete = false
    @State private var extractTarget: FileItem?
    @State private var showExtractDialog = false

    @State private var quickLookURL: URL?
    @State private var video: VideoItem?

    init(backend: FileBackend, directory: String, title: String) {
        self.backend = backend
        self.directory = directory
        self.title = title
        _model = State(initialValue: FolderModel(backend: backend, directory: directory))
    }

    private var isLocal: Bool { backend is LocalBackend }

    private var visibleItems: [FileItem] {
        search.isEmpty ? model.sorted : model.sorted.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    private var selectedItems: [FileItem] { model.sorted.filter { selection.contains($0.id) } }

    var body: some View {
        List {
            ForEach(visibleItems) { item in row(item) }
        }
        .listStyle(.plain)
        .overlay { stateOverlay }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search)
        .refreshable { await model.load() }
        .task(id: directory) { await model.load() }
        .toolbar { toolbarContent }
        .toolbar(isSelecting ? .visible : .hidden, for: .bottomBar)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                let accessed = urls.filter { $0.startAccessingSecurityScopedResource() }
                defer { accessed.forEach { $0.stopAccessingSecurityScopedResource() } }
                await transfers.upload(urls: urls, into: backend, directory: directory)
                await model.load()
            }
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { Task { await model.createFolder(newFolderName) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: $showRename) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let target = renameTarget { Task { await model.rename(target, to: renameText) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })) {
        } message: { Text(model.actionError ?? "") }
        .confirmationDialog("Delete \(selection.count) item(s)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let items = selectedItems
                Task { await model.delete(items); endSelecting() }
            }
        }
        .confirmationDialog("Extract \(extractTarget?.name ?? "archive")?", isPresented: $showExtractDialog, titleVisibility: .visible) {
            Button("Extract Here") { if let t = extractTarget { Task { await model.extract(t) } } }
        }
        .quickLookPreview($quickLookURL)
        .fullScreenCover(item: $video) { VideoPlayerSheet(url: $0.url) }
        .overlay { busyOverlay }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ item: FileItem) -> some View {
        if isSelecting {
            Button { toggle(item) } label: {
                HStack {
                    Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(.tint)
                    FileRow(item: item)
                }
            }
            .buttonStyle(.plain)
        } else if item.isDirectory {
            NavigationLink(value: item.path) { FileRow(item: item) }
                .contextMenu { menu(for: item) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { swipe(for: item) }
        } else {
            Button { Task { await open(item) } } label: { FileRow(item: item) }
                .buttonStyle(.plain)
                .contextMenu { menu(for: item) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { swipe(for: item) }
        }
    }

    @ViewBuilder
    private func swipe(for item: FileItem) -> some View {
        Button("Delete", role: .destructive) { Task { await model.delete([item]) } }
    }

    @ViewBuilder
    private func menu(for item: FileItem) -> some View {
        Button("Rename", systemImage: "pencil") {
            renameTarget = item; renameText = item.name; showRename = true
        }
        Button("Copy", systemImage: "doc.on.doc") { transfers.setClipboard([item], from: backend, move: false) }
        Button("Move…", systemImage: "folder") { transfers.setClipboard([item], from: backend, move: true) }
        if isLocal {
            if item.kind == .archive {
                Button("Extract", systemImage: "arrow.down.doc") { Task { await model.extract(item) } }
            }
            Button("Compress", systemImage: "doc.zipper") { Task { await model.compress([item]) } }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete([item]) } }
    }

    // MARK: Toolbar & overlays

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(isSelecting ? "Done" : "Select") {
                if isSelecting { endSelecting() } else { isSelecting = true }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("New Folder", systemImage: "folder.badge.plus") { newFolderName = ""; showNewFolder = true }
                Button("Import Files…", systemImage: "square.and.arrow.down") { showImporter = true }
                if let clip = transfers.clipboard {
                    Button("Paste \(clip.items.count) Item(s)", systemImage: "doc.on.clipboard") {
                        Task {
                            await transfers.paste(into: backend, directory: directory)
                            await model.load()
                        }
                    }
                }
                Picker("Sort By", selection: $model.sort) {
                    ForEach(SortOrder.allCases) { Text($0.label).tag($0) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button("Copy", systemImage: "doc.on.doc") {
                transfers.setClipboard(selectedItems, from: backend, move: false); endSelecting()
            }
            Spacer()
            Button("Move", systemImage: "folder") {
                transfers.setClipboard(selectedItems, from: backend, move: true); endSelecting()
            }
            Spacer()
            if isLocal {
                Button("Compress", systemImage: "doc.zipper") {
                    let items = selectedItems
                    Task { await model.compress(items); endSelecting() }
                }
                Spacer()
            }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        if model.isLoading && model.items.isEmpty {
            ProgressView()
        } else if let message = model.errorMessage {
            ContentUnavailableView("Can't Open Folder", systemImage: "exclamationmark.triangle",
                                   description: Text(message))
        } else if model.items.isEmpty && !model.isLoading {
            ContentUnavailableView("Empty Folder", systemImage: "folder")
        }
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if let message = model.busyMessage {
            VStack(spacing: 12) {
                ProgressView()
                Text(message).font(.footnote)
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    // MARK: Actions

    private func toggle(_ item: FileItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    private func endSelecting() {
        isSelecting = false
        selection.removeAll()
    }

    private func open(_ item: FileItem) async {
        switch item.kind {
        case .audio:
            if isLocal {
                let audio = model.sorted.filter { $0.kind == .audio }
                player.play(tracks: audio.map { Track(url: URL(fileURLWithPath: $0.path), title: $0.name) },
                            startAt: audio.firstIndex(of: item) ?? 0)
            } else if let url = await model.materialize(item) {
                player.play(tracks: [Track(url: url, title: item.name)], startAt: 0)
            }
        case .video:
            if let url = await model.materialize(item) { video = VideoItem(url: url) }
        case .archive where isLocal:
            extractTarget = item
            showExtractDialog = true
        default:
            if let url = await model.materialize(item) { quickLookURL = url }
        }
    }
}

struct FileRow: View {
    let item: FileItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbolName)
                .font(.title2)
                .foregroundStyle(item.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

struct VideoPlayerSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(url: URL) {
        self.url = url
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .ignoresSafeArea()
                .navigationTitle(url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            AudioPlayerService.shared.pause()
            AudioPlayerService.shared.prepareSession()
            player.play()
        }
        .onDisappear { player.pause() }
    }
}
