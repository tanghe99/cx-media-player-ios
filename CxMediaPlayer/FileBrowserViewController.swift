import UIKit
import UniformTypeIdentifiers
import AVFoundation

final class FileBrowserViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UIDocumentPickerDelegate {

    static func documentsDirectory() -> URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let collectionView: UICollectionView
    private let refreshControl = UIRefreshControl()
    private var entries: [FileEntry] = []
    private var rawEntries: [FileEntry] = []
    private let localDirectory: URL?
    private let client: WebDAVClient?
    private let webdavPath: String
    private let displayName: String
    private var isLoading = false
    private var settings: FileViewSettings
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private var thumbnailInFlight = Set<String>()
    private var reloadToken = 0
    private var lastLayoutWidth: CGFloat = 0
    private var lastLayoutMode: FileViewMode?

    init(localDirectory: URL) {
        self.localDirectory = localDirectory
        self.client = nil
        self.webdavPath = ""
        self.displayName = localDirectory.lastPathComponent
        self.settings = FileViewSettings.load()
        self.collectionView = FileBrowserViewController.makeCollectionView()
        super.init(nibName: nil, bundle: nil)
        let name = localDirectory.lastPathComponent
        self.title = name.isEmpty ? "文件" : name
    }

    init(client: WebDAVClient, path: String, displayName: String = "WebDAV") {
        self.localDirectory = nil
        self.client = client
        self.webdavPath = path
        self.displayName = displayName
        self.settings = FileViewSettings.load()
        self.collectionView = FileBrowserViewController.makeCollectionView()
        super.init(nibName: nil, bundle: nil)
        if path.isEmpty {
            self.title = displayName.isEmpty ? "WebDAV" : displayName
        } else {
            let last = path.split(separator: "/").last.map(String.init)
            self.title = last?.removingPercentEncoding ?? displayName
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .systemBackground
        view.alwaysBounceVertical = true
        view.register(FileEntryCell.self, forCellWithReuseIdentifier: "FileEntryCell")
        return view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        // iPhone Air / A19 Pro 可缓存更多缩略图，滚动列表不重复抽帧
        thumbnailCache.countLimit = DeviceProfile.isHighPerformance ? 240 : 120
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.dataSource = self
        collectionView.delegate = self
        refreshControl.addTarget(self, action: #selector(reloadData), for: .valueChanged)
        collectionView.refreshControl = refreshControl
        view.addSubview(collectionView)

        if client == nil {
            let webdavItem = UIBarButtonItem(image: UIImage(systemName: "globe"), style: .plain, target: self, action: #selector(connectWebDAVTapped))
            webdavItem.accessibilityLabel = "WebDAV"
            let importItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(importTapped))
            let viewItem = UIBarButtonItem(image: viewOptionsImage(), style: .plain, target: self, action: #selector(viewOptionsTapped))
            viewItem.accessibilityLabel = "排列"
            navigationItem.rightBarButtonItems = [importItem, webdavItem, viewItem]
        } else {
            let viewItem = UIBarButtonItem(image: viewOptionsImage(), style: .plain, target: self, action: #selector(viewOptionsTapped))
            viewItem.accessibilityLabel = "排列"
            let addFolderItem = UIBarButtonItem(image: UIImage(systemName: "folder.badge.plus"),
                                                style: .plain, target: self, action: #selector(createFolderTapped))
            addFolderItem.accessibilityLabel = "新建文件夹"
            navigationItem.rightBarButtonItems = [addFolderItem, viewItem]
        }
        reloadData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = collectionView.bounds.width
        if width != lastLayoutWidth || lastLayoutMode != settings.viewMode {
            lastLayoutWidth = width
            lastLayoutMode = settings.viewMode
            updateLayout()
        }
    }

    // MARK: - View options

    private func viewOptionsImage() -> UIImage? {
        let symbol: String
        switch settings.viewMode {
        case .grid:
            symbol = "square.grid.2x2"
        case .list:
            symbol = "list.bullet"
        case .compact:
            symbol = "text.justify"
        }
        return UIImage(systemName: symbol)
    }

    @objc private func viewOptionsTapped() {
        let vc = FileViewOptionsViewController(settings: settings)
        vc.onDone = { [weak self] newSettings in
            guard let self = self else { return }
            self.settings = newSettings
            if newSettings.applyToAllFolders {
                newSettings.save()
            }
            self.applySettings()
        }
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true, completion: nil)
    }

    private func applySettings() {
        entries = settings.process(rawEntries)
        lastLayoutMode = nil
        updateLayout()
        collectionView.reloadData()
    }

    private func updateLayout() {
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let width = collectionView.bounds.width > 0 ? collectionView.bounds.width : view.bounds.width
        switch settings.viewMode {
        case .grid:
            // 小图 / 大图：小图排更多列，大图缩少列数
            let columns: CGFloat
            if width > 600 {
                columns = settings.largeThumbnails ? 4 : 6
            } else {
                columns = settings.largeThumbnails ? 3 : 4
            }
            let spacing: CGFloat = settings.largeThumbnails ? 8 : 6
            let inset: CGFloat = 8
            let itemWidth = floor((width - inset * 2 - spacing * (columns - 1)) / columns)
            let itemHeight = max(60, itemWidth) + (settings.hideFileName ? 4 : 24)
            layout.itemSize = CGSize(width: max(60, itemWidth), height: itemHeight)
            layout.minimumInteritemSpacing = spacing
            layout.minimumLineSpacing = 14
            layout.sectionInset = UIEdgeInsets(top: 10, left: inset, bottom: 16, right: inset)
        case .list:
            layout.itemSize = CGSize(width: max(1, width), height: 64)
            layout.minimumInteritemSpacing = 0
            layout.minimumLineSpacing = 0
            layout.sectionInset = .zero
        case .compact:
            layout.itemSize = CGSize(width: max(1, width), height: 44)
            layout.minimumInteritemSpacing = 0
            layout.minimumLineSpacing = 0
            layout.sectionInset = .zero
        }
        layout.invalidateLayout()
    }

    // MARK: - Data loading

    @objc private func reloadData() {
        reloadToken += 1
        thumbnailInFlight.removeAll()
        if let client = client {
            guard !isLoading else { return }
            isLoading = true
            client.list(path: webdavPath) { [weak self] result in
                guard let self = self else { return }
                self.isLoading = false
                self.refreshControl.endRefreshing()
                switch result {
                case .success(let davEntries):
                    let headers = client.authHeaders
                    var list: [FileEntry] = []
                    for entry in davEntries {
                        let path = self.webdavPath.isEmpty ? entry.name : self.webdavPath + "/" + entry.name
                        let kind = entry.isDirectory ? nil : MediaTypes.kind(forName: entry.name)
                        let remote = entry.isDirectory ? nil : client.url(forPath: path)
                        list.append(FileEntry(name: entry.name, isDirectory: entry.isDirectory,
                                              size: entry.size, kind: kind, localURL: nil,
                                              remoteURL: remote, headers: headers,
                                              modified: entry.modified))
                    }
                    self.rawEntries = list
                    self.applySettings()
                case .failure(let error):
                    self.rawEntries = []
                    self.entries = []
                    self.collectionView.reloadData()
                    self.presentError(error.localizedDescription)
                }
            }
            return
        }

        guard let directory = localDirectory else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let fileManager = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
            let urls = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [])) ?? []
            var list: [FileEntry] = []
            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory ?? false
                let size = Int64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate
                let name = url.lastPathComponent
                list.append(FileEntry(
                    name: name,
                    isDirectory: isDirectory,
                    size: size,
                    kind: isDirectory ? nil : MediaTypes.kind(forName: name),
                    localURL: isDirectory ? nil : url,
                    remoteURL: nil,
                    headers: [:],
                    modified: modified
                ))
            }
            DispatchQueue.main.async {
                self.refreshControl.endRefreshing()
                self.rawEntries = list
                self.applySettings()
            }
        }
    }

