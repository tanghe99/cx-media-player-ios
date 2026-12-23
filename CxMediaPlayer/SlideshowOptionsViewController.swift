import UIKit

final class SlideshowOptionsViewController: UIViewController {

    private let intervals: [Int] = [2, 3, 4, 5, 10, 15]
    private let segmented = UISegmentedControl(items: ["2s", "3s", "4s", "5s", "10s", "15s"])
    private let repeatSwitch = UISwitch()
    private let shuffleSwitch = UISwitch()
    private let transitionButton = UIButton(type: .system)

    var initialIntervalSeconds: Int = 4
    var initialRepeat: Bool = false
    var initialShuffle: Bool = false
    var initialTransition: SlideshowTransition = .slide
    private var selectedTransition: SlideshowTransition = .slide
    var onStart: ((Int, Bool, Bool, SlideshowTransition) -> Void)?
    var onStop: (() -> Void)?
    var showsStopOption = false
    var onDismiss: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "幻灯片播放"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancelTapped))

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20)
        ])

        let intervalLabel = UILabel()
        intervalLabel.text = "切换间隔"
        intervalLabel.font = .preferredFont(forTextStyle: .subheadline)
        intervalLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(intervalLabel)

        segmented.selectedSegmentIndex = intervals.firstIndex(of: initialIntervalSeconds) ?? 2
        stack.addArrangedSubview(segmented)

        let transitionLabel = UILabel()
        transitionLabel.text = "切换效果"
        transitionLabel.font = .preferredFont(forTextStyle: .subheadline)
        transitionLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(transitionLabel)

        selectedTransition = initialTransition
        transitionButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        transitionButton.contentHorizontalAlignment = .left
        transitionButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        updateTransitionMenu()
        stack.addArrangedSubview(transitionButton)

        stack.addArrangedSubview(makeSwitchRow(title: "循环播放", toggle: repeatSwitch, isOn: initialRepeat))
        stack.addArrangedSubview(makeSwitchRow(title: "随机播放", toggle: shuffleSwitch, isOn: initialShuffle))

        let startButton = UIButton(type: .system)
        startButton.setTitle("开始", for: .normal)
        startButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        startButton.setTitleColor(.white, for: .normal)
        startButton.backgroundColor = .systemBlue
        startButton.layer.cornerRadius = 10
        startButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
        startButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)
        stack.addArrangedSubview(startButton)

        if showsStopOption {
            let stopButton = UIButton(type: .system)
            stopButton.setTitle("停止幻灯片播放", for: .normal)
            stopButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            stopButton.setTitleColor(.systemRed, for: .normal)
            stopButton.heightAnchor.constraint(equalToConstant: 40).isActive = true
            stopButton.addTarget(self, action: #selector(stopTapped), for: .touchUpInside)
            stack.addArrangedSubview(stopButton)
        }

        preferredContentSize = CGSize(width: 340, height: showsStopOption ? 450 : 400)
    }

    private func updateTransitionMenu() {
        transitionButton.setTitle(selectedTransition.title + "  ⌄", for: .normal)
        let actions = SlideshowTransition.allCases.map { effect in
            UIAction(title: effect == selectedTransition ? "✓ " + effect.title : effect.title) { [weak self] _ in
                self?.selectedTransition = effect
                self?.updateTransitionMenu()
            }
        }
        transitionButton.menu = UIMenu(title: "切换效果", children: actions)
        transitionButton.showsMenuAsPrimaryAction = true
    }

    private func makeSwitchRow(title: String, toggle: UISwitch, isOn: Bool) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        toggle.isOn = isOn
        let row = UIStackView(arrangedSubviews: [label, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .equalSpacing
        return row
    }

    @objc private func cancelTapped() {
        dismiss(animated: true) { self.onDismiss?() }
    }

    @objc private func stopTapped() {
        let callback = onStop
        dismiss(animated: true) {
            callback?()
            self.onDismiss?()
        }
    }

    @objc private func startTapped() {
        let index = max(0, min(segmented.selectedSegmentIndex, intervals.count - 1))
        let interval = intervals[index]
        let repeatAll = repeatSwitch.isOn
        let shuffle = shuffleSwitch.isOn
        let callback = onStart
        dismiss(animated: true) {
            callback?(interval, repeatAll, shuffle, self.selectedTransition)
            self.onDismiss?()
        }
    }
}
