import UIKit

/// 连接 WebDAV 的表单页面：主机、端口、http/https、用户名、密码、显示名称。
final class WebDAVConnectViewController: UIViewController, UITextFieldDelegate {

    var onConnect: ((WebDAVClient, String) -> Void)?

    private let editingAccount: WebDAVAccount?

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let hostField = UITextField()
    private let portField = UITextField()
    private let schemeControl = UISegmentedControl(items: ["http", "https"])
    private let userField = UITextField()
    private let passField = UITextField()
    private let nameField = UITextField()
    private let cancelButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)
    private var bottomInset: CGFloat = 0

    init(account: WebDAVAccount? = nil) {
        self.editingAccount = account
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        loadDefaults()
        setupUI()
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillHideNotification,
                                               object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Data

    private func loadDefaults() {
        if let account = editingAccount {
            hostField.text = account.host
            portField.text = account.port
            schemeControl.selectedSegmentIndex = account.useHTTPS ? 1 : 0
            userField.text = account.username
            passField.text = account.password
            nameField.text = account.name
            return
        }
        let defaults = UserDefaults.standard
        var host = defaults.string(forKey: "webdav_host") ?? ""
        var port = defaults.string(forKey: "webdav_port") ?? ""
        var useHTTPS = defaults.bool(forKey: "webdav_https")
        // 兼容旧版本只有“地址”一栏的配置
        if host.isEmpty, let old = defaults.string(forKey: "webdav_url"), !old.isEmpty {
            let sanitized = WebDAVClient.sanitizeAddress(old)
            if let comps = URLComponents(string: sanitized) {
                var combined = comps.host ?? ""
                let path = comps.path
                if !path.isEmpty && path != "/" {
                    combined += path
                }
                host = combined
                if port.isEmpty, let p = comps.port {
                    port = String(p)
                }
                useHTTPS = (comps.scheme?.lowercased() == "https")
            } else {
                host = old
            }
        }
        hostField.text = host
        portField.text = port
        schemeControl.selectedSegmentIndex = useHTTPS ? 1 : 0
        userField.text = defaults.string(forKey: "webdav_user")
        passField.text = defaults.string(forKey: "webdav_pass")
        let name = defaults.string(forKey: "webdav_name") ?? ""
        nameField.text = name.isEmpty ? "WebDAV" : name
    }

    // MARK: - UI

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        contentStack.axis = .vertical
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 28),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -28),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -48)
        ])

        titleLabel.text = "WebDAV"
        titleLabel.font = .systemFont(ofSize: 30, weight: .bold)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.setCustomSpacing(26, after: titleLabel)

        hostField.placeholder = "192.168.8.1/disk1_part1"
        hostField.keyboardType = .URL
        hostField.autocapitalizationType = .none
        hostField.autocorrectionType = .no
        hostField.returnKeyType = .next
        hostField.delegate = self
        contentStack.addArrangedSubview(makeRow(title: "主机", field: hostField))

        portField.placeholder = "6008"
        portField.keyboardType = .numberPad
        portField.delegate = self
        contentStack.addArrangedSubview(makeRow(title: "端口", field: portField))

        schemeControl.addTarget(self, action: #selector(schemeChanged), for: .valueChanged)
        schemeControl.setContentHuggingPriority(.required, for: .horizontal)
        contentStack.addArrangedSubview(makeRow(title: "", content: schemeControl))

        userField.placeholder = "用户名"
        userField.autocapitalizationType = .none
        userField.autocorrectionType = .no
        userField.returnKeyType = .next
        userField.delegate = self
        contentStack.addArrangedSubview(makeRow(title: "用户名", field: userField))

        passField.placeholder = "密码"
        passField.isSecureTextEntry = true
        passField.returnKeyType = .next
        passField.delegate = self
        contentStack.addArrangedSubview(makeRow(title: "密码", field: passField))

        nameField.placeholder = "WebDAV"
        nameField.returnKeyType = .done
        nameField.delegate = self
        let nameRow = makeRow(title: "显示名称", field: nameField)
        contentStack.addArrangedSubview(nameRow)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 17)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        confirmButton.setTitle("确定", for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)

        let buttonRow = UIStackView(arrangedSubviews: [UIView(), cancelButton, confirmButton])
        buttonRow.axis = .horizontal
        buttonRow.spacing = 24
        buttonRow.alignment = .center
        contentStack.setCustomSpacing(28, after: nameRow)
        contentStack.addArrangedSubview(buttonRow)

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    private func makeRow(title: String, field: UITextField) -> UIStackView {
        let line = UIView()
        line.backgroundColor = .separator
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let column = UIStackView(arrangedSubviews: [field, line])
        column.axis = .vertical
        column.spacing = 6
        return makeRow(title: title, content: column)
    }

    private func makeRow(title: String, content: UIView) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 17)
        label.textColor = .secondaryLabel
        label.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let row = UIStackView(arrangedSubviews: [label, content])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        return row
    }

    // MARK: - Actions

    @objc private func schemeChanged() {
        // 预留：切换协议时无需特殊处理
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    @objc private func cancelTapped() {
        view.endEditing(true)
        dismiss(animated: true, completion: nil)
    }

    @objc private func confirmTapped() {
        view.endEditing(true)
        let host = hostField.text ?? ""
        let port = portField.text ?? ""
        guard WebDAVClient.isValidPort(port) else {
            showError("端口应为 1–65535 的数字，例如 6008（不需要端口可留空）。")
            return
        }
        guard let client = WebDAVClient(host: host,
                                        port: port,
                                        useHTTPS: schemeControl.selectedSegmentIndex == 1,
                                        username: userField.text ?? "",
                                        password: passField.text ?? "") else {
            let shown = host.trimmingCharacters(in: .whitespacesAndNewlines)
            showError(shown.isEmpty ? "请填写主机，例如 192.168.8.1 或 192.168.8.1/disk1_part1" : "主机格式不正确：\(shown)")
            return
        }
        var displayName = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if displayName.isEmpty { displayName = "WebDAV" }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPort = WebDAVClient.sanitizePort(port)
        let useHTTPS = schemeControl.selectedSegmentIndex == 1
        let username = userField.text ?? ""
        let password = passField.text ?? ""
        let defaults = UserDefaults.standard
        defaults.set(cleanHost, forKey: "webdav_host")
        defaults.set(cleanPort, forKey: "webdav_port")
        defaults.set(useHTTPS, forKey: "webdav_https")
        defaults.set(username, forKey: "webdav_user")
        defaults.set(password, forKey: "webdav_pass")
        defaults.set(displayName, forKey: "webdav_name")
        defaults.set(client.baseURL.absoluteString, forKey: "webdav_url")
        // 保存账户，下次可直接从账户列表连接
        let account = WebDAVAccount(id: editingAccount?.id ?? UUID().uuidString,
                                    name: displayName,
                                    host: cleanHost,
                                    port: cleanPort,
                                    useHTTPS: useHTTPS,
                                    username: username,
                                    password: password)
        WebDAVAccountStore.shared.addOrUpdate(account)
        let callback = onConnect
        dismiss(animated: true) {
            callback?(client, displayName)
        }
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    // MARK: - Keyboard

    @objc private func keyboardChanged(_ notification: Notification) {
        guard let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else {
            return
        }
        if notification.name == UIResponder.keyboardWillHideNotification {
            scrollView.contentInset.bottom = 0
            scrollView.verticalScrollIndicatorInsets.bottom = 0
            return
        }
        let converted = view.convert(frame, from: nil)
        let overlap = max(0, view.bounds.maxY - converted.minY)
        scrollView.contentInset.bottom = overlap
        scrollView.verticalScrollIndicatorInsets.bottom = overlap
    }

    // MARK: - UITextFieldDelegate

    func textFieldDidBeginEditing(_ textField: UITextField) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            let rect = textField.convert(textField.bounds, to: self.scrollView).insetBy(dx: 0, dy: -40)
            self.scrollView.scrollRectToVisible(rect, animated: true)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField == hostField {
            portField.becomeFirstResponder()
        } else if textField == userField {
            passField.becomeFirstResponder()
        } else if textField == passField {
            nameField.becomeFirstResponder()
        } else {
            textField.resignFirstResponder()
        }
        return true
    }
}
