import UIKit

enum FileViewMode: String {
    case list
    case grid
    case compact
}

enum FileSortKey: String {
    case name
    case size
    case date
}

/// 文件列表的排列设置，保存在本地，可对所有文件夹生效。
struct FileViewSettings {
    var applyToAllFolders = true
    var viewMode: FileViewMode = .grid
    var largeThumbnails = false
    var hideFileName = false
    var sortKey: FileSortKey = .name
    var sortAscending = true
    var showHiddenFiles = false
    var showThumbnails = true

    private static let storageKey = "file_view_settings_v1"

    static func load() -> FileViewSettings {
        var settings = FileViewSettings()
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return settings
        }
        settings.applyToAllFolders = (dict["applyToAllFolders"] as? Bool) ?? true
        if let raw = dict["viewMode"] as? String, let value = FileViewMode(rawValue: raw) {
            settings.viewMode = value
        }
        settings.largeThumbnails = (dict["largeThumbnails"] as? Bool) ?? false
        settings.hideFileName = (dict["hideFileName"] as? Bool) ?? false
        if let raw = dict["sortKey"] as? String, let value = FileSortKey(rawValue: raw) {
            settings.sortKey = value
        }
        settings.sortAscending = (dict["sortAscending"] as? Bool) ?? true
        settings.showHiddenFiles = (dict["showHiddenFiles"] as? Bool) ?? false
        settings.showThumbnails = (dict["showThumbnails"] as? Bool) ?? true
        return settings
    }

    func save() {
        let dict: [String: Any] = [
            "applyToAllFolders": applyToAllFolders,
            "viewMode": viewMode.rawValue,
            "largeThumbnails": largeThumbnails,
            "hideFileName": hideFileName,
            "sortKey": sortKey.rawValue,
            "sortAscending": sortAscending,
            "showHiddenFiles": showHiddenFiles,
            "showThumbnails": showThumbnails
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict) {
            UserDefaults.standard.set(data, forKey: FileViewSettings.storageKey)
        }
    }

    /// 按当前设置过滤隐藏文件并排序（文件夹始终在前）。
    func process(_ entries: [FileEntry]) -> [FileEntry] {
        let visible = showHiddenFiles ? entries : entries.filter { !$0.name.hasPrefix(".") }
        return visible.sorted { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            let result: ComparisonResult
            switch sortKey {
            case .name:
                result = a.name.localizedCaseInsensitiveCompare(b.name)
            case .size:
                if a.size == b.size {
                    result = a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    result = a.size < b.size ? .orderedAscending : .orderedDescending
                }
            case .date:
                let left = a.modified ?? Date.distantPast
                let right = b.modified ?? Date.distantPast
                if left == right {
                    result = a.name.localizedCaseInsensitiveCompare(b.name)
                } else {
                    result = left < right ? .orderedAscending : .orderedDescending
                }
            }
            if result == .orderedSame {
                return false
            }
            return sortAscending ? (result == .orderedAscending) : (result == .orderedDescending)
        }
    }
}

/// 与截图一致的排列设置页：应用于所有文件夹、视图、隐藏文件名、排序、显示隐藏文件、显示缩略图。
final class FileViewOptionsViewController: UIViewController {

    private var settings: FileViewSettings
    var onDone: ((FileViewSettings) -> Void)?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    private let applyAllBox = UIButton(type: .system)
    private let hideNameBox = UIButton(type: .system)
    private let showHiddenBox = UIButton(type: .system)
    private let showThumbBox = UIButton(type: .system)

    private let listControl = RadioIconControl(symbol: "list.bullet", caption: "列表")
    private let gridControl = RadioIconControl(symbol: "square.grid.3x3.fill", caption: "网格")
    private let compactControl = RadioIconControl(symbol: "text.justify", caption: "紧凑")
    private let smallImageControl = RadioIconControl(symbol: "photo", caption: "小图")
    private let largeImageControl = RadioIconControl(symbol: "photo.fill", caption: "大图")
    private let sortButton = UIButton(type: .system)

