import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SendMenu: View {
    @Environment(WorkspaceModel.self) private var workspace
    var body: some View {
        Button("Files", systemImage: "folder") { workspace.picking = .files }
        Button("Screenshots", systemImage: "camera.viewfinder") { workspace.picking = .screenshots }
        Button("Videos", systemImage: "video") { workspace.picking = .videos }
        Button("Photos", systemImage: "photo.on.rectangle") { workspace.picking = .photos }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button("Camera", systemImage: "camera") { workspace.picking = .camera }
        }
    }
}

/// Copies what was chosen somewhere Reach can read it, then sends it.
struct SendingPickers: ViewModifier {
    @Environment(MacSession.self) private var session
    @Environment(WorkspaceModel.self) private var workspace
    @State private var photos: [PhotosPickerItem] = []

    private func shows(_ wanted: WorkspaceModel.Picking...) -> Binding<Bool> {
        Binding { workspace.picking.map(wanted.contains) ?? false } set: { if !$0 { workspace.picking = nil } }
    }

    private var filter: PHPickerFilter {
        switch workspace.picking {
        case .videos: .videos
        case .screenshots: .screenshots
        default: .images
        }
    }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: shows(.photos, .videos, .screenshots), selection: $photos, maxSelectionCount: 20,
                          selectionBehavior: .ordered, matching: filter, preferredItemEncoding: .current)
            .onChange(of: photos) { _, chosen in
                guard !chosen.isEmpty else { return }
                photos = []
                Task {
                    var items: [FileSender.Item] = []
                    for item in chosen {
                        if let file = try? await item.loadTransferable(type: PickedFile.self) { items.append(.init(name: file.url.lastPathComponent, url: file.url)) }
                    }
                    if items.count < chosen.count { session.show("Some of those couldn’t be read.", symbol: "exclamationmark.triangle") }
                    session.sendFiles(items)
                }
            }
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard let urls = try? result.get() else { return }
                session.sendFiles(urls.compactMap { url in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return PickedFile.copy(url).map { .init(name: url.lastPathComponent, url: $0) }
                })
            }
            .fullScreenCover(isPresented: shows(.camera)) {
                CameraPicker { url in
                    workspace.picking = nil
                    if let url { session.sendFiles([.init(name: url.lastPathComponent, url: url)]) }
                }
                .ignoresSafeArea()
            }
    }
}

struct PickedFile: Transferable {
    var url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            guard let url = copy(received.file) else { throw CocoaError(.fileReadUnknown) }
            return PickedFile(url: url)
        }
    }

    /// Each file gets its own folder, so two with the same name don't collide.
    static func copy(_ source: URL) -> URL? {
        let folder = URL.temporaryDirectory.appending(path: "sending/\(UUID().uuidString)")
        let target = folder.appending(path: source.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
            return target
        } catch { return nil }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var done: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (URL?) -> Void
        init(done: @escaping (URL?) -> Void) { self.done = done }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let movie = info[.mediaURL] as? URL { return done(PickedFile.copy(movie)) }
            guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) else { return done(nil) }
            let stamp = Date().formatted(.iso8601.dateSeparator(.dash).timeSeparator(.omitted).dateTimeSeparator(.space))
            let url = URL.temporaryDirectory.appending(path: "Photo \(stamp.replacingOccurrences(of: "Z", with: "")).jpg")
            done((try? data.write(to: url)) == nil ? nil : url)
        }
    }
}
