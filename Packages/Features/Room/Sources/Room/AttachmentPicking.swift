import AVFoundation
import DesignSystem
import Domain
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Turns what the pickers return into files the upload can read: pictures and videos from the photo library, and
/// documents from the Files app (iCloud Drive, Google Drive, Twake Drive or any other file provider). Each is copied into
/// a temporary folder of the app, so the upload never reads a security-scoped or remote URL.
enum AttachmentLoader {
  static let videoPreviewMaxSide: CGFloat = 720

  struct Loaded: Identifiable {
    var id = UUID()
    let kind: OutgoingAttachment.Kind
    let fileURL: URL
    let mimeType: String?
    let size: Int?
    var isReduced = false
  }

  static func replace(_ edited: Loaded, in items: inout [Loaded]) {
    guard let index = items.firstIndex(where: { $0.id == edited.id }) else {
      return remove(edited)
    }
    let old = items[index]
    items[index] = edited
    remove(old)
  }

  static func remove(_ item: Loaded, from items: inout [Loaded]) {
    remove(item)
    items.removeAll { $0.id == item.id }
  }

  @ImageDecodeWork
  static func editable(_ files: [URL]) -> [URL: Bool] {
    Dictionary(files.map { ($0, PictureEdit.isEditable($0)) }) { first, _ in first }
  }

  static func keepsVideoAsFile(_ types: [UTType]) -> Bool {
    if let primary = types.first, primary.conforms(to: .image), !primary.conforms(to: .movie),
      !primary.conforms(to: .video)
    {
      return false
    }
    return types.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
  }

  static func load(_ item: PhotosPickerItem, in account: URL) async -> Loaded? {
    await load(
      types: item.supportedContentTypes, in: account,
      movieFile: { (try? await item.loadTransferable(type: PickedMovie.self))?.url },
      imageFile: { (try? await item.loadTransferable(type: PickedPicture.self))?.url })
  }

  static func load(
    types: [UTType],
    in account: URL,
    movieFile: @Sendable () async -> URL?,
    imageFile: @Sendable () async -> URL?
  ) async -> Loaded? {
    if keepsVideoAsFile(types) {
      guard let file = await movieFile(),
        let url = adopt(file, named: file.lastPathComponent, in: account)
      else { return nil }
      return video(at: url)
    }
    guard let file = await imageFile() else { return nil }
    let type = AttachmentType.of(contentsOf: file, offered: types)
    let name = "\(UUID().uuidString).\(type.preferredFilenameExtension ?? "jpg")"
    guard let url = adopt(file, named: name, in: account) else { return nil }
    let pixels = ImageDecoding.shownSize(of: url)
    return Loaded(
      kind: .image(width: pixels?.width, height: pixels?.height), fileURL: url,
      mimeType: type.preferredMIMEType ?? "image/jpeg",
      size: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize)
  }

