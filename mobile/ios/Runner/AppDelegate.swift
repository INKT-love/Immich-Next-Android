import CryptoKit
import Flutter
import native_video_player
import Network
import Photos
import UIKit
import UniformTypeIdentifiers

private final class AlbumFolderChannel: NSObject, UIDocumentPickerDelegate {
  private let channel: FlutterMethodChannel
  private let io = DispatchQueue(label: "app.immich.album-folder")
  private weak var controller: UIViewController?
  private var selection: FlutterResult?
  private var root: URL?
  private var directory: URL?
  private var gallery: PHAssetCollection?
  private static let locationKey = "immich.album.downloadFolder"

  init(messenger: FlutterBinaryMessenger, controller: UIViewController?) {
    channel = FlutterMethodChannel(name: "app.immich/album_folder", binaryMessenger: messenger)
    self.controller = controller
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(code: "folder", message: "Download location unavailable", details: nil))
        return
      }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "downloadLocation":
      result(UserDefaults.standard.dictionary(forKey: Self.locationKey)?["name"])
    case "useGallery":
      UserDefaults.standard.removeObject(forKey: Self.locationKey)
      result(nil)
    case "chooseDownloadFolder":
      var presenter = controller ?? UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        .first { $0.isKeyWindow }?.rootViewController
      while let presented = presenter?.presentedViewController { presenter = presented }
      guard selection == nil, let presenter else {
        result(FlutterError(code: "folder", message: "Folder picker unavailable", details: nil))
        return
      }
      selection = result
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      picker.delegate = self
      presenter.present(picker, animated: true)
    case "openDestination":
      guard let args = call.arguments as? [String: String], let key = args["key"], let name = args["name"],
            !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
        result(FlutterError(code: "folder", message: "Invalid album name", details: nil))
        return
      }
      if let entry = UserDefaults.standard.dictionary(forKey: Self.locationKey),
         let bookmark = entry["bookmark"] as? Data {
        run(result, errorCode: "download_folder") { try self.openFolder(bookmark, key: key, name: name) }
      } else {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
          if status == .authorized {
            self.run(result) { try self.openGallery(key: key, name: name) }
          } else {
            DispatchQueue.main.async {
              result(FlutterError(code: "photos_permission", message: "Full photo access required", details: nil))
            }
          }
        }
      }
    case "existing":
      run(result) {
        guard let values = call.arguments as? [String: Any] else { throw CocoaError(.fileReadUnknown) }
        let expected = Set(values.keys)
        if expected.isEmpty { return [] as [String] }
        if let album = self.gallery { return try self.existingPhotoChecksums(album, expected: expected) }
        guard let directory = self.directory else { throw CocoaError(.fileReadNoSuchFile) }
        let sizes = Set(values.values.compactMap { $0 as? Int })
        let unknownSize = values.values.contains { $0 is NSNull }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        var matching = Set<String>()
        for file in files {
          if file.lastPathComponent.hasPrefix(".immich-"), file.pathExtension == "part" { continue }
          let info = try file.resourceValues(forKeys: keys)
          guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
          if let size = info.fileSize, size <= 0 || (!unknownSize && !sizes.contains(size)) { continue }
          let checksum = try self.digest(file)
          if expected.contains(checksum) { matching.insert(checksum) }
        }
        return Array(matching)
      }
    case "save":
      run(result) {
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String,
              let name = args["name"] as? String, let suffix = args["suffix"] as? String else {
          throw CocoaError(.fileWriteInvalidFileName)
        }
        let local = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
        guard local.path.hasPrefix(tmp.path + "/") || (caches.map { local.path.hasPrefix($0.path + "/") } ?? false),
              !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
          throw CocoaError(.fileWriteInvalidFileName)
        }
        if let album = self.gallery {
          let date = (args["date"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
          try self.saveToGallery(local, name: name, video: args["type"] as? String == "VIDEO", date: date, album: album)
        } else if let directory = self.directory {
          try self.saveToFolder(local, name: name, suffix: suffix, directory: directory)
        } else {
          throw CocoaError(.fileWriteUnknown)
        }
        return nil
      }
    case "close":
      run(result) {
        self.root?.stopAccessingSecurityScopedResource()
        self.root = nil
        self.directory = nil
        self.gallery = nil
        return nil
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = selection
    selection = nil
    result?(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = selection, let parent = urls.first else {
      documentPickerWasCancelled(controller)
      return
    }
    selection = nil
    run(result) {
      guard parent.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
      defer { parent.stopAccessingSecurityScopedResource() }
      try self.checkDirectory(parent)
      try self.rememberFolder(parent)
      return parent.lastPathComponent
    }
  }

  private func rememberFolder(_ parent: URL) throws {
    let bookmark = try parent.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    UserDefaults.standard.set(["bookmark": bookmark, "name": parent.lastPathComponent], forKey: Self.locationKey)
  }

  private func openFolder(_ bookmark: Data, key: String, name: String) throws -> String {
    var stale = false
    let parent = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
    guard parent.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
    do {
      try checkDirectory(parent)
      if stale { try rememberFolder(parent) }
      let storageKey = "immich.album.folderName." + key + "." + parent.path
      let previous = UserDefaults.standard.string(forKey: storageKey)
      let library = parent.appendingPathComponent("Immich Downloads", isDirectory: true)
      var folder = library.appendingPathComponent(previous ?? name, isDirectory: true)
      if previous == nil, let legacy = UserDefaults.standard.dictionary(forKey: "immich.album.folder." + key),
         let data = legacy["bookmark"] as? Data, let components = legacy["path"] as? [String] {
        var oldStale = false
        if let old = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &oldStale),
           old.standardizedFileURL == parent.standardizedFileURL {
          let existing = components.reduce(parent) { $0.appendingPathComponent($1, isDirectory: true) }
          if (try? checkDirectory(existing)) != nil { folder = existing }
        }
      }
      if folder.deletingLastPathComponent().standardizedFileURL == library.standardizedFileURL {
        if !FileManager.default.fileExists(atPath: library.path) {
          try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
        }
        try checkDirectory(library)
        if !FileManager.default.fileExists(atPath: folder.path) {
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        UserDefaults.standard.set(folder.lastPathComponent, forKey: storageKey)
      }
      try checkDirectory(folder)
      root = parent
      directory = folder
      gallery = nil
      return folder.lastPathComponent
    } catch {
      parent.stopAccessingSecurityScopedResource()
      throw error
    }
  }

  private func checkDirectory(_ url: URL) throws {
    let properties = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard properties.isDirectory == true, properties.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
  }

  private func openGallery(key: String, name: String) throws -> String {
    let binding = "immich.album.photos." + key
    if let known = UserDefaults.standard.string(forKey: binding),
       let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [known], options: nil).firstObject {
      gallery = album
      return album.localizedTitle ?? name
    }
    var identifier: String?
    try PHPhotoLibrary.shared().performChangesAndWait {
      identifier = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
        .placeholderForCreatedAssetCollection.localIdentifier
    }
    guard let identifier,
          let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil).firstObject else {
      throw CocoaError(.fileWriteUnknown)
    }
    UserDefaults.standard.set(identifier, forKey: binding)
    gallery = album
    return album.localizedTitle ?? name
  }

  private func existingPhotoChecksums(_ album: PHAssetCollection, expected: Set<String>) throws -> [String] {
    let assets = PHAsset.fetchAssets(in: album, options: nil)
    var matching = Set<String>()
    for index in 0..<assets.count {
      let resources = PHAssetResource.assetResources(for: assets.object(at: index))
      for resource in resources where resource.type == .photo || resource.type == .video || resource.type == .pairedVideo {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let done = DispatchSemaphore(value: 0)
        var hash = Insecure.SHA1()
        var failed = false
        PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: {
          hash.update(data: $0)
        }, completionHandler: {
          failed = $0 != nil
          done.signal()
        })
        done.wait()
        if failed { throw CocoaError(.fileReadUnknown) }
        let checksum = Data(hash.finalize()).base64EncodedString()
        if expected.contains(checksum) { matching.insert(checksum) }
        if matching == expected { return Array(matching) }
      }
    }
    return Array(matching)
  }

  private func saveToGallery(_ local: URL, name: String, video: Bool, date: Date?, album: PHAssetCollection) throws {
    var added = false
    try PHPhotoLibrary.shared().performChangesAndWait {
      guard let collection = PHAssetCollectionChangeRequest(for: album) else { return }
      let asset = PHAssetCreationRequest.forAsset()
      asset.creationDate = date
      let options = PHAssetResourceCreationOptions()
      options.originalFilename = name
      if let uti = UTType(filenameExtension: (name as NSString).pathExtension) {
        options.uniformTypeIdentifier = uti.identifier
      }
      asset.addResource(with: video ? .video : .photo, fileURL: local, options: options)
      if let placeholder = asset.placeholderForCreatedAsset {
        collection.addAssets([placeholder] as NSArray)
        added = true
      }
    }
    if !added { throw CocoaError(.fileWriteUnknown) }
  }

  private func run(_ result: @escaping FlutterResult, errorCode: String = "folder", _ task: @escaping () throws -> Any?) {
    io.async {
      do {
        let output = try task()
        DispatchQueue.main.async { result(output) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: errorCode, message: "Could not access download location", details: nil))
        }
      }
    }
  }

  private func digest(_ file: URL) throws -> String {
    let stream = try FileHandle(forReadingFrom: file)
    defer { try? stream.close() }
    var hash = Insecure.SHA1()
    while let data = try stream.read(upToCount: 128 * 1024), !data.isEmpty { hash.update(data: data) }
    return Data(hash.finalize()).base64EncodedString()
  }

  private func saveToFolder(_ source: URL, name: String, suffix: String, directory: URL) throws {
    let manager = FileManager.default
    let names = Set(try manager.contentsOfDirectory(atPath: directory.path).map { $0.lowercased() })
    let path = name as NSString
    let ext = path.pathExtension.isEmpty ? "" : "." + path.pathExtension
    let stem = path.deletingPathExtension
    var candidate = name
    var counter = 0
    while names.contains(candidate.lowercased()) {
      let index = counter == 0 ? suffix : "\(suffix)-\(counter)"
      candidate = "\(stem) (\(index))\(ext)"
      counter += 1
    }
    let destination = directory.appendingPathComponent(candidate)
    let temporary = directory.appendingPathComponent(".immich-\(UUID().uuidString).part")
    defer { if manager.fileExists(atPath: temporary.path) { try? manager.removeItem(at: temporary) } }
    try manager.copyItem(at: source, to: temporary)
    try manager.moveItem(at: temporary, to: destination)
  }
}


