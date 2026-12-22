import UIKit

struct WebDAVAccount: Codable {
    var id: String
    var name: String
    var host: String
    var port: String
    var useHTTPS: Bool
    var username: String
    var password: String
}

/// 已保存的 WebDAV 账户列表，持久化在 UserDefaults。
final class WebDAVAccountStore {
    static let shared = WebDAVAccountStore()
    private let storageKey = "webdav_accounts_v1"
    private(set) var accounts: [WebDAVAccount] = []

    private init() {
        load()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([WebDAVAccount].self, from: data) else {
            accounts = []
            return
        }
        accounts = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func addOrUpdate(_ account: WebDAVAccount) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.insert(account, at: 0)
        }
        persist()
    }

    func remove(id: String) {
        accounts.removeAll { $0.id == id }
        persist()
    }

    func client(for account: WebDAVAccount) -> WebDAVClient? {
        return WebDAVClient(host: account.host,
                            port: account.port,
                            useHTTPS: account.useHTTPS,
                            username: account.username,
                            password: account.password)
    }
}

/// 已保存的 WebDAV 账户列表页：点击直接连接，左滑可编辑/删除，右上角 + 新增账户。
final class WebDAVAccountsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    var onOpen: ((WebDAVClient, String) -> Void)?

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "WebDAV"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addTapped))

        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 68
        tableView.tableFooterView = UIView()
        view.addSubview(tableView)

        emptyLabel.text = "还没有保存的账户\n点击右上角 + 添加 WebDAV 账户"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.frame = view.bounds
        emptyLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(emptyLabel)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
        emptyLabel.isHidden = !WebDAVAccountStore.shared.accounts.isEmpty
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return WebDAVAccountStore.shared.accounts.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let account = WebDAVAccountStore.shared.accounts[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = account.name
        let scheme = account.useHTTPS ? "https" : "http"
        var address = "\(scheme)://\(account.host)"
        if !account.port.isEmpty {
            address += ":\(account.port)"
        }
        var detail = address
        if !account.username.isEmpty {
            detail += " · \(account.username)"
        }
        cell.detailTextLabel?.text = detail
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "externaldrive.connected.to.line.below")
        cell.imageView?.tintColor = .systemBlue
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let account = WebDAVAccountStore.shared.accounts[indexPath.row]
        guard let client = WebDAVAccountStore.shared.client(for: account) else {
            presentAlert("账户配置无效，请检查主机和端口")
            return
        }
        onOpen?(client, account.name)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let account = WebDAVAccountStore.shared.accounts[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
            WebDAVAccountStore.shared.remove(id: account.id)
            self?.tableView.reloadData()
            self?.emptyLabel.isHidden = !WebDAVAccountStore.shared.accounts.isEmpty
            completion(true)
        }
        let edit = UIContextualAction(style: .normal, title: "编辑") { [weak self] _, _, completion in
            self?.presentEditor(account: account)
            completion(true)
        }
        edit.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [delete, edit])
    }

    @objc private func addTapped() {
        presentEditor(account: nil)
    }

    private func presentEditor(account: WebDAVAccount?) {
        let vc = WebDAVConnectViewController(account: account)
        vc.onConnect = { [weak self] client, displayName in
            self?.onOpen?(client, displayName)
        }
        present(vc, animated: true, completion: nil)
    }

    private func presentAlert(_ message: String) {
        let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