  /// A document the Files app gave, opened with its security scope and copied under its own name.
  static func load(document url: URL, in account: URL) -> Loaded? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let copy = temporaryFile(named: url.lastPathComponent, in: account),
      (try? FileManager.default.copyItem(at: url, to: copy)) != nil
    else { return nil }
    OutgoingFiles.protect(copy)
    let type = AttachmentType.of(file: url)
    let size = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    return Loaded(
      kind: AttachmentType.kind(of: type), fileURL: copy, mimeType: type?.preferredMIMEType,
      size: size)
  }

  /// A picture from the clipboard, written to a temporary JPEG file like a picked one.
  static func load(image: UIImage, in account: URL) -> Loaded? {
    guard let data = image.jpegData(compressionQuality: 0.9),
      let url = write(data, named: "\(UUID().uuidString).jpg", in: account)
    else { return nil }
    return Loaded(
      kind: .image(
        width: Int(image.size.width * image.scale), height: Int(image.size.height * image.scale)),
      fileURL: url, mimeType: "image/jpeg", size: data.count)
  }

  /// A picture or a video the camera took, written to a temporary file like a picked one.
  static func load(camera info: [UIImagePickerController.InfoKey: Any], in account: URL)
    -> Loaded?
  {
    if let movie = info[.mediaURL] as? URL {
      return load(document: movie, in: account)
    }
    guard let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage,
      let data = image.jpegData(compressionQuality: 0.85),
      let url = write(data, named: "\(UUID().uuidString).jpg", in: account)
    else { return nil }
    return Loaded(
      kind: .image(
        width: Int(image.size.width * image.scale), height: Int(image.size.height * image.scale)),
      fileURL: url, mimeType: "image/jpeg", size: data.count)
  }

  /// Removes a copied file once it is uploaded.
  static func remove(_ loaded: Loaded) {
    try? FileManager.default.removeItem(at: loaded.fileURL.deletingLastPathComponent())
  }

  private static func temporaryFile(named name: String, in account: URL) -> URL? {
    (try? OutgoingFiles.newFolder(in: account))?.appending(path: name.isEmpty ? "file" : name)
  }

  private static func write(_ data: Data, named name: String, in account: URL) -> URL? {
    guard let url = temporaryFile(named: name, in: account),
      (try? data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication))
        != nil
    else { return nil }
    return url
  }

  private static func adopt(_ file: URL, named name: String, in account: URL) -> URL? {
    defer {
      let parent = file.deletingLastPathComponent()
      if parent.deletingLastPathComponent().lastPathComponent == stagingName {
        try? FileManager.default.removeItem(at: parent)
      }
    }
    guard let url = temporaryFile(named: name, in: account),
      (try? FileManager.default.moveItem(at: file, to: url)) != nil
    else { return nil }
    OutgoingFiles.protect(url)
    return url
  }

  static let stagingName = OutgoingFiles.stagingName
}

private struct PickedMovie: Transferable {
  let url: URL

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(contentType: .movie) { movie in
      SentTransferredFile(movie.url)
    } importing: { received in
      Self(url: try copyIn(received.file))
    }
  }
}

private struct PickedPicture: Transferable {
  let url: URL

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(contentType: .image) { picture in
      SentTransferredFile(picture.url)
    } importing: { received in
      Self(url: try copyIn(received.file))
    }
  }
}

private func copyIn(_ file: URL) throws -> URL {
  let folder = try OutgoingFiles.newFolder(
    in: OutgoingFiles.stagingDirectory)
  let copy = folder.appending(path: file.lastPathComponent)
  try FileManager.default.copyItem(at: file, to: copy)
  return copy
}

/// The type of a picked file, from which its MIME type, extension and kind of message follow.
enum AttachmentType {
  /// What a picked file is: the first listed type that is a picture or a video, else the first listed type, else
  /// JPEG; for a picture, the format its bytes hold wins (the picker may list a type it did not hand over). A video's
  /// bytes are not read: ImageIO may take a video's container for a HEIF picture.
  static func of(contentsOf url: URL, offered: [UTType]) -> UTType {
    let listed =
      offered.first { $0.conforms(to: .image) || $0.conforms(to: .movie) } ?? offered.first
      ?? .jpeg
    guard !listed.conforms(to: .movie),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier)
    else { return listed }
    return type
  }

  /// A file's type as the file system records it, else as its extension says.
  static func of(file url: URL) -> UTType? {
    (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
      ?? UTType(filenameExtension: url.pathExtension)
  }

  /// The message a file of this type is sent as.
  static func kind(of type: UTType?) -> OutgoingAttachment.Kind {
    guard let type else { return .file }
    if type.conforms(to: .image) { return .image(width: nil, height: nil) }
    if type.conforms(to: .movie) { return .video(width: nil, height: nil, duration: nil) }
    if type.conforms(to: .audio) { return .audio(duration: nil) }
    return .file
  }
}