    init(settings: FileViewSettings) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "排列"
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "确定", style: .done, target: self, action: #selector(doneTapped))
        setupViews()
        syncSelection()
    }

    private func setupViews() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -40)
        ])

        configureBox(applyAllBox, action: #selector(toggleApplyAll))
        let applyRow = makeBoxRow(title: "应用于所有文件夹", box: applyAllBox)
        stack.addArrangedSubview(applyRow)

        stack.setCustomSpacing(18, after: applyRow)
        stack.addArrangedSubview(makeSectionTitle("视图"))

        listControl.addTarget(self, action: #selector(viewModeTapped(_:)), for: .touchUpInside)
        gridControl.addTarget(self, action: #selector(viewModeTapped(_:)), for: .touchUpInside)
        compactControl.addTarget(self, action: #selector(viewModeTapped(_:)), for: .touchUpInside)
        let modeRow = UIStackView(arrangedSubviews: [listControl, gridControl, compactControl])
        modeRow.axis = .horizontal
        modeRow.distribution = .fillEqually
        modeRow.spacing = 8
        modeRow.heightAnchor.constraint(equalToConstant: 66).isActive = true
        stack.addArrangedSubview(modeRow)

        smallImageControl.addTarget(self, action: #selector(imageSizeTapped(_:)), for: .touchUpInside)
        largeImageControl.addTarget(self, action: #selector(imageSizeTapped(_:)), for: .touchUpInside)
        let sizeRow = UIStackView(arrangedSubviews: [smallImageControl, largeImageControl])
        sizeRow.axis = .horizontal
        sizeRow.distribution = .fillEqually
        sizeRow.spacing = 8
        sizeRow.heightAnchor.constraint(equalToConstant: 66).isActive = true
        stack.addArrangedSubview(sizeRow)

        configureBox(hideNameBox, action: #selector(toggleHideName))
        let hideRow = makeBoxRow(title: "隐藏文件名", box: hideNameBox)
        stack.addArrangedSubview(hideRow)

        stack.setCustomSpacing(18, after: hideRow)
        stack.addArrangedSubview(makeSectionTitle("排序"))

        sortButton.contentHorizontalAlignment = .leading
        sortButton.titleLabel?.font = .systemFont(ofSize: 17)
        sortButton.setTitleColor(.label, for: .normal)
        sortButton.addTarget(self, action: #selector(sortTapped), for: .touchUpInside)
        let sortRow = UIStackView(arrangedSubviews: [sortButton, UIView()])
        sortRow.axis = .horizontal
        sortRow.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stack.addArrangedSubview(sortRow)

        stack.setCustomSpacing(18, after: sortRow)
        stack.addArrangedSubview(makeSectionTitle("其他"))

        configureBox(showHiddenBox, action: #selector(toggleShowHidden))
        stack.addArrangedSubview(makeBoxRow(title: "显示隐藏文件", box: showHiddenBox))

        configureBox(showThumbBox, action: #selector(toggleShowThumbnails))
        stack.addArrangedSubview(makeBoxRow(title: "显示缩略图", box: showThumbBox))
    }

    private func makeSectionTitle(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .systemBlue
        return label
    }

    private func makeBoxRow(title: String, box: UIButton) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 17)
        label.textColor = .label
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, spacer, box])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.heightAnchor.constraint(equalToConstant: 42).isActive = true
        return row
    }

    private func configureBox(_ box: UIButton, action: Selector) {
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addTarget(self, action: action, for: .touchUpInside)
        box.widthAnchor.constraint(equalToConstant: 32).isActive = true
        box.heightAnchor.constraint(equalToConstant: 32).isActive = true
    }

    private func syncSelection() {
        listControl.isSelected = settings.viewMode == .list
        gridControl.isSelected = settings.viewMode == .grid
        compactControl.isSelected = settings.viewMode == .compact
        smallImageControl.isSelected = !settings.largeThumbnails
        largeImageControl.isSelected = settings.largeThumbnails
        updateBox(applyAllBox, on: settings.applyToAllFolders)
        updateBox(hideNameBox, on: settings.hideFileName)
        updateBox(showHiddenBox, on: settings.showHiddenFiles)
        updateBox(showThumbBox, on: settings.showThumbnails)
        updateSortTitle()
    }

    private func updateBox(_ box: UIButton, on: Bool) {
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        let name = on ? "checkmark.square.fill" : "square"
        box.setImage(UIImage(systemName: name, withConfiguration: config), for: .normal)
        box.tintColor = on ? .systemBlue : .systemGray2
    }

    private func updateSortTitle() {
        let field: String
        switch settings.sortKey {
        case .name:
            field = "名称"
        case .size:
            field = "大小"
        case .date:
            field = "时间"
        }
        let arrow = settings.sortAscending ? "▲" : "▼"
        sortButton.setTitle("\(field) \(arrow)", for: .normal)
    }

    // MARK: - Actions

    @objc private func toggleApplyAll() {
        settings.applyToAllFolders.toggle()
        syncSelection()
    }

    @objc private func toggleHideName() {
        settings.hideFileName.toggle()
        syncSelection()
    }

    @objc private func toggleShowHidden() {
        settings.showHiddenFiles.toggle()
        syncSelection()
    }

    @objc private func toggleShowThumbnails() {
        settings.showThumbnails.toggle()
        syncSelection()
    }

    @objc private func viewModeTapped(_ sender: RadioIconControl) {
        if sender === listControl {
            settings.viewMode = .list
        } else if sender === gridControl {
            settings.viewMode = .grid
        } else {
            settings.viewMode = .compact
        }
        syncSelection()
    }

    @objc private func imageSizeTapped(_ sender: RadioIconControl) {
        settings.largeThumbnails = (sender === largeImageControl)
        syncSelection()
    }

    @objc private func sortTapped() {
        let sheet = UIAlertController(title: "排序", message: nil, preferredStyle: .actionSheet)
        let options: [(String, FileSortKey, Bool)] = [
            ("名称升序", .name, true),
            ("名称降序", .name, false),
            ("大小升序", .size, true),
            ("大小降序", .size, false),
            ("时间升序", .date, true),
            ("时间降序", .date, false)
        ]
        for option in options {
            sheet.addAction(UIAlertAction(title: option.0, style: .default) { [weak self] _ in
                guard let self = self else { return }
                self.settings.sortKey = option.1
                self.settings.sortAscending = option.2
                self.syncSelection()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sortButton
            popover.sourceRect = sortButton.bounds
        }
        present(sheet, animated: true, completion: nil)
    }

    @objc private func cancelTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func doneTapped() {
        let result = settings
        let callback = onDone
        dismiss(animated: true) {
            callback?(result)
        }
    }
}

/// 圆形单选 + 图标 + 说明文字的控件（对应截图里的视图/图片大小单选）。
private final class RadioIconControl: UIControl {
    private let ringView = UIView()
    private let dotView = UIView()
    private let iconView = UIImageView()
    private let captionLabel = UILabel()

    init(symbol: String, caption: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 66).isActive = true

        ringView.layer.cornerRadius = 11
        ringView.layer.borderWidth = 2
        ringView.isUserInteractionEnabled = false
        addSubview(ringView)

        dotView.layer.cornerRadius = 5
        dotView.backgroundColor = .systemBlue
        dotView.isUserInteractionEnabled = false
        ringView.addSubview(dotView)

        iconView.image = UIImage(systemName: symbol)
        iconView.contentMode = .scaleAspectFit
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)

        captionLabel.text = caption
        captionLabel.font = .systemFont(ofSize: 12)
        captionLabel.textAlignment = .center
        captionLabel.isUserInteractionEnabled = false
        addSubview(captionLabel)

        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isSelected: Bool {
        didSet {
            updateAppearance()
        }
    }

    private func updateAppearance() {
        ringView.layer.borderColor = (isSelected ? UIColor.systemBlue : UIColor.systemGray2).cgColor
        dotView.isHidden = !isSelected
        iconView.tintColor = isSelected ? .systemBlue : .label
        captionLabel.textColor = isSelected ? .systemBlue : .secondaryLabel
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 22
        let iconSize: CGFloat = 26
        let spacing: CGFloat = 10
        let total = side + spacing + iconSize
        let startX = max(0, (bounds.width - total) / 2)
        let top: CGFloat = 6
        ringView.frame = CGRect(x: startX, y: top + (iconSize - side) / 2, width: side, height: side)
        dotView.frame = CGRect(x: (side - 10) / 2, y: (side - 10) / 2, width: 10, height: 10)
        iconView.frame = CGRect(x: startX + side + spacing, y: top, width: iconSize, height: iconSize)
        captionLabel.frame = CGRect(x: 0, y: top + iconSize + 6, width: bounds.width, height: 16)
    }
}