private final class LanDiscoveryChannel {
  private var channel: FlutterMethodChannel?
  private var browser: NWBrowser?
  private var deadline: DispatchWorkItem?
  private var result: FlutterResult?
  private var services: [String: NWConnection] = [:]
  private var found: [String: [String: String]] = [:]

  init(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.immich/lan_discovery", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "discover": self.start(result)
      case "stop": self.finish(); result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func start(_ callback: @escaping FlutterResult) {
    guard result == nil else { callback([[String: String]]()); return }
    result = callback
    let parameters = NWParameters.tcp
    parameters.includePeerToPeer = false
    let scan = NWBrowser(for: .bonjour(type: "_immich._tcp", domain: "local."), using: parameters)
    scan.stateUpdateHandler = { [weak self, weak scan] state in
      guard let self, self.browser === scan else { return }
      if case .failed = state { self.finish(error: true) }
    }
    scan.browseResultsChangedHandler = { [weak self, weak scan] results, _ in
      guard let self, self.browser === scan else { return }
      for item in results.prefix(12) {
        guard case let .service(name, _, _, _) = item.endpoint else { continue }
        if self.services[name] == nil { self.resolve(item.endpoint, name: name) }
      }
    }
    browser = scan
    let deadline = DispatchWorkItem { [weak self] in self?.finish() }
    self.deadline = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: deadline)
    scan.start(queue: .main)
  }