/// The "+" of the Flutter composer (`chat_actions.dart` `PickerType`): Gallery and Documents. Each picked item is sent
/// on its own, so several pictures arrive together and show as an album.
struct AttachmentButton: View {
  let viewModel: RoomViewModel

  @State private var isGalleryShown = false
  @State private var isDocumentPickerShown = false
  @State private var pickedPhotos: [PhotosPickerItem] = []
  /// What was picked, shown before sending.
  @State private var preview: PickedBatch?
  @State private var isPollShown = false
  @State private var isLocationShown = false
  @State private var isCameraShown = false
  @State private var gifPicker: GifPicker?
  @State private var isStickerPickerShown = false
  @State private var drivePicker: DrivePicker?
  @State private var pasteboard = PasteboardPictures()
  @Environment(\.colorScheme) private var colorScheme

  private func sendPreview(_ picked: [AttachmentLoader.Loaded]) {
    Task {
      let loaded = await viewModel.sendable(picked)
      if !loaded.isEmpty { preview = PickedBatch(items: loaded) }
    }
  }

  var body: some View {
    Menu {
      if CameraPicker.isAvailable {
        Button(localized("Camera"), systemImage: "camera") { isCameraShown = true }
      }
      Button(localized("Gallery"), systemImage: "photo.on.rectangle") { isGalleryShown = true }
      Button(localized("Documents"), systemImage: "paperclip") { isDocumentPickerShown = true }
      if viewModel.driveAvailable {
        Button(localized("Add from Drive"), systemImage: "externaldrive") {
          Task { drivePicker = await viewModel.openDrive(isDark: colorScheme == .dark) }
        }
        .disabled(viewModel.isOpeningDrive)
        .accessibilityIdentifier(A11yIdentifiers.room.addFromDrive)
      }
      Button(localized("Poll"), systemImage: "chart.bar.xaxis") { isPollShown = true }
      Button(localized("Location"), systemImage: "mappin.and.ellipse") { isLocationShown = true }
      if viewModel.gifsAvailable {
        Button(localized("GIF"), systemImage: "photo.stack") {
          gifPicker = viewModel.makeGifPicker()
        }
      }
      if !viewModel.stickerPacks.isEmpty {
        Button(localized("Sticker"), systemImage: "face.smiling") { isStickerPickerShown = true }
      }
      if pasteboard.hasPictures {
        Button(localized("Paste Picture"), systemImage: "doc.on.clipboard") {
          AttachmentDrop.paste(
            UIPasteboard.general.itemProviders, in: viewModel.outgoingDirectory
          ) { sendPreview($0) }
        }
        .accessibilityIdentifier(A11yIdentifiers.room.pastePicture)
      }
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(SysColors.primary)
        .frame(width: 40, height: 40)
        .background(SysColors.surface, in: Circle())
    }
    .accessibilityLabel(localized("Attach"))
    .accessibilityIdentifier(A11yIdentifiers.room.attach)
    .onAppear { pasteboard.follow() }
    .photosPicker(
      isPresented: $isGalleryShown, selection: $pickedPhotos, maxSelectionCount: 10,
      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current
    )
    .onChange(of: pickedPhotos) { _, items in
      guard !items.isEmpty else { return }
      pickedPhotos = []
      Task {
        var loaded: [AttachmentLoader.Loaded] = []
        for item in items {
          if let one = await AttachmentLoader.load(item, in: viewModel.outgoingDirectory) {
            loaded.append(one)
          }
        }
        sendPreview(loaded)
      }
    }
    .fileImporter(
      isPresented: $isDocumentPickerShown, allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) {
      result in
      guard case .success(let urls) = result else { return }
      sendPreview(
        urls.compactMap {
          AttachmentLoader.load(document: $0, in: viewModel.outgoingDirectory)
        })
    }
    .sheet(item: $preview) { batch in
      SendPreviewSheet(items: batch.items, viewModel: viewModel)
    }
    .sheet(isPresented: $isPollShown) {
      CreatePollSheet(viewModel: viewModel)
    }
    .sheet(isPresented: $isLocationShown) {
      ShareLocationSheet(viewModel: viewModel)
    }
    .sheet(isPresented: $isStickerPickerShown) {
      StickerPickerSheet(packs: viewModel.shownStickerPacks, repository: viewModel.media) {
        sticker in
        Task { await viewModel.send(sticker: sticker) }
      }
    }
    .sheet(item: $gifPicker) { picker in
      GifPickerSheet(picker: picker) { gif in
        Task { await viewModel.send(gif: gif) }
      }
    }
    .fullScreenCover(item: $drivePicker) { picker in
      DrivePickerScreen(picker: picker) { outcome in
        guard drivePicker?.id == picker.id else { return }
        drivePicker = nil
        Task { await viewModel.finishDrivePick(outcome) }
      }
    }
    .fullScreenCover(isPresented: $isCameraShown) {
      CameraPicker(folder: viewModel.outgoingDirectory) { loaded in
        isCameraShown = false
        if let loaded { preview = PickedBatch(items: [loaded]) }
      }
      .ignoresSafeArea()
    }
  }
}

