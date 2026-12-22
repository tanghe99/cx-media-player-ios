import UIKit
import UniformTypeIdentifiers

final class FileBrowserViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {

    static func documentsDirectory() -> URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private var entries: [FileEntry] = []
    private let localDirectory: URL?
    private let client: WebDAVClient?
    private let webdavPath: String
    private var isLoading = false

    init(localDirectory: URL) {
        self.localDirectory = localDirectory
        self.client = nil
        self.webdavPath = ""
        super.init(nibName: nil, bundle: nil)
        let name = localDirectory.lastPathComponent
        self.title = name.isEmpty ? "文件" : name
    }

    init(client: WebDAVClient, path: String) {
        self.localDirectory = nil
        self.client = client
        self.webdavPath = path
        super.init(nibName: nil, bundle: nil)
        let last = path.split(separator: "/").last.map(String.init)
        self.title = last?.removingPercentEncoding ?? "WebDAV"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 64
        tableView.tableFooterView = UIView()
        refreshControl.addTarget(self, action: #selector(reloadData), for: .valueChanged)
        tableView.refreshControl = refreshControl
        view.addSubview(tableView)

        if client == nil {
            let webdavItem = UIBarButtonItem(title: "WebDAV", style: .plain, target: self, action: #selector(connectWebDAVTapped))
            let importItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(importTapped))
            navigationItem.rightBarButtonItems = [importItem, webdavItem]
        }
        reloadData()
    }

    @objc private func reloadData() {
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
                                              remoteURL: remote, headers: headers))
                    }
                    self.entries = list
                    self.tableView.reloadData()
                case .failure(let error):
                    self.entries = []
                    self.tableView.reloadData()
                    self.presentError(error.localizedDescription)
                }
            }
            return
        }

        guard let directory = localDirectory else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let fileManager = FileManager.default
            let urls = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles])) ?? []
            var list: [FileEntry] = []
            for url in urls {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                let isDirectory = values?.isDirectory ?? false
                let size = Int64(values?.fileSize ?? 0)
                let name = url.lastPathComponent
                list.append(FileEntry(
                    name: name,
                    isDirectory: isDirectory,
                    size: size,
                    kind: isDirectory ? nil : MediaTypes.kind(forName: name),
                    localURL: isDirectory ? nil : url,
                    remoteURL: nil,
                    headers: [:]
                ))
            }
            list.sort { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            DispatchQueue.main.async {
                self.entries = list
                self.refreshControl.endRefreshing()
                self.tableView.reloadData()
            }
        }
    }

    // MARK: - Table view

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let entry = entries[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = entry.name

        var parts: [String] = []
        if entry.isDirectory {
            parts.append("文件夹")
        } else if let kind = entry.kind {
            parts.append(kind == .image ? "图片" : "视频")
        } else {
            parts.append("文件")
        }
        if entry.size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
        }
        cell.detailTextLabel?.text = parts.joined(separator: " · ")
        cell.detailTextLabel?.textColor = .secondaryLabel

        let symbol: String
        if entry.isDirectory {
            symbol = "folder"
            cell.imageView?.tintColor = .systemYellow
        } else if entry.kind == .image {
            symbol = "photo"
            cell.imageView?.tintColor = .systemBlue
        } else if entry.kind == .video {
            symbol = "film"
            cell.imageView?.tintColor = .systemPurple
        } else {
            symbol = "doc"
            cell.imageView?.tintColor = .secondaryLabel
        }
        cell.imageView?.image = UIImage(systemName: symbol)
        cell.accessoryType = entry.isDirectory ? .disclosureIndicator : .none
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries[indexPath.row]
        if entry.isDirectory {
            if let client = client {
                let path = webdavPath.isEmpty ? entry.name : webdavPath + "/" + entry.name
                navigationController?.pushViewController(FileBrowserViewController(client: client, path: path), animated: true)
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

    // MARK: - Import and WebDAV

    @objc private func importTapped() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        present(picker, animated: true)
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
        let defaults = UserDefaults.standard
        // 兼容旧版本把端口写在地址里的配置：自动拆出端口到独立栏
        var savedAddress = defaults.string(forKey: "webdav_url") ?? ""
        var savedPort = defaults.string(forKey: "webdav_port") ?? ""
        if savedPort.isEmpty, !savedAddress.isEmpty,
           let comps = URLComponents(string: WebDAVClient.sanitizeAddress(savedAddress)),
           let port = comps.port {
            savedPort = String(port)
            var hostOnly = "\(comps.scheme ?? "http")://\(comps.host ?? "")"
            if let path = comps.path, !path.isEmpty, path != "/" {
                hostOnly += path
            }
            savedAddress = hostOnly
        }
        let alert = UIAlertController(title: "连接 WebDAV", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "地址，如 192.168.8.1 或 http://nas.example.com"
            field.text = savedAddress
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "端口，如 6008（可留空）"
            field.text = savedPort
            field.keyboardType = .numberPad
        }
        alert.addTextField { field in
            field.placeholder = "用户名"
            field.text = defaults.string(forKey: "webdav_user")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addTextField { field in
            field.placeholder = "密码"
            field.text = defaults.string(forKey: "webdav_pass")
            field.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "连接", style: .default) { [weak self, weak alert] _ in
            guard let self = self, let fields = alert?.textFields else { return }
            let address = (fields.count > 0 ? fields[0].text : nil) ?? ""
            let port = (fields.count > 1 ? fields[1].text : nil) ?? ""
            let user = (fields.count > 2 ? fields[2].text : nil) ?? ""
            let pass = (fields.count > 3 ? fields[3].text : nil) ?? ""
            guard WebDAVClient.isValidPort(port) else {
                self.presentError("端口应为 1–65535 的数字，例如 8089（不需要端口可留空）。")
                return
            }
            guard let client = WebDAVClient(baseURLString: address, port: port, username: user, password: pass) else {
                let shown = address.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = shown.isEmpty ? "地址为空。" : "收到的是：\(shown)"
                self.presentError("请输入正确的 WebDAV 地址，例如 192.168.8.1\n\(detail)")
                return
            }
            defaults.set(address.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "webdav_url")
            defaults.set(WebDAVClient.sanitizePort(port), forKey: "webdav_port")
            defaults.set(user, forKey: "webdav_user")
            defaults.set(pass, forKey: "webdav_pass")
            let vc = FileBrowserViewController(client: client, path: "")
            self.navigationController?.pushViewController(vc, animated: true)
        })
        present(alert, animated: true)
    }

    private func presentError(_ message: String) {
        let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
