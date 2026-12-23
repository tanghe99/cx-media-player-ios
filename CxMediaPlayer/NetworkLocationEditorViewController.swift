import UIKit

/// 新增 / 编辑 SMB、FTP 网盘位置的表单
final class NetworkLocationEditorViewController: UIViewController, UITextFieldDelegate {

    var onSave: ((NetworkLocation) -> Void)?

    private let original: NetworkLocation?
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let typeSegment = UISegmentedControl(items: ["SMB 共享", "FTP"])
    private let nameField = UITextField()
    private let hostField = UITextField()
    private let portField = UITextField()
    private let userField = UITextField()
    private let passField = UITextField()
    private let shareField = UITextField()
    private let hintLabel = UILabel()

    init(location: NetworkLocation? = nil) {
        self.original = location
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = original == nil ? "添加网盘" : "编辑网盘"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel,
                                                             target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save,
                                                             target: self, action: #selector(saveTapped))

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 20),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -40)
        ])

        typeSegment.selectedSegmentIndex = original?.kind == .ftp ? 1 : 0
        typeSegment.addTarget(self, action: #selector(typeChanged), for: .valueChanged)
        stack.addArrangedSubview(typeSegment)

        nameField.placeholder = "名称（首页显示）"
        hostField.placeholder = "服务器地址，如 192.168.1.10"
        portField.placeholder = "端口（SMB 默认 445，FTP 默认 21）"
        userField.placeholder = "用户名（可留空）"
        passField.placeholder = "密码（可留空）"
        shareField.placeholder = "共享名 / 初始目录（可留空）"

        for field in [nameField, hostField, portField, userField, passField, shareField] {
            field.borderStyle = .roundedRect
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.font = .systemFont(ofSize: 15)
            field.delegate = self
            field.heightAnchor.constraint(equalToConstant: 40).isActive = true
            stack.addArrangedSubview(field)
        }
        hostField.keyboardType = .URL
        portField.keyboardType = .numberPad
        passField.isSecureTextEntry = true
        userField.textContentType = .username
        passField.textContentType = .password

        hintLabel.numberOfLines = 0
        hintLabel.font = .systemFont(ofSize: 13)
        hintLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(hintLabel)

        if let item = original {
            nameField.text = item.name
            hostField.text = item.host
            portField.text = item.port
            userField.text = item.username
            passField.text = item.password
            shareField.text = item.share
        }
        updateHint()

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                                 name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    @objc private func typeChanged() { updateHint() }

    private func updateHint() {
        if typeSegment.selectedSegmentIndex == 0 {
            shareField.placeholder = "共享名（可留空，进入后自动列出）"
            hintLabel.text = "SMB 用于 Windows / NAS 文件共享。共享名留空时会先列出服务器上的所有共享，选中后自动记住。视频直接由 VLC 边下边播，无需整段下载。"
        } else {
            shareField.placeholder = "初始目录（可留空）"
            hintLabel.text = "FTP 需要服务器开启被动模式（PASV）。端口留空默认 21，匿名登录可不填账号密码。"
        }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let overlap = max(0, scrollView.frame.maxY - end.minY)
        scrollView.contentInset.bottom = overlap
        scrollView.scrollIndicatorInsets.bottom = overlap
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func saveTapped() {
        let clean: (UITextField) -> String = { ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let host = clean(hostField)
        guard !host.isEmpty else { alert("请填写服务器地址"); return }
        let port = clean(portField)
        if !port.isEmpty, (Int(port) == nil || Int(port)! < 1 || Int(port)! > 65535) {
            alert("端口需为 1–65535 之间的数字"); return
        }
        let kind: NetworkLocation.Kind = typeSegment.selectedSegmentIndex == 0 ? .smb : .ftp
        let name = clean(nameField).isEmpty ? "\(kind == .smb ? "SMB" : "FTP") · \(host)" : clean(nameField)
        let location = NetworkLocation(
            id: original?.id ?? UUID().uuidString,
            name: name,
            kind: kind,
            host: host,
            port: port,
            username: clean(userField),
            password: clean(passField),
            share: clean(shareField).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        )
        NetworkLocationStore.shared.addOrUpdate(location)
        onSave?(location)
        dismiss(animated: true)
    }

    private func alert(_ message: String) {
        let vc = UIAlertController(title: "无法保存", message: message, preferredStyle: .alert)
        vc.addAction(UIAlertAction(title: "好", style: .default))
        present(vc, animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