/// The system camera, for a picture or a video; it hands back the taken file, or `nil` when cancelled.
struct CameraPicker: UIViewControllerRepresentable {
  let folder: URL
  let onFinish: (AttachmentLoader.Loaded?) -> Void

  static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.mediaTypes =
      UIImagePickerController.availableMediaTypes(for: .camera) ?? ["public.image"]
    picker.videoQuality = .typeHigh
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(folder: folder, onFinish: onFinish) }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate
  {
    let folder: URL
    let onFinish: (AttachmentLoader.Loaded?) -> Void
    init(folder: URL, onFinish: @escaping (AttachmentLoader.Loaded?) -> Void) {
      self.folder = folder
      self.onFinish = onFinish
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      onFinish(AttachmentLoader.load(camera: info, in: folder))
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
  }
}

/// The items one pick returned, shown in the preview.
struct PickedBatch: Identifiable {
  let id = UUID()
  let items: [AttachmentLoader.Loaded]
}

/// What is about to be sent (Flutter `send_media_native_dialog`): pictures and videos large, files as rows, each
/// removable, and one caption for the batch, prefilled with the composer's draft. Cancel deletes the copies and
/// sends nothing.
struct SendPreviewSheet: View {
  let viewModel: RoomViewModel
  @State private var items: [AttachmentLoader.Loaded]
  @State private var caption: String
  @State private var page: UUID?
  @State private var descriptions: [UUID: String] = [:]
  @State private var describing: UUID?
  @State private var descriptionText = ""
  @State private var editing: AttachmentLoader.Loaded?
  @State private var editable: [URL: Bool] = [:]
  @State var quality: MediaQuality
  @State private var estimates: [Int]?
  @State private var limit: Int?
  @Environment(\.dismiss) private var dismiss
  @FocusState private var isCaptionFocused: Bool