    // MARK: - Collection view

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return entries.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "FileEntryCell", for: indexPath) as! FileEntryCell
        let entry = entries[indexPath.row]
        var image: UIImage?
        if settings.showThumbnails, entry.kind == .image || entry.kind == .video {
            let key = thumbnailKey(for: entry)
            image = thumbnailCache.object(forKey: key as NSString)
            if image == nil {
                loadThumbnail(for: entry, key: key)
            }
        }
        cell.configure(entry: entry, image: image, settings: settings)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let entry = entries[indexPath.row]
        if entry.isDirectory {
            if let client = client {
                let path = webdavPath.isEmpty ? entry.name : webdavPath + "/" + entry.name
                navigationController?.pushViewController(
                    FileBrowserViewController(client: client, path: path, displayName: displayName),
                    animated: true)
            } else if let directory = localDirectory {
                let next = directory.appendingPathComponent(entry.name, isDirectory: true)
                navigationController?.pushViewController(FileBrowserViewController(localDirectory: next), animated: true)
            }
            return
        }
        guard entry.kind != nil else {
            let alert = UIAlertController(title: entry.name, message: "暂不支持预览此类型文件", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let media = entries.compactMap { $0.mediaItem() }
        guard let start = media.firstIndex(where: { $0.name == entry.name }) else { return }
        let player = MediaPlayerViewController(items: media, startIndex: start)
        navigationController?.pushViewController(player, animated: true)
    }

    // MARK: - Thumbnails

    private func thumbnailKey(for entry: FileEntry) -> String {
        let base: String
        if let local = entry.localURL {
            base = "file:" + local.path
        } else if let remote = entry.remoteURL {
            base = "remote:" + remote.absoluteString
        } else {
            base = "none:" + entry.name
        }
        return base + "|" + (settings.largeThumbnails ? "L" : "S")
    }

    private func loadThumbnail(for entry: FileEntry, key: String) {
        guard let kind = entry.kind else { return }
        guard !thumbnailInFlight.contains(key) else { return }
        thumbnailInFlight.insert(key)
        let dimension: CGFloat = settings.largeThumbnails ? 360 : 160
        let token = reloadToken
        let finish: (UIImage?) -> Void = { [weak self] image in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.thumbnailInFlight.remove(key)
                guard let image = image else { return }
                self.thumbnailCache.setObject(image, forKey: key as NSString)
                guard token == self.reloadToken else { return }
                if let index = self.entries.firstIndex(where: { self.thumbnailKey(for: $0) == key }) {
                    self.collectionView.reloadItems(at: [IndexPath(item: index, section: 0)])
                }
            }
        }
        if kind == .video {
            // 4K WebM/VP9/AV1 等 AVFoundation 不支持的容器直接走 VLC 快照，
            // 省掉一次注定失败的 AVAssetImageGenerator 解析等待
            if MediaTypes.requiresVLC(forName: entry.name),
               let remote = entry.remoteURL,
               let scheme = remote.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                VLCThumbnailGenerator.shared.thumbnail(remoteURL: remote,
                                                      headers: entry.headers,
                                                      maxDimension: dimension,
                                                      completion: finish)
                return
            }
            // 其余视频：本地直接抽帧，远程通过边下边播的 ResourceLoader 抽取首帧；
            // 抽帧失败（4K HEVC 10-bit 等）再回退到 VLC 首帧快照
            VideoThumbnails.load(entry: entry, maxDimension: dimension) { [weak self] image in
                if let image = image { finish(image); return }
                guard let self = self,
                      let remote = entry.remoteURL,
                      let scheme = remote.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                    finish(nil); return
                }
                VLCThumbnailGenerator.shared.thumbnail(remoteURL: remote,
                                                       headers: entry.headers,
                                                       maxDimension: dimension,
                                                       completion: finish)
            }
            return
        }
        guard let item = entry.mediaItem() else { finish(nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let image: UIImage?
            if let local = item.localURL {
                image = ImageLoader.loadThumbnail(localURL: local, maxDimension: dimension)
            } else {
                image = ImageLoader.load(item: item, maxDimension: dimension)
            }
            finish(image)
        }
    }

    // MARK: - 文件管理（长按菜单 / 预览 / 删除 / 重命名 / 新建文件夹 / 副本）

    private func fullPath(for entry: FileEntry) -> String {
        return webdavPath.isEmpty ? entry.name : webdavPath + "/" + entry.name
    }

    private func localURL(for entry: FileEntry) -> URL? {
        guard let directory = localDirectory else { return nil }
        return directory.appendingPathComponent(entry.name)
    }

    func collectionView(_ collectionView: UICollectionView,
                         contextMenuConfigurationForItemAt indexPath: IndexPath,
                         point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.item < entries.count else { return nil }
        let entry = entries[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: { [weak self] in
            self?.makePreviewController(for: entry)
        }) { [weak self] _ in
            guard let self = self else { return nil }
            let rename = UIAction(title: "重命名", image: UIImage(systemName: "pencil")) { _ in
                self.promptRename(entry)
            }
            let newFolder = UIAction(title: "新建文件夹", image: UIImage(systemName: "folder.badge.plus")) { _ in
                self.promptCreateFolder()
            }
            let info = UIAction(title: "详细信息", image: UIImage(systemName: "info.circle")) { _ in
                self.showInfo(entry)
            }
            var actions: [UIMenuElement] = [rename]
            if !entry.isDirectory {
                let duplicate = UIAction(title: "创建副本", image: UIImage(systemName: "doc.on.doc")) { _ in
                    self.duplicate(entry)
                }
                actions.append(duplicate)
            }
            actions.append(contentsOf: [newFolder, info])
            let destructive = UIAction(title: entry.isDirectory ? "删除文件夹" : "删除文件",
                                        image: UIImage(systemName: "trash"),
                                        attributes: .destructive) { _ in
                self.confirmDelete(entry)
            }
            actions.append(UIMenu(title: "", options: .displayInline, children: [destructive]))
            return UIMenu(title: entry.name, children: actions)
        }
    }

    /// 长按预览：把已经生成的 4K 首帧缩略图放大显示
    private func makePreviewController(for entry: FileEntry) -> UIViewController? {
        let key = thumbnailKey(for: entry)
        guard let image = thumbnailCache.object(forKey: key as NSString) else { return nil }
        let controller = UIViewController()
        controller.view.backgroundColor = .secondarySystemBackground
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(imageView)
        let label = UILabel()
        label.text = entry.name
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(label)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -8),
            imageView.topAnchor.constraint(equalTo: controller.view.topAnchor, constant: 8),
            label.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -8),
            label.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor, constant: -8),
            label.heightAnchor.constraint(equalToConstant: 20)
        ])
        let width: CGFloat = 300
        let ratio = image.size.height / max(1, image.size.width)
        controller.preferredContentSize = CGSize(width: width, height: min(440, width * ratio + 44))
        return controller
    }

    private func confirmDelete(_ entry: FileEntry) {
        let alert = UIAlertController(
            title: entry.isDirectory ? "删除文件夹" : "删除文件",
            message: "确定删除「\(entry.name)」？\(entry.isDirectory ? "文件夹内所有内容会一并删除。" : "")此操作不可撤销。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            self?.performDelete(entry)
        })
        present(alert, animated: true)
    }

    private func performDelete(_ entry: FileEntry) {
        if let client = client {
            client.delete(path: fullPath(for: entry)) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success: self.afterMutation(entry)
                case .failure(let error): self.presentError(error.localizedDescription)
                }
            }
        } else if let url = localURL(for: entry) {
            do {
                try FileManager.default.removeItem(at: url)
                afterMutation(entry)
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }

    private func promptRename(_ entry: FileEntry) {
        let alert = UIAlertController(title: "重命名", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = entry.name
            field.clearButtonMode = .whileEditing
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确定", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let newValue = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !newValue.isEmpty, newValue != entry.name, !newValue.contains("/") else { return }
            guard !self.rawEntries.contains(where: { $0.name == newValue }) else {
                self.presentError("已存在同名文件")
                return
            }
            self.performRename(entry, newName: newValue)
        })
        present(alert, animated: true)
    }

    private func performRename(_ entry: FileEntry, newName: String) {
        let newPath = webdavPath.isEmpty ? newName : webdavPath + "/" + newName
        if let client = client {
            client.move(fromPath: fullPath(for: entry), toPath: newPath) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success: self.afterMutation(entry)
                case .failure(let error): self.presentError(error.localizedDescription)
                }
            }
        } else if let source = localURL(for: entry), let directory = localDirectory {
            do {
                try FileManager.default.moveItem(at: source, to: directory.appendingPathComponent(newName))
                afterMutation(entry)
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }

    private func duplicate(_ entry: FileEntry) {
        let newName = uniqueCopyName(for: entry)
        let newPath = webdavPath.isEmpty ? newName : webdavPath + "/" + newName
        if let client = client {
            client.copy(fromPath: fullPath(for: entry), toPath: newPath) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success: self.reloadData()
                case .failure(let error): self.presentError(error.localizedDescription)
                }
            }
        } else if let source = localURL(for: entry), let directory = localDirectory {
            do {
                try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(newName))
                reloadData()
            } catch {
                presentError(error.localizedDescription)
            }
        }
    }

    private func uniqueCopyName(for entry: FileEntry) -> String {
        let ns = entry.name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        let existing = Set(rawEntries.map { $0.name })
        var candidate = ext.isEmpty ? "\(base) 副本" : "\(base) 副本.\(ext)"
        var index = 2
        while existing.contains(candidate) {
            candidate = ext.isEmpty ? "\(base) 副本\(index)" : "\(base) 副本\(index).\(ext)"
            index += 1
        }
        return candidate
    }

    @objc private func createFolderTapped() {
        promptCreateFolder()
    }

    private func promptCreateFolder() {
        let alert = UIAlertController(title: "新建文件夹", message: "将在当前目录中创建", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "文件夹名称"
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, !name.contains("/") else { return }
            guard !self.rawEntries.contains(where: { $0.name == name }) else {
                self.presentError("已存在同名文件夹")
                return
            }
            if let client = self.client {
                client.createDirectory(name: name, inPath: self.webdavPath) { [weak self] result in
                    guard let self = self else { return }
                    switch result {
                    case .success: self.reloadData()
                    case .failure(let error): self.presentError(error.localizedDescription)
                    }
                }
            } else if let directory = self.localDirectory {
                do {
                    try FileManager.default.createDirectory(at: directory.appendingPathComponent(name, isDirectory: true),
                                                           withIntermediateDirectories: false)
                    self.reloadData()
                } catch {
                    self.presentError(error.localizedDescription)
                }
            }
        })
        present(alert, animated: true)
    }

    private func showInfo(_ entry: FileEntry) {
        var lines = ["名称：\(entry.name)",
                     "类型：\(entry.isDirectory ? "文件夹" : (entry.kind == .image ? "图片" : (entry.kind == .video ? "视频" : "文件")))"]
        if entry.size > 0 {
            lines.append("大小：\(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))")
        }
        if let modified = entry.modified {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            lines.append("修改时间：\(formatter.string(from: modified))")
        }
        if let remote = entry.remoteURL {
            lines.append("位置：\(remote.absoluteString)")
        }
        let alert = UIAlertController(title: "详细信息", message: lines.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    /// 删除 / 重命名后清理该文件的 4K 缩略图缓存并刷新列表
    private func afterMutation(_ entry: FileEntry) {
        if let remote = entry.remoteURL {
            VLCThumbnailGenerator.shared.invalidate(remoteURL: remote)
        }
        thumbnailCache.removeAllObjects()
        thumbnailInFlight.removeAll()
        reloadData()
    }

    // MARK: - Import and WebDAV

    @objc private func importTapped() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        SystemPickerStyle.present(picker, from: self)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let directory = localDirectory else { return }
        let fileManager = FileManager.default
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let destination = uniqueDestination(in: directory, name: url.lastPathComponent)
            try? fileManager.copyItem(at: url, to: destination)
        }
        reloadData()
    }

    private func uniqueDestination(in directory: URL, name: String) -> URL {
        var candidate = directory.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let nsName = name as NSString
        let ext = nsName.pathExtension
        let base = nsName.deletingPathExtension
        var index = 1
        while true {
            let nextName = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    @objc private func connectWebDAVTapped() {
        let accounts = WebDAVAccountsViewController()
        accounts.onOpen = { [weak self] client, displayName in
            let browser = FileBrowserViewController(client: client, path: "", displayName: displayName)
            self?.navigationController?.pushViewController(browser, animated: true)
        }
        navigationController?.pushViewController(accounts, animated: true)
    }

    private func presentError(_ message: String) {
        let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

/// 视频缩略图生成器：限制并发，避免列表滚动时大量抽帧卡顿
private enum VideoThumbnails {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.alphainventor.cxmediaplayer.videothumbs"
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func load(entry: FileEntry, maxDimension: CGFloat, completion: @escaping (UIImage?) -> Void) {
        queue.addOperation {
            var image: UIImage?
            if let local = entry.localURL {
                image = generate(asset: AVURLAsset(url: local), maxDimension: maxDimension)
            } else if let remote = entry.remoteURL,
                      let (asset, loader) = WebDAVResourceLoader.makeAsset(remoteURL: remote, headers: entry.headers) {
                image = generate(asset: asset, maxDimension: maxDimension)
                loader.cancelAll()
            }
            DispatchQueue.main.async {
                completion(image)
            }
        }
    }

    private static func generate(asset: AVURLAsset, maxDimension: CGFloat) -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }
}

/// 系统风格图标
enum SystemIcons {
    private static var folderCache: [Int: UIImage] = [:]

    /// 与系统「文件」App 风格一致的文件夹图标：半透明蓝色渐变 + 纤细半透明白色描边/内高光
    static func folder(pointSize: CGFloat) -> UIImage? {
        let key = Int(pointSize.rounded())
        if let cached = folderCache[key] { return cached }
        let height = max(12, pointSize)
        let size = CGSize(width: (height * 1.26).rounded(), height: height.rounded())
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = UIScreen.main.scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            // 以 100 x 84 为设计坐标等比缩放
            cg.scaleBy(x: size.width / 100, y: size.height / 84)
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 12, y: 0))
            path.addLine(to: CGPoint(x: 34, y: 0))
            path.addQuadCurve(to: CGPoint(x: 47, y: 11), controlPoint: CGPoint(x: 42, y: 0))
            path.addLine(to: CGPoint(x: 87, y: 11))
            path.addQuadCurve(to: CGPoint(x: 100, y: 24), controlPoint: CGPoint(x: 100, y: 11))
            path.addLine(to: CGPoint(x: 100, y: 72))
            path.addQuadCurve(to: CGPoint(x: 87, y: 84), controlPoint: CGPoint(x: 100, y: 84))
            path.addLine(to: CGPoint(x: 13, y: 84))
            path.addQuadCurve(to: CGPoint(x: 0, y: 72), controlPoint: CGPoint(x: 0, y: 84))
            path.addLine(to: CGPoint(x: 0, y: 12))
            path.addQuadCurve(to: CGPoint(x: 12, y: 0), controlPoint: CGPoint(x: 0, y: 0))
            path.close()

            // 文件夹填充：半透明蓝色竖向渐变
            cg.saveGState()
            path.addClip()
            let colors = [
                UIColor(red: 0.55, green: 0.81, blue: 1.00, alpha: 0.92).cgColor,
                UIColor(red: 0.31, green: 0.67, blue: 0.99, alpha: 0.88).cgColor,
                UIColor(red: 0.18, green: 0.52, blue: 0.95, alpha: 0.84).cgColor
            ]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(gradient,
                                      start: CGPoint(x: 50, y: 0),
                                      end: CGPoint(x: 50, y: 84),
                                      options: [])
            }
            // 内侧高光：纤细半透明白线（仅保留描边内侧一半）
            UIColor(white: 1, alpha: 0.16).setStroke()
            path.lineWidth = 5
            path.stroke()
            cg.restoreGState()

            // 外轮廓：纤细半透明白色描边
            UIColor(white: 1, alpha: 0.42).setStroke()
            path.lineWidth = 1.6
            path.stroke()
        }
        folderCache[key] = image
        return image
    }

    static func symbol(_ name: String, pointSize: CGFloat, color: UIColor) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        return UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

