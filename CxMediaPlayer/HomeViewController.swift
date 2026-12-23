import UIKit
import UniformTypeIdentifiers

/// App 首页：所有媒体位置的入口
/// - WebDAV 账户：显示已保存的账户名称，点击直接进入该账户根目录
/// - 其他网盘：SMB / FTP 位置及其目录
/// - 本机与系统目录：App 文件、以及通过系统文件选择器打开的其他目录
final class HomeViewController: UIViewController, UITableViewDataSource, UITableViewDelegate,
                                 UIDocumentPickerDelegate {

    private enum Section: Int, CaseIterable {
        case importEntry
        case webdav
        case network
        case local

        var title: String {
            switch self {
            case .importEntry: return "导入"
            case .webdav: return "WebDAV 账户"
            case .network: return "其他网盘"
            case .local: return "本机与系统目录"
            }
        }
    }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "我的媒体"
        view.backgroundColor = .systemGroupedBackground
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add,
                                                               target: self, action: #selector(addTapped))

        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 52
        view.addSubview(tableView)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    // MARK: - Data

    private func account(at indexPath: IndexPath) -> WebDAVAccount? {
        guard indexPath.section == Section.webdav.rawValue else { return nil }
        let list = WebDAVAccountStore.shared.accounts
        return list.indices.contains(indexPath.row) ? list[indexPath.row] : nil
    }

    private func location(at indexPath: IndexPath) -> NetworkLocation? {
        guard indexPath.section == Section.network.rawValue else { return nil }
        let list = NetworkLocationStore.shared.locations
        return list.indices.contains(indexPath.row) ? list[indexPath.row] : nil
    }

    func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) ?? .local {
        case .importEntry: return 1
        case .webdav: return max(1, WebDAVAccountStore.shared.accounts.count)
        case .network: return max(1, NetworkLocationStore.shared.locations.count)
        case .local: return 2
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return Section(rawValue: section)?.title
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == Section.importEntry.rawValue {
            return "不需要相册权限；同名文件会自动改名，不会覆盖服务器上的内容。"
        }
        if section == Section.network.rawValue {
            return "SMB 用于 Windows/NAS 共享，FTP 需服务器开启被动模式。视频由 VLC 边下边播。"
        }
        if section == Section.local.rawValue {
            return "通过系统文件 App 可打开 iCloud Drive、我的 iPhone 及其他 App 的文件夹。"
        }
        return nil
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.accessoryType = .disclosureIndicator
        // 与导入页 / 网盘目录页保持一致：固定字号与图标，不跟随系统文字大小放大
        cell.textLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        cell.detailTextLabel?.font = .systemFont(ofSize: 12)
        cell.detailTextLabel?.textColor = .secondaryLabel
        let symbol = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        switch Section(rawValue: indexPath.section) ?? .local {
        case .importEntry:
            cell.textLabel?.text = "导入照片与视频到 WebDAV"
            cell.detailTextLabel?.text = "从本机相册多选，上传到已保存账户的指定文件夹"
            cell.imageView?.image = UIImage(systemName: "photo.badge.plus", withConfiguration: symbol)
            cell.imageView?.tintColor = .systemTeal
        case .webdav:
            if let item = account(at: indexPath) {
                cell.textLabel?.text = item.name
                var address = "\(item.useHTTPS ? "https" : "http")://\(item.host)"
                if !item.port.isEmpty { address += ":\(item.port)" }
                if !item.username.isEmpty { address += " · \(item.username)" }
                cell.detailTextLabel?.text = address
                cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below", withConfiguration: symbol)
                cell.imageView?.tintColor = .systemBlue
            } else {
                makePlaceholder(cell, text: "还没有 WebDAV 账户，点右上角 + 添加")
            }
        case .network:
            if let item = location(at: indexPath) {
                cell.textLabel?.text = item.name
                cell.detailTextLabel?.text = item.detail
                cell.imageView?.image = UIImage(systemName: item.symbolName, withConfiguration: symbol)
                cell.imageView?.tintColor = .systemIndigo
            } else {
                makePlaceholder(cell, text: "还没有其他网盘，点右上角 + 添加 SMB / FTP")
            }
        case .local:
            if indexPath.row == 0 {
                cell.textLabel?.text = "本机文件"
                cell.detailTextLabel?.text = "App 文档目录 · 可直接导入照片与视频"
                cell.imageView?.image = UIImage(systemName: "folder.fill", withConfiguration: symbol)
                cell.imageView?.tintColor = .systemOrange
            } else {
                cell.textLabel?.text = "浏览其他目录"
                cell.detailTextLabel?.text = "iCloud Drive / 我的 iPhone / 其他 App 文件夹"
                cell.imageView?.image = UIImage(systemName: "doc.badge.plus", withConfiguration: symbol)
                cell.imageView?.tintColor = .systemGreen
            }
        }
        return cell
    }

    private func makePlaceholder(_ cell: UITableViewCell, text: String) {
        cell.textLabel?.text = text
        cell.textLabel?.textColor = .secondaryLabel
        cell.textLabel?.font = .systemFont(ofSize: 13)
        cell.detailTextLabel?.text = nil
        cell.imageView?.image = UIImage(systemName: "plus.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
        cell.imageView?.tintColor = .tertiaryLabel
        cell.accessoryType = .none
    }

    // MARK: - Actions

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) ?? .local {
        case .importEntry:
            navigationController?.pushViewController(WebDAVImportViewController(), animated: true)
        case .webdav:
            guard let item = account(at: indexPath) else { addWebDAV(); return }
            guard let client = WebDAVAccountStore.shared.client(for: item) else {
                presentError("账户配置无效，请检查主机与端口"); return
            }
            navigationController?.pushViewController(
                FileBrowserViewController(client: client, path: "", displayName: item.name), animated: true)
        case .network:
            guard let item = location(at: indexPath) else { addLocation(); return }
            navigationController?.pushViewController(
                RemoteBrowserViewController(location: item), animated: true)
        case .local:
            if indexPath.row == 0 {
                navigationController?.pushViewController(
                    FileBrowserViewController(localDirectory: FileBrowserViewController.documentsDirectory()),
                    animated: true)
            } else {
                openSystemDirectory()
            }
        }
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        return account(at: indexPath) != nil || location(at: indexPath) != nil
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            if let item = self?.account(at: indexPath) {
                WebDAVAccountStore.shared.remove(id: item.id)
            } else if let item = self?.location(at: indexPath) {
                NetworkLocationStore.shared.remove(id: item.id)
            }
            self?.tableView.reloadData()
            done(true)
        }
        let edit = UIContextualAction(style: .normal, title: "编辑") { [weak self] _, _, done in
            if let item = self?.account(at: indexPath) {
                guard let self = self else { return }
                let vc = WebDAVConnectViewController(account: item)
                vc.onConnect = { [weak self] _, _ in self?.tableView.reloadData() }
                self.present(vc, animated: true)
            } else if let item = self?.location(at: indexPath) {
                self?.presentLocationEditor(item)
            }
            done(true)
        }
        edit.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [delete, edit])
    }

    @objc private func addTapped() {
        let sheet = UIAlertController(title: "添加位置", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "WebDAV 账户", style: .default) { [weak self] _ in self?.addWebDAV() })
        sheet.addAction(UIAlertAction(title: "SMB / FTP 网盘", style: .default) { [weak self] _ in self?.addLocation() })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(sheet, animated: true)
    }

    private func addWebDAV() {
        let vc = WebDAVConnectViewController(account: nil)
        vc.onConnect = { [weak self] client, displayName in
            guard let self = self else { return }
            self.navigationController?.pushViewController(
                FileBrowserViewController(client: client, path: "", displayName: displayName), animated: true)
        }
        present(vc, animated: true)
    }

    private func addLocation() { presentLocationEditor(nil) }

    private func presentLocationEditor(_ location: NetworkLocation?) {
        let editor = NetworkLocationEditorViewController(location: location)
        let nav = UINavigationController(rootViewController: editor)
        editor.onSave = { [weak self] _ in self?.tableView.reloadData() }
        present(nav, animated: true)
    }

    private func openSystemDirectory() {
        let picker: UIDocumentPickerViewController
        if #available(iOS 14.0, *) {
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        } else {
            picker = UIDocumentPickerViewController(documentTypes: ["public.folder"], in: .open)
        }
        picker.delegate = self
        picker.allowsMultipleSelection = false
        SystemPickerStyle.present(picker, from: self)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        _ = url.startAccessingSecurityScopedResource()
        let browser = FileBrowserViewController(localDirectory: url)
        browser.title = url.lastPathComponent.isEmpty ? "所选目录" : url.lastPathComponent
        navigationController?.pushViewController(browser, animated: true)
    }

    private func presentError(_ message: String) {
        let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