  init(items: [AttachmentLoader.Loaded], viewModel: RoomViewModel) {
    self.viewModel = viewModel
    _items = State(initialValue: items)
    _caption = State(initialValue: viewModel.draft)
    _quality = State(initialValue: viewModel.mediaGate.sendQuality)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if items.allSatisfy(\.isVisual) {
          pictures
        } else {
          files
        }
        if items.contains(where: \.isVisual) { qualityBar }
        captionBar
      }
      .background(SysColors.background)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) {
            items.forEach(AttachmentLoader.remove)
            dismiss()
          }
        }
      }
    }
    .presentationDetents(items.allSatisfy(\.isVisual) ? [.large] : [.medium, .large])
    .interactiveDismissDisabled()
    .fullScreenCover(item: $editing) { item in
      PictureEditorScreen(item: item, account: viewModel.outgoingDirectory) {
        AttachmentLoader.replace($0, in: &items)
      }
    }
    .task(id: items.map(\.fileURL)) {
      let files = items.filter(\.isPicture).map(\.fileURL).filter { editable[$0] == nil }
      guard !files.isEmpty else { return }
      editable.merge(await AttachmentLoader.editable(files)) { _, new in new }
    }
    .alert(
      localized("Describe this picture"),
      isPresented: Binding(get: { describing != nil }, set: { if !$0 { describing = nil } })
    ) {
      TextField(localized("Description"), text: $descriptionText, axis: .vertical)
      Button(localized("Cancel"), role: .cancel) {}
      Button(localized("Save")) {
        if let id = describing { descriptions[id] = descriptionText }
      }
    } message: {
      Text(
        localized("People who use a screen reader hear it. It is sent as the picture's caption."))
    }
  }

  private func describeButton(_ item: AttachmentLoader.Loaded) -> some View {
    let isDescribed = !(descriptions[item.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    return Button {
      descriptionText = descriptions[item.id] ?? ""
      describing = item.id
    } label: {
      Label(localized("ALT"), systemImage: isDescribed ? "checkmark" : "text.below.photo")
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6), in: Capsule())
    }
    .accessibilityLabel(
      isDescribed ? localized("Edit the description") : localized("Add a description")
    )
    .padding(12)
  }

  private func editButton(_ item: AttachmentLoader.Loaded) -> some View {
    Button {
      editing = item
    } label: {
      Label(localized("Edit"), systemImage: "crop.rotate")
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6), in: Capsule())
    }
    .accessibilityLabel(localized("Edit picture"))
    .padding(12)
  }

  private var title: String {
    let count = items.count
    if items.allSatisfy(\.isVisual) {
      return localized("\(count) items")
    }
    return localized("\(count) files")
  }

  /// Pictures and videos, one per page, with the others as a strip of thumbnails to jump to or remove.
  private var pictures: some View {
    VStack(spacing: 12) {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(items) { item in
            LocalPreview(item: item)
              .overlay(alignment: .bottomLeading) {
                if case .image = item.kind { describeButton(item) }
              }
              .overlay(alignment: .bottomTrailing) {
                if editable[item.fileURL] == true { editButton(item) }
              }
              .containerRelativeFrame([.horizontal, .vertical])
              .id(item.id)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.paging)
      .scrollIndicators(.hidden)
      .scrollPosition(id: $page)
      if items.count > 1 {
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(items) { item in
              Button {
                withAnimation { page = item.id }
              } label: {
                LocalPreview(item: item)
                  .frame(width: 56, height: 56)
                  .clipShape(.rect(cornerRadius: 8))
                  .overlay {
                    RoundedRectangle(cornerRadius: 8)
                      .stroke(SysColors.primary, lineWidth: page == item.id ? 2 : 0)
                  }
              }
              .buttonStyle(.plain)
              .overlay(alignment: .topTrailing) { removeButton(item).offset(x: 6, y: -6) }
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 6)
        }
        .scrollIndicators(.hidden)
      }
    }
    .onAppear { page = items.first?.id }
  }

  private var files: some View {
    List {
      ForEach(items) { item in
        HStack(spacing: 12) {
          ZStack {
            RoundedRectangle(cornerRadius: 8).fill(SysColors.primary.opacity(0.12))
            Image(systemName: item.isVisual ? "photo" : "doc.fill")
              .foregroundStyle(SysColors.primary)
          }
          .frame(width: 40, height: 40)
          VStack(alignment: .leading, spacing: 2) {
            Text(item.fileURL.lastPathComponent).lineLimit(2)
            if let size = RoomViewModel.sizeText(item.size) {
              Text(size).font(.footnote).foregroundStyle(SysColors.textSecondary)
            }
          }
          if editable[item.fileURL] == true {
            Spacer()
            Button(localized("Edit picture"), systemImage: "crop.rotate") { editing = item }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
          }
        }
        .swipeActions {
          Button(localized("Remove"), systemImage: "trash", role: .destructive) { remove(item) }
        }
      }
    }
  }

  private func removeButton(_ item: AttachmentLoader.Loaded) -> some View {
    Button {
      remove(item)
    } label: {
      Image(systemName: "xmark.circle.fill")
        .symbolRenderingMode(.palette)
        .foregroundStyle(.white, .black.opacity(0.6))
        .font(.system(size: 18))
    }
    .accessibilityLabel(localized("Remove"))
  }

  private func remove(_ item: AttachmentLoader.Loaded) {
    withAnimation { AttachmentLoader.remove(item, from: &items) }
    if items.isEmpty {
      dismiss()
    } else if page == item.id {
      page = items.first?.id
    }
  }

  private var qualityBar: some View {
    VStack(spacing: 6) {
      Picker(localized("Media quality"), selection: $quality) {
        Text(localized("Optimised")).tag(MediaQuality.optimised)
        Text(localized("Original")).tag(MediaQuality.original)
      }
      .pickerStyle(.segmented)
      if let size = RoomViewModel.sizeText(estimates?.reduce(0, +)) {
        Text(localized("Estimated size: \(size)"))
          .font(.footnote)
          .foregroundStyle(SysColors.textSecondary)
      }
      if quality == .original, items.contains(where: \.isReduced) {
        Text(localized("Edited pictures are reduced to 16.7 megapixels."))
          .font(.footnote)
          .foregroundStyle(SysColors.textSecondary)
          .multilineTextAlignment(.center)
      }
      if let limit, Self.offersOptimised(items, quality: quality, limit: limit) {
        let size = RoomViewModel.sizeText(limit) ?? localized("\(limit) bytes")
        Text(localized("This is larger than the server allows (\(size))."))
          .font(.footnote)
          .foregroundStyle(SysColors.textSecondary)
          .multilineTextAlignment(.center)
        Button(localized("Send it optimised")) { quality = .optimised }
          .font(.footnote.weight(.semibold))
      }
      if let limit, let estimates,
        Self.staysTooLarge(estimates, quality: quality, limit: limit)
      {
        let size = RoomViewModel.sizeText(limit) ?? localized("\(limit) bytes")
        Text(localized("Even optimised, this may be larger than the server allows (\(size))."))
          .font(.footnote)
          .foregroundStyle(SysColors.textSecondary)
          .multilineTextAlignment(.center)
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
    .task { limit = await viewModel.media.maxUploadSize() }
    .task(id: EstimateKey(files: items.map(\.fileURL), quality: quality)) {
      estimates = nil
      let sizes = await Self.estimates(items, quality: quality)
      guard !Task.isCancelled else { return }
      estimates = sizes
    }
  }

  private struct EstimateKey: Equatable {
    let files: [URL]
    let quality: MediaQuality
  }

  static func offersOptimised(
    _ items: [AttachmentLoader.Loaded], quality: MediaQuality, limit: Int
  ) -> Bool {
    quality == .original && items.contains { $0.isVisual && ($0.size ?? 0) > limit }
  }

  static func staysTooLarge(_ sizes: [Int], quality: MediaQuality, limit: Int) -> Bool {
    quality == .optimised && sizes.contains { $0 > limit }
  }

  static func estimates(
    _ items: [AttachmentLoader.Loaded], quality: MediaQuality
  ) async -> [Int]? {
    var sizes: [Int] = []
    for item in items {
      let size =
        quality == .original
        ? item.size
        : await MediaPreparer.estimatedSize(of: item.fileURL, kind: item.kind, size: item.size)
      guard let size else { return nil }
      sizes.append(size)
    }
    return sizes
  }

  private var captionBar: some View {
    HStack(alignment: .bottom, spacing: 10) {
      TextField(localized("Add a caption…"), text: $caption, axis: .vertical)
        .lineLimit(1...4)
        .accessibilityIdentifier(A11yIdentifiers.room.attachmentCaption)
        .focused($isCaptionFocused)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SysColors.surface, in: .rect(cornerRadius: 20))
      Button {
        let batch = items
        let text = caption
        let described = descriptions
        let chosen = quality
        dismiss()
        Task {
          await viewModel.send(
            batch: batch, caption: text, descriptions: described, quality: chosen)
        }
      } label: {
        Image(systemName: "arrow.up")
          .font(.system(size: 18, weight: .bold))
          .foregroundStyle(.white)
          .frame(width: 40, height: 40)
          .background(SysColors.primary, in: Circle())
      }
      .accessibilityLabel(localized("Send"))
      .accessibilityIdentifier(A11yIdentifiers.room.sendAttachments)
      .disabled(items.isEmpty)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.bar)
  }
}

