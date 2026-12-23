import UIKit
import PhotosUI
import UniformTypeIdentifiers

/// 把本机照片 / 视频导入到 WebDAV 文件夹。
/// 第一层选择已保存的账户，之后逐级浏览目录，在目标文件夹点「导入」用系统相册选择器
/// 多选照片与视频，串行 PUT 上传并显示进度。
final class WebDAVImportViewController: UITableViewController, PHPickerViewControllerDelegate,
                                        UIDocumentPickerDelegate {

    private let client: WebDAVClient?
    private let path: String
    private var accounts: [WebDAVAccount] = []
    private var directories: [WebDAVEntry] = []
    private var existingNames: Set<String> = []

    private var importButton: UIBarButtonItem?
    private var uploadQueue: [(url: URL, name: String)] = []
    private var uploadedCount = 0
    private var failedNames: [String] = []
    private var isUploading = false
    private var banner: UIView?
    private var bannerLabel: UILabel?
    private var bannerProgress: UIProgressView?

    /// 账户选择模式
    init() {
        self.client = nil
        self.path = ""
        super.init(style: .insetGrouped)
    }

    /// 目录浏览 / 上传模式
    init(client: WebDAVClient, path: String, displayName: String) {
        self.client = client
        self.path = path
        super.init(style: .insetGrouped)
        self.title = displayName
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if client == nil { title = "选择 WebDAV 账户" }
        // 首页开了 prefersLargeTitles，导入页不要继承大标题；字体与图标固定尺寸，
        // 避免跟随系统「文字大小」设置被放大
        navigationItem.largeTitleDisplayMode = .never
        tableView.rowHeight = 52
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(reload), for: .valueChanged)
        if client != nil {
            let folderItem = UIBarButtonItem(image: UIImage(systemName: "folder.badge.plus"),
                                             style: .plain, target: self,
                                             action: #selector(createFolderTapped))
            folderItem.accessibilityLabel = "新建文件夹"
            let importItem = UIBarButtonItem(barButtonSystemItem: .add,
                                             target: self, action: #selector(importTapped))
            importItem.accessibilityLabel = "导入文件"
            importButton = importItem
            navigationItem.rightBarButtonItems = [folderItem, importItem]
            reload()
        } else {
            accounts = WebDAVAccountStore.shared.accounts
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed {
            banner?.removeFromSuperview()
        }
    }

    // MARK: - Data

    @objc private func reload() {
        guard let client = client else {
            accounts = WebDAVAccountStore.shared.accounts
            tableView.reloadData()
            refreshControl?.endRefreshing()
            return
        }
        refreshControl?.beginRefreshing()
        client.list(path: path) { [weak self] result in
            guard let self = self else { return }
            self.refreshControl?.endRefreshing()
            switch result {
            case .success(let entries):
                self.existingNames = Set(entries.map { $0.name })
                self.directories = entries.filter { $0.isDirectory }
                self.tableView.reloadData()
            case .failure(let error):
                self.showAlert("无法读取目录", error.localizedDescription)
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let count = client == nil ? accounts.count : directories.count
        return max(1, count)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return client == nil ? "已保存的账户" : "子文件夹（可新建文件夹，选择目标后点右上角 + 导入）"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if client == nil {
            return "导入的照片与视频会上传到所选账户的指定文件夹，不会改动本机相册。"
        }
        return "当前位置：/\(path)\n点右上角文件夹按钮可新建目标文件夹；同名文件会自动改名，避免覆盖服务器上已有内容。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let selection = UIView()
        selection.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
        cell.selectedBackgroundView = selection
        cell.textLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        cell.detailTextLabel?.font = .systemFont(ofSize: 12)
        cell.detailTextLabel?.textColor = .secondaryLabel
        let symbol = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        if client == nil {
            if accounts.indices.contains(indexPath.row) {
                let item = accounts[indexPath.row]
                cell.textLabel?.text = item.name
                var address = "\(item.useHTTPS ? "https" : "http")://\(item.host)"
                if !item.port.isEmpty { address += ":\(item.port)" }
                cell.detailTextLabel?.text = address
                cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below", withConfiguration: symbol)
                cell.accessoryType = .disclosureIndicator
            } else {
                placeholder(cell, "还没有 WebDAV 账户，请先到首页添加")
            }
        } else if directories.indices.contains(indexPath.row) {
            let entry = directories[indexPath.row]
            cell.textLabel?.text = entry.name
            cell.detailTextLabel?.text = "文件夹"
            cell.imageView?.image = UIImage(systemName: "folder.fill", withConfiguration: symbol)
            cell.imageView?.tintColor = .systemBlue
            cell.accessoryType = .disclosureIndicator
        } else {
            placeholder(cell, "当前文件夹下没有子文件夹，可直接点右上角 + 导入到这里")
        }
        return cell
    }

    private func placeholder(_ cell: UITableViewCell, _ text: String) {
        cell.textLabel?.text = text
        cell.textLabel?.numberOfLines = 2
        cell.textLabel?.font = .systemFont(ofSize: 13)
        cell.textLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
        cell.accessoryType = .none
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if client == nil {
            guard accounts.indices.contains(indexPath.row) else { return }
            let item = accounts[indexPath.row]
            guard let c = WebDAVAccountStore.shared.client(for: item) else {
                showAlert("出错了", "账户配置无效，请检查主机与端口")
                return
            }
            navigationController?.pushViewController(
                WebDAVImportViewController(client: c, path: "", displayName: item.name), animated: true)
        } else if directories.indices.contains(indexPath.row) {
            guard let c = client else { return }
            let entry = directories[indexPath.row]
            let next = path.isEmpty ? entry.name : path + "/" + entry.name
            navigationController?.pushViewController(
                WebDAVImportViewController(client: c, path: next, displayName: entry.name), animated: true)
        }
    }

    // MARK: - Import

    @objc private func importTapped() {
        let sheet = UIAlertController(title: "导入到当前文件夹", message: "当前位置：/\(path)", preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "新建文件夹（导入到新文件夹）", style: .default) { [weak self] _ in
            self?.promptCreateFolder()
        })
        sheet.addAction(UIAlertAction(title: "从相册选择照片与视频", style: .default) { [weak self] _ in
            self?.presentPhotoPicker()
        })
        sheet.addAction(UIAlertAction(title: "从文件 App 选择", style: .default) { [weak self] _ in
            self?.presentFilePicker()
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = importButton ?? navigationItem.rightBarButtonItem
        present(sheet, animated: true)
    }

    // MARK: - 新建目标文件夹

    @objc private func createFolderTapped() {
        promptCreateFolder()
    }

    /// 导入流程内直接新建文件夹：MKCOL 成功后自动进入该文件夹，点 + 即可上传本机照片/视频。
    private func promptCreateFolder() {
        guard let client = client else { return }
        let alert = UIAlertController(title: "新建文件夹",
                                      message: "将在「/\(path)」中创建，创建后会自动进入该文件夹",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "文件夹名称"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            guard let self = self else { return }
            let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else {
                self.showAlert("名称无效", "文件夹名称不能为空，也不能包含 / 或 \\")
                return
            }
            guard !self.existingNames.contains(name) else {
                self.showAlert("无法创建", "当前目录下已存在同名文件或文件夹")
                return
            }
            client.createDirectory(name: name, inPath: self.path) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.existingNames.insert(name)
                    self.reload()
                    self.openFolder(named: name)
                case .failure(let error):
                    self.showAlert("新建文件夹失败", error.localizedDescription)
                }
            }
        })
        present(alert, animated: true)
    }

    private func openFolder(named name: String) {
        guard let client = client else { return }
        let next = path.isEmpty ? name : path + "/" + name
        navigationController?.pushViewController(
            WebDAVImportViewController(client: client, path: next, displayName: name), animated: true)
    }

    private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.selectionLimit = 0   // 多选
        config.filter = .any(of: [.images, .videos])
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true) { [weak self] in
            guard let self = self, !results.isEmpty else { return }
            self.stage(results)
        }
    }

    /// loadFileRepresentation 给出的临时文件在回调结束后即失效，
    /// 先同步复制到自己的临时目录，再串行上传。
    private func stage(_ results: [PHPickerResult]) {
        let dir = Self.stagingDirectory()
        var staged: [(URL, String)] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for (index, result) in results.enumerated() {
            let provider = result.itemProvider
            let type = Self.preferredType(provider)
            group.enter()
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                defer { group.leave() }
                guard let url = url else { return }
                var name = url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty {
                    name += type == UTType.image.identifier ? ".jpg" : ".mov"
                }
                let suffix = "\(index)_" + name
                let dest = dir.appendingPathComponent(suffix)
                try? FileManager.default.removeItem(at: dest)
                guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { return }
                lock.lock()
                staged.append((dest, name))
                lock.unlock()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            if staged.isEmpty {
                self.showAlert("导入失败", "无法读取所选照片或视频")
                return
            }
            self.startUpload(staged: staged)
        }
    }

    /// 文件 App 选择：把系统给的 URL 复制到自己的临时目录后走同一上传队列
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        var staged: [(URL, String)] = []
        for (index, url) in urls.enumerated() {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let name = url.lastPathComponent
            guard !name.isEmpty else { continue }
            let dest = Self.stagingDirectory().appendingPathComponent("\(index)_" + name)
            try? FileManager.default.removeItem(at: dest)
            guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { continue }
            staged.append((dest, name))
        }
        if staged.isEmpty {
            showAlert("导入失败", "无法读取所选文件")
        } else {
            startUpload(staged: staged)
        }
    }

    private func presentFilePicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .movie, .video, .data],
                                                    asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = true
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    private static func stagingDirectory() -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("WebDAVUploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func startUpload(staged: [(URL, String)]) {
        uploadQueue = staged.map { (url: $0.0, name: uniqueName($0.1)) }
        uploadedCount = 0
        failedNames = []
        isUploading = true
        showBanner()
        uploadNext()
    }

    private static func preferredType(_ provider: NSItemProvider) -> String {
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) { return UTType.movie.identifier }
        if provider.hasItemConformingToTypeIdentifier(UTType.video.identifier) { return UTType.video.identifier }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) { return UTType.image.identifier }
        return provider.registeredTypeIdentifiers.first ?? UTType.data.identifier
    }

    private func uniqueName(_ name: String) -> String {
        guard existingNames.contains(name) else {
            existingNames.insert(name)
            return name
        }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 1
        while true {
            let candidate = ext.isEmpty ? "\(base)(\(i))" : "\(base)(\(i)).\(ext)"
            if !existingNames.contains(candidate) {
                existingNames.insert(candidate)
                return candidate
            }
            i += 1
        }
    }

    private func uploadNext() {
        guard let client = client else { finishUpload(); return }
        guard let item = uploadQueue.first else { finishUpload(); return }
        uploadQueue.removeFirst()
        let total = uploadedCount + failedNames.count + uploadQueue.count + 1
        let index = uploadedCount + failedNames.count + 1
        updateBanner(text: "正在上传 \(index)/\(total)：\(item.name)", ratio: 0)
        client.upload(fileURL: item.url, fileName: item.name, toPath: path,
                      progress: { [weak self] ratio in
                          guard let self = self else { return }
                          self.updateBanner(text: "正在上传 \(index)/\(total)：\(item.name)", ratio: ratio)
                      },
                      completion: { [weak self] result in
                          guard let self = self else { return }
                          try? FileManager.default.removeItem(at: item.url)
                          switch result {
                          case .success: self.uploadedCount += 1
                          case .failure(let error):
                              self.failedNames.append("\(item.name)：\(error.localizedDescription)")
                          }
                          self.uploadNext()
                      })
    }

    private func finishUpload() {
        isUploading = false
        banner?.removeFromSuperview()
        banner = nil
        bannerLabel = nil
        bannerProgress = nil
        let message = failedNames.isEmpty
            ? "已成功导入 \(uploadedCount) 个文件到当前文件夹。"
            : "成功 \(uploadedCount) 个，失败 \(failedNames.count) 个：\n" + failedNames.joined(separator: "\n")
        showAlert("导入完成", message)
        reload()
    }

    // MARK: - Banner

    private func showBanner() {
        guard let host = navigationController?.view else { return }
        banner?.removeFromSuperview()
        let width = host.bounds.width
        let height: CGFloat = 76
        let view = UIView(frame: CGRect(x: 12, y: host.bounds.height - height - 28,
                                        width: max(100, width - 24), height: height))
        view.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
        view.layer.cornerRadius = 14
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.2
        view.layer.shadowRadius = 10
        view.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]

        let label = UILabel(frame: CGRect(x: 14, y: 12, width: view.bounds.width - 28, height: 20))
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .label
        label.lineBreakMode = .byTruncatingMiddle
        label.autoresizingMask = [.flexibleWidth]
        view.addSubview(label)

        let progress = UIProgressView(progressViewStyle: .default)
        progress.frame = CGRect(x: 14, y: 46, width: view.bounds.width - 28, height: 4)
        progress.progressTintColor = .systemBlue
        progress.autoresizingMask = [.flexibleWidth]
        view.addSubview(progress)

        host.addSubview(view)
        banner = view
        bannerLabel = label
        bannerProgress = progress
    }

    private func updateBanner(text: String, ratio: Double) {
        bannerLabel?.text = text
        bannerProgress?.progress = Float(max(0, min(1, ratio)))
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
