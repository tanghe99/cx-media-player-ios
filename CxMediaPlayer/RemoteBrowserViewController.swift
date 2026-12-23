import UIKit

/// 其他网盘（SMB / FTP）的目录浏览页：列目录、进入子目录、直接播放媒体。
/// 视频把 smb:// / ftp:// 地址交给 libVLC 边下边播；图片按需下载到缓存后交给播放器。
final class RemoteBrowserViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let location: NetworkLocation
    private let path: String
    private let smb: SMBClient?
    private let ftp: FTPClient?
    /// SMB 位置未指定共享名时，先列出服务器上的共享
    private let sharesMode: Bool

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refreshControl = UIRefreshControl()
    private var entries: [RemoteEntry] = []
    private var shares: [String] = []
    private let imageCache = NSCache<NSString, UIImage>()
    private var inFlight = Set<String>()
    private var loadToken = 0

    init(location: NetworkLocation, path: String = "") {
        self.location = location
        self.path = path
        if location.kind == .smb {
            self.smb = SMBClient(location: location)
            self.ftp = nil
            self.sharesMode = location.share.isEmpty && path.isEmpty
        } else {
            self.smb = nil
            self.ftp = FTPClient(location: location)
            self.sharesMode = false
        }
        super.init(nibName: nil, bundle: nil)
        title = path.isEmpty ? location.name : (path as NSString).lastPathComponent
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        // 首页开了 prefersLargeTitles，子页面不继承大标题，保持与软件内列表一致
        navigationItem.largeTitleDisplayMode = .never
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 52
        tableView.tableFooterView = UIView()
        refreshControl.addTarget(self, action: #selector(reload), for: .valueChanged)
        tableView.refreshControl = refreshControl
        view.addSubview(tableView)

        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.textColor = .secondaryLabel
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.frame = view.bounds
        statusLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(statusLabel)

        spinner.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        spinner.center = view.center
        spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin,
                                   .flexibleTopMargin, .flexibleBottomMargin]
        view.addSubview(spinner)

        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .refresh,
                                                            target: self, action: #selector(reload))
        reload()
    }

    @objc private func reload() {
        loadToken += 1
        let token = loadToken
        statusLabel.text = ""
        spinner.startAnimating()
        if sharesMode {
            smb?.listShares { [weak self] result in
                guard let self = self, token == self.loadToken else { return }
                self.spinner.stopAnimating()
                self.refreshControl.endRefreshing()
                switch result {
                case .success(let list):
                    self.shares = list.filter { !$0.hasSuffix("$") }
                    if self.shares.isEmpty { self.shares = list }
                    self.statusLabel.text = self.shares.isEmpty ? "服务器上没有可用的共享" : ""
                    self.tableView.reloadData()
                case .failure(let error):
                    self.statusLabel.text = "连接失败：\(error.localizedDescription)"
                    self.tableView.reloadData()
                }
            }
            return
        }
        let finish: (Result<[RemoteEntry], Error>) -> Void = { [weak self] result in
            guard let self = self, token == self.loadToken else { return }
            self.spinner.stopAnimating()
            self.refreshControl.endRefreshing()
            switch result {
            case .success(let list):
                self.entries = list.filter { entry in
                    entry.isDirectory || MediaTypes.kind(forName: entry.name) != nil
                }.sorted { a, b in
                    if a.isDirectory != b.isDirectory { return a.isDirectory }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
                self.statusLabel.text = self.entries.isEmpty ? "此目录没有可显示的图片或视频" : ""
                self.tableView.reloadData()
            case .failure(let error):
                self.entries = []
                self.statusLabel.text = "连接失败：\(error.localizedDescription)\n下拉可重试"
                self.tableView.reloadData()
            }
        }
        if let smb = smb { smb.listDirectory(path: path, completion: finish) }
        else if let ftp = ftp { ftp.listDirectory(path: path, completion: finish) }
        else { finish(.failure(NSError(domain: "RemoteBrowser", code: 1,
                                        userInfo: [NSLocalizedDescriptionKey: "网盘配置无效"]))) }
    }

    // MARK: - Table

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return sharesMode ? shares.count : entries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        cell.detailTextLabel?.font = .systemFont(ofSize: 12)
        cell.detailTextLabel?.textColor = .secondaryLabel
        let symbol = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        if sharesMode {
            let name = shares[indexPath.row]
            cell.textLabel?.text = name
            cell.detailTextLabel?.text = "SMB 共享"
            cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below", withConfiguration: symbol)
            cell.imageView?.tintColor = .systemBlue
            cell.accessoryType = .disclosureIndicator
            return cell
        }
        let entry = entries[indexPath.row]
        let kind = MediaTypes.kind(forName: entry.name)
        cell.textLabel?.text = entry.name
        if entry.isDirectory {
            cell.detailTextLabel?.text = "文件夹"
            cell.imageView?.image = UIImage(systemName: "folder.fill", withConfiguration: symbol)
            cell.imageView?.tintColor = .systemBlue
            cell.accessoryType = .disclosureIndicator
        } else {
            cell.detailTextLabel?.text = Self.sizeText(entry.size)
            cell.accessoryType = .none
            let key = entry.url.absoluteString as NSString
            if let cached = imageCache.object(forKey: key) {
                cell.imageView?.image = cached
            } else {
                cell.imageView?.image = UIImage(systemName: kind == .video ? "film" : "photo", withConfiguration: symbol)
                cell.imageView?.tintColor = kind == .video ? .systemPurple : .systemTeal
                if kind == .image { loadThumbnail(entry: entry, key: key, indexPath: indexPath) }
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if sharesMode {
            var updated = location
            updated.share = shares[indexPath.row]
            // 记住用户选中的共享，下次直接从该共享进入
            if NetworkLocationStore.shared.locations.contains(where: { $0.id == location.id }) {
                NetworkLocationStore.shared.addOrUpdate(updated)
            }
            let browser = RemoteBrowserViewController(location: updated)
            navigationController?.pushViewController(browser, animated: true)
            return
        }
        let entry = entries[indexPath.row]
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let child = clean.isEmpty ? entry.name : clean + "/" + entry.name
        if entry.isDirectory {
            navigationController?.pushViewController(
                RemoteBrowserViewController(location: location, path: child), animated: true)
            return
        }
        guard MediaTypes.kind(forName: entry.name) != nil else { return }
        let media = entries.compactMap { item -> MediaItem? in
            guard let kind = MediaTypes.kind(forName: item.name) else { return nil }
            return MediaItem(name: item.name, kind: kind, localURL: nil,
                            remoteURL: item.url, headers: [:], size: item.size)
        }
        guard let start = media.firstIndex(where: { $0.name == entry.name }) else { return }
        navigationController?.pushViewController(
            MediaPlayerViewController(items: media, startIndex: start), animated: true)
    }

    private func loadThumbnail(entry: RemoteEntry, key: NSString, indexPath: IndexPath) {
        let identifier = entry.url.absoluteString
        guard !inFlight.contains(identifier) else { return }
        inFlight.insert(identifier)
        let item = MediaItem(name: entry.name, kind: .image, localURL: nil,
                             remoteURL: entry.url, headers: [:], size: entry.size)
        DispatchQueue.global(qos: .userInitiated).async {
            let image = ImageLoader.load(item: item, maxDimension: 120)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.inFlight.remove(identifier)
                guard let image = image else { return }
                self.imageCache.setObject(image, forKey: key)
                self.tableView.reloadRows(at: [indexPath], with: .none)
            }
        }
    }

    private static func sizeText(_ size: Int64) -> String {
        if size <= 0 { return "媒体文件" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }
}