/// A picked picture, or a video's first frame, read from its local copy.
private struct LocalPreview: View {
  let item: AttachmentLoader.Loaded
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Color.black.opacity(0.04)
      if let image {
        Image(uiImage: image).resizable().scaledToFit()
      } else {
        ProgressView()
      }
      if case .video = item.kind {
        Image(systemName: "play.circle.fill")
          .font(.system(size: 36))
          .foregroundStyle(.white.opacity(0.9))
          .shadow(radius: 3)
      }
    }
    .task(id: item.fileURL) { image = await item.previewImage() }
  }
}

extension AttachmentLoader.Loaded {
  /// A picture or a video.
  var isVisual: Bool {
    switch kind {
    case .image, .video: true
    default: false
    }
  }

  var isPicture: Bool {
    if case .image = kind { true } else { false }
  }

  func edited(_ steps: [PictureEdit.Step], in account: URL) async throws -> Self {
    let output = try await PictureEdit.write(steps, editing: fileURL, in: account)
    return Self(
      id: id, kind: .image(width: output.width, height: output.height), fileURL: output.url,
      mimeType: output.type.preferredMIMEType, size: output.size,
      isReduced: isReduced || output.isReduced)
  }

  /// The picture itself, or a video's first frame.
  func previewImage() async -> UIImage? {
    switch kind {
    case .image:
      return ImageDecoding.thumbnail(
        contentsOf: fileURL, maxPixelSize: ImageDecoding.viewerNeighborMaxPixelSize)
    case .video:
      return await AttachmentLoader.videoPreview(at: fileURL)
    default:
      return nil
    }
  }
}