/// 支持网格 / 列表 / 紧凑三种显示模式的文件单元格。
private final class FileEntryCell: UICollectionViewCell {
    private let thumbView = UIImageView()
    private let nameLabel = UILabel()
    private let detailLabel = UILabel()
    private var mode: FileViewMode = .grid
    private var hideFileName = false
    private var largeThumb = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(thumbView)
        contentView.addSubview(nameLabel)
        contentView.addSubview(detailLabel)

        thumbView.clipsToBounds = true
        thumbView.isUserInteractionEnabled = false

        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.textColor = .secondaryLabel
        detailLabel.font = .systemFont(ofSize: 13)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(entry: FileEntry, image: UIImage?, settings: FileViewSettings) {
        mode = settings.viewMode
        hideFileName = settings.hideFileName
        largeThumb = settings.largeThumbnails

        nameLabel.text = entry.name
        nameLabel.isHidden = hideFileName
        detailLabel.isHidden = hideFileName || mode != .list

        if mode == .grid {
            nameLabel.font = .systemFont(ofSize: 12)
            nameLabel.textAlignment = .center
            nameLabel.lineBreakMode = .byTruncatingTail
        } else {
            nameLabel.font = .systemFont(ofSize: mode == .compact ? 16 : 17)
            nameLabel.textAlignment = .left
            nameLabel.lineBreakMode = .byTruncatingMiddle
        }

        var detailParts: [String] = []
        if entry.isDirectory {
            detailParts.append("文件夹")
        } else if let kind = entry.kind {
            detailParts.append(kind == .image ? "图片" : "视频")
        } else {
            detailParts.append("文件")
        }
        if entry.size > 0 {
            detailParts.append(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
        }
        detailLabel.text = detailParts.joined(separator: " · ")

        if let image = image {
            thumbView.image = image
            thumbView.contentMode = .scaleAspectFill
            thumbView.tintColor = nil
            thumbView.backgroundColor = .secondarySystemBackground
        } else {
            let pointSize: CGFloat
            switch mode {
            case .grid:
                pointSize = 54
            case .list:
                pointSize = 30
            case .compact:
                pointSize = 20
            }
            if entry.isDirectory {
                // 自绘文件夹图标：半透明蓝色渐变 + 纤细半透明白色描边，贴近系统「文件」App 风格
                thumbView.image = SystemIcons.folder(pointSize: pointSize)
                thumbView.tintColor = nil
            } else if entry.kind == .image {
                thumbView.image = SystemIcons.symbol("photo", pointSize: pointSize, color: .systemBlue)
                thumbView.tintColor = nil
            } else if entry.kind == .video {
                thumbView.image = SystemIcons.symbol("film", pointSize: pointSize, color: .systemPurple)
                thumbView.tintColor = nil
            } else {
                thumbView.image = SystemIcons.symbol("doc", pointSize: pointSize, color: .secondaryLabel)
                thumbView.tintColor = nil
            }
            thumbView.contentMode = .scaleAspectFit
            thumbView.backgroundColor = .clear
        }
        thumbView.backgroundColor = image == nil ? .clear : .secondarySystemBackground
        thumbView.layer.cornerRadius = mode == .grid ? 8 : (mode == .compact ? 4 : 6)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = contentView.bounds.width
        let height = contentView.bounds.height
        switch mode {
        case .grid:
            if hideFileName {
                let side = max(0, min(width - 8, height - 8))
                thumbView.frame = CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
                nameLabel.frame = .zero
                detailLabel.frame = .zero
            } else {
                let side = max(0, min(width - 16, height - 26))
                thumbView.frame = CGRect(x: (width - side) / 2, y: 4, width: side, height: side)
                nameLabel.frame = CGRect(x: 2, y: thumbView.frame.maxY + 4, width: max(0, width - 4), height: 18)
                detailLabel.frame = .zero
            }
        case .list:
            let side: CGFloat = largeThumb ? 54 : 40
            thumbView.frame = CGRect(x: 16, y: (height - side) / 2, width: side, height: side)
            let textX: CGFloat = 16 + side + 12
            let textWidth = max(0, width - textX - 12)
            nameLabel.frame = CGRect(x: textX, y: height / 2 - 21, width: textWidth, height: 21)
            detailLabel.frame = CGRect(x: textX, y: height / 2 + 1, width: textWidth, height: 18)
        case .compact:
            let side: CGFloat = largeThumb ? 32 : 24
            thumbView.frame = CGRect(x: 16, y: (height - side) / 2, width: side, height: side)
            let textX: CGFloat = 16 + side + 12
            nameLabel.frame = CGRect(x: textX, y: 0, width: max(0, width - textX - 12), height: height)
            detailLabel.frame = .zero
        }
    }
}
