import SwiftUI

struct RootView: View {
    @Environment(LocationStore.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: Location.ID?

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
        } detail: {
            if let location = store.locations.first(where: { $0.id == selection }) {
                LocationRoot(location: location).id(location.id)
            } else {
                ContentUnavailableView("Select a Location", systemImage: "folder",
                                       description: Text("Choose a folder or server from the sidebar."))
            }
        }
        .safeAreaInset(edge: .bottom) { MiniPlayerView() }
        .overlay(alignment: .top) { TransfersOverlay() }
        .onAppear {
            if selection == nil, sizeClass == .regular { selection = store.locations.first?.id }
        }
    }
}

private enum EditorRoute: Identifiable {
    case new
    case edit(Location)
    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let l): return l.id.uuidString
        }
    }
}

struct SidebarView: View {
    @Environment(LocationStore.self) private var store
    @Binding var selection: Location.ID?
    @State private var showFolderImporter = false
    @State private var editor: EditorRoute?
    @State private var importError: String?

    var body: some View {
        List(selection: $selection) {
            Section("Locations") {
                ForEach(store.locations) { loc in
                    Label(loc.name, systemImage: loc.systemImage)
                        .tag(loc.id)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if loc.isRemovable {
                                Button("Remove", role: .destructive) {
                                    if selection == loc.id { selection = nil }
                                    store.remove(loc)
                                }
                            }
                            if case .remote = loc.kind {
                                Button("Edit") { editor = .edit(loc) }.tint(.blue)
                            }
                        }
                }
            }
        }
        .navigationTitle("vibeXPLR")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Add Folder from Files…", systemImage: "folder.badge.plus") { showFolderImporter = true }
                    Button("Add Server…", systemImage: "server.rack") { editor = .new }
                } label: { Image(systemName: "plus") }
            }
        }
        .fileImporter(isPresented: $showFolderImporter, allowedContentTypes: [.folder]) { result in
            do { try store.addFolder(try result.get()) } catch { importError = error.localizedDescription }
        }
        .sheet(item: $editor) { route in
            switch route {
            case .new: ConnectionEditorView()
            case .edit(let loc): ConnectionEditorView(existing: loc)
            }
        }
        .alert("Couldn't Add Folder", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } })) {
        } message: { Text(importError ?? "") }
    }
}

struct LocationRoot: View {
    let location: Location
    @Environment(LocationStore.self) private var store

    var body: some View {
        let result = Result { try store.backend(for: location) }
        switch result {
        case .success(let backend):
            FolderStack(backend: backend)
        case .failure(let error):
            ContentUnavailableView("Can't Open Location", systemImage: "exclamationmark.triangle",
                                   description: Text(error.localizedDescription))
        }
    }
}

struct FolderStack: View {
    let backend: FileBackend
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            FolderView(backend: backend, directory: backend.rootPath, title: backend.displayName)
                .navigationDestination(for: String.self) { dir in
                    FolderView(backend: backend, directory: dir, title: (dir as NSString).lastPathComponent)
                }
        }
    }
}