extension AttachmentLoader {
  static func video(at url: URL) -> Loaded {
    let type = AttachmentType.of(file: url) ?? .mpeg4Movie
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
    return Loaded(
      kind: .video(width: nil, height: nil, duration: nil), fileURL: url,
      mimeType: type.preferredMIMEType, size: size)
  }

  static func videoPreview(at url: URL) async -> UIImage? {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: videoPreviewMaxSide, height: videoPreviewMaxSide)
    guard let frame = try? await generator.image(at: .zero).image else { return nil }
    return UIImage(cgImage: frame)
  }
}

/// "Alice is typing…" with three dots that bounce in turn, as iMessage and Telegram show it.
struct TypingIndicator: View {
  let text: String

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 4) {
        ForEach(0..<3, id: \.self) { index in
          Circle()
            .fill(SysColors.textSecondary)
            .frame(width: 6, height: 6)
            .phaseAnimator([0.0, 1.0]) { dot, phase in
              dot.offset(y: phase == 1 ? -3 : 0).opacity(phase == 1 ? 1 : 0.4)
            } animation: { _ in
              .easeInOut(duration: 0.45).delay(Double(index) * 0.15)
            }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(SurfaceColors.incomingBubble, in: TwakeBubbleShape(isOwn: false))
      .shadow(color: .black.opacity(0.08), radius: 1)
      Text(text)
        .textStyle(TextStyles.bodySmall)
        .foregroundStyle(SysColors.textSecondary)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }
}