  private func resolve(_ endpoint: NWEndpoint, name: String) {
    let connection = NWConnection(to: endpoint, using: .tcp)
    services[name] = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let self, let connection, self.services[name] === connection, case .ready = state else { return }
      if case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint, case let .ipv4(address) = host {
        let url = "http://\(address):\(port.rawValue)"
        self.found[url] = ["name": name, "url": url]
      }
      connection.cancel()
    }
    connection.start(queue: .main)
  }

  private func finish(error: Bool = false) {
    let callback = result
    result = nil
    deadline?.cancel()
    deadline = nil
    browser?.cancel()
    browser = nil
    for connection in services.values { connection.cancel() }
    services.removeAll()
    let servers = Array(found.values)
    found.removeAll()
    if error {
      callback?(FlutterError(code: "lan_discovery", message: "Could not search the local network", details: nil))
    } else {
      callback?(servers)
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var albumFolder: AlbumFolderChannel?
  private var lanDiscovery: LanDiscoveryChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Required for flutter_local_notification
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    }

    SwiftNativeVideoPlayerPlugin.cookieStorage = URLSessionManager.cookieStorage
    URLSessionManager.patchBackgroundDownloader()
    BackgroundWorkerApiImpl.registerBackgroundWorkers()

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    albumFolder = AlbumFolderChannel(messenger: messenger, controller: nil)
    lanDiscovery = LanDiscoveryChannel(messenger: messenger)
    AppDelegate.registerPlugins(with: engineBridge.pluginRegistry, messenger: messenger)
    PasskeyHostApiSetup.setUp(binaryMessenger: messenger, api: PasskeyHostApiImpl())
  }

  public static func registerPlugins(with registry: FlutterPluginRegistry, messenger: FlutterBinaryMessenger) {
    NativeSyncApiImpl.register(with: registry.registrar(forPlugin: NativeSyncApiImpl.name)!)
    PermissionApiSetup.setUp(binaryMessenger: messenger, api: PermissionApiImpl())
    LocalImageApiSetup.setUp(binaryMessenger: messenger, api: LocalImageApiImpl())
    RemoteImageApiSetup.setUp(binaryMessenger: messenger, api: RemoteImageApiImpl())
    BackgroundWorkerFgHostApiSetup.setUp(binaryMessenger: messenger, api: BackgroundWorkerApiImpl())
    ConnectivityApiSetup.setUp(binaryMessenger: messenger, api: ConnectivityApiImpl())
    NetworkApiSetup.setUp(binaryMessenger: messenger, api: NetworkApiImpl())
  }

  public static func cancelPlugins(with engine: FlutterEngine) {
    (engine.valuePublished(byPlugin: NativeSyncApiImpl.name) as? NativeSyncApiImpl)?.detachFromEngine()
  }
}
