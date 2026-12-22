import UIKit
import AVFoundation

final class MediaPlayerViewController: UIViewController, UIGestureRecognizerDelegate {

    private enum PanMode {
        case none
        case undecided
        case page
        case brightness
        case volume
    }

    private let items: [MediaItem]
    private var currentIndex: Int

    private let stageView = UIView()
    private let playerContainer = UIView()
    private let imageView = UIImageView()
    private var playerLayer: AVPlayerLayer?
    private var player: AVPlayer?

    private let backButton = UIButton(type: .system)
    private let slideshowButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)

    private var zoomScale: CGFloat = 1
    private var pinchStartScale: CGFloat = 1
    private var panMode: PanMode = .none
    private var panStartBrightness: CGFloat = 0.5
    private var panStartVolume: Float = 1
    private var lastVolume: Float = 1

    private var speedIndex = 0
    private let speeds: [Float] = [1.0, 1.5, 2.0]
    private var playbackSpeed: Float = 1.0

    private var loadToken = 0

    private var slideshowActive = false
    private var slideshowTimer: Timer?
    private var slideIntervalMs = 4000
    private var slideRepeat = false
    private var slideShuffle = false

    init(items: [MediaItem], startIndex: Int) {
        self.items = items
        if items.isEmpty {
            self.currentIndex = 0
        } else {
            self.currentIndex = max(0, min(startIndex, items.count - 1))
        }
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        slideshowTimer?.invalidate()
    }

    override var prefersStatusBarHidden: Bool {
        return true
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        return .fade
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        return .allButUpsideDown
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        setupViews()
        setupGestures()
        loadSlideshowPrefs()
        if !items.isEmpty {
            showItem(at: currentIndex)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.interactivePopGestureRecognizer?.isEnabled = false
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent {
            navigationController?.setNavigationBarHidden(false, animated: animated)
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController == nil {
            cleanup()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer?.frame = playerContainer.bounds
    }

    // MARK: - Views

    private func setupViews() {
        stageView.backgroundColor = .black
        stageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stageView)

        playerContainer.backgroundColor = .black
        playerContainer.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(playerContainer)

        imageView.backgroundColor = .black
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(imageView)

        NSLayoutConstraint.activate([
            stageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stageView.topAnchor.constraint(equalTo: view.topAnchor),
            stageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            playerContainer.leadingAnchor.constraint(equalTo: stageView.leadingAnchor),
            playerContainer.trailingAnchor.constraint(equalTo: stageView.trailingAnchor),
            playerContainer.topAnchor.constraint(equalTo: stageView.topAnchor),
            playerContainer.bottomAnchor.constraint(equalTo: stageView.bottomAnchor),

            imageView.leadingAnchor.constraint(equalTo: stageView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: stageView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: stageView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: stageView.bottomAnchor)
        ])

        styleCircleButton(backButton, symbol: "chevron.left")
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        styleCircleButton(slideshowButton, symbol: "play.rectangle")
        slideshowButton.addTarget(self, action: #selector(slideshowTapped), for: .touchUpInside)

        speedButton.setTitle("1x", for: .normal)
        speedButton.setTitleColor(.white, for: .normal)
        speedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        speedButton.backgroundColor = UIColor(white: 0, alpha: 0.45)
        speedButton.layer.cornerRadius = 22
        speedButton.translatesAutoresizingMaskIntoConstraints = false
        speedButton.addTarget(self, action: #selector(speedTapped), for: .touchUpInside)
        speedButton.isHidden = true

        view.addSubview(backButton)
        view.addSubview(slideshowButton)
        view.addSubview(speedButton)

        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            backButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),

            slideshowButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            slideshowButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            slideshowButton.widthAnchor.constraint(equalToConstant: 44),
            slideshowButton.heightAnchor.constraint(equalToConstant: 44),

            speedButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            speedButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            speedButton.widthAnchor.constraint(equalToConstant: 44),
            speedButton.heightAnchor.constraint(equalToConstant: 44)
        ])
        updateSlideshowButton()
    }

    private func styleCircleButton(_ button: UIButton, symbol: String) {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .white
        button.backgroundColor = UIColor(white: 0, alpha: 0.45)
        button.layer.cornerRadius = 22
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func setupGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)
    }

    // MARK: - Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl {
            return false
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            return zoomScale <= 1.01
        }
        if gestureRecognizer is UIPinchGestureRecognizer {
            guard items.indices.contains(currentIndex) else { return false }
            return items[currentIndex].kind == .image
        }
        return true
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        let location = gesture.location(in: view)
        let width = max(1, view.bounds.width)
        let height = max(1, view.bounds.height)

        switch gesture.state {
        case .began:
            panMode = .undecided
            panStartBrightness = currentBrightness()
            panStartVolume = player?.volume ?? lastVolume
        case .changed:
            if panMode == .undecided {
                if abs(translation.x) > 8 && abs(translation.x) > abs(translation.y) {
                    panMode = location.y < height / 2 ? .brightness : .volume
                } else if abs(translation.y) > 8 && abs(translation.y) >= abs(translation.x) {
                    panMode = .page
                }
            }
            switch panMode {
            case .page:
                if items.count > 1 {
                    stageView.transform = CGAffineTransform(translationX: 0, y: translation.y * 0.9)
                }
            case .brightness:
                let delta = translation.x / width
                setBrightness(panStartBrightness + delta)
            case .volume:
                let delta = Float(translation.x / width)
                let value = max(0, min(1, panStartVolume + delta))
                lastVolume = value
                player?.volume = value
            default:
                break
            }
        case .ended, .cancelled, .failed:
            if panMode == .page {
                let velocityY = gesture.velocity(in: view).y
                let threshold = height * 0.18
                if (translation.y < -threshold || velocityY < -800) && currentIndex < items.count - 1 {
                    switchTo(currentIndex + 1, direction: -1)
                } else if (translation.y > threshold || velocityY > 800) && currentIndex > 0 {
                    switchTo(currentIndex - 1, direction: 1)
                } else {
                    UIView.animate(withDuration: 0.25, delay: 0,
                                   usingSpringWithDamping: 0.85, initialSpringVelocity: 0.5,
                                   options: []) {
                        self.stageView.transform = .identity
                    }
                }
            }
            panMode = .none
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard items.indices.contains(currentIndex), items[currentIndex].kind == .image else { return }
        switch gesture.state {
        case .began:
            pinchStartScale = zoomScale
        case .changed:
            let scale = max(1, min(3, pinchStartScale * gesture.scale))
            zoomScale = scale
            imageView.transform = CGAffineTransform(scaleX: scale, y: scale)
        case .ended, .cancelled, .failed:
            if zoomScale <= 1.02 {
                zoomScale = 1
                UIView.animate(withDuration: 0.2) {
                    self.imageView.transform = .identity
                }
            }
        default:
            break
        }
    }

    private func currentBrightness() -> CGFloat {
        if let screen = view.window?.windowScene?.screen {
            return screen.brightness
        }
        return UIScreen.main.brightness
    }

    private func setBrightness(_ value: CGFloat) {
        let brightness = max(0.05, min(1.0, value))
        if let screen = view.window?.windowScene?.screen {
            screen.brightness = brightness
        } else {
            UIScreen.main.brightness = brightness
        }
    }

    // MARK: - Media display

    private func showItem(at index: Int) {
        guard items.indices.contains(index) else { return }
        currentIndex = index
        let item = items[index]

        if slideshowActive && item.kind == .video {
            stopSlideshow()
        }

        loadToken += 1
        let token = loadToken
        zoomScale = 1
        stageView.transform = .identity
        imageView.transform = .identity
        imageView.image = nil
        imageView.isHidden = true

        player?.pause()
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        player = nil
        playerContainer.isHidden = true
        speedButton.isHidden = item.kind != .video

        updateSlideshowButton()

        if item.kind == .image {
            imageView.isHidden = false
            let bounds = view.bounds.width > 0 ? view.bounds : UIScreen.main.bounds
            let screenScale = UIScreen.main.scale
            let maxDimension = max(720, min(4096, max(bounds.width, bounds.height) * screenScale))
            DispatchQueue.global(qos: .userInitiated).async {
                let image = ImageLoader.load(item: item, maxDimension: maxDimension)
                DispatchQueue.main.async {
                    guard token == self.loadToken else { return }
                    self.imageView.image = image
                }
            }
            if slideshowActive {
                scheduleSlideshow()
            }
        } else {
            playVideo(item)
        }
    }

    private func playVideo(_ item: MediaItem) {
        let token = loadToken
        if let local = item.localURL {
            startPlayback(url: local, token: token)
            return
        }
        guard let remote = item.remoteURL else { return }
        // 远程视频经本机回环代理播放，解决 Basic 鉴权与自签名 HTTPS 证书问题
        LocalMediaProxy.shared.localURL(for: remote, headers: item.headers) { [weak self] proxyURL in
            guard let self = self, self.loadToken == token else { return }
            if let proxyURL = proxyURL {
                self.startPlayback(url: proxyURL, token: token)
            } else {
                self.startPlayback(url: remote, token: token, headers: item.headers)
            }
        }
    }

    private func startPlayback(url: URL, token: Int, headers: [String: String] = [:]) {
        guard token == loadToken else { return }
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset: AVURLAsset
        if options.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: options)
        }
        let newPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        newPlayer.volume = lastVolume
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        playerContainer.isHidden = false
        let layer = AVPlayerLayer(player: newPlayer)
        layer.videoGravity = .resizeAspect
        layer.frame = playerContainer.bounds
        playerContainer.layer.addSublayer(layer)
        playerLayer = layer
        player = newPlayer
        updateSpeedButtonTitle()
        if playbackSpeed == 1.0 {
            newPlayer.play()
        } else {
            newPlayer.playImmediately(atRate: playbackSpeed)
        }
    }

    private func cleanup() {
        stopSlideshow()
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
    }

    // MARK: - Switching

    private func switchTo(_ index: Int, direction: CGFloat) {
        guard items.indices.contains(index), index != currentIndex else {
            if index == currentIndex && slideshowActive {
                scheduleSlideshow()
            }
            return
        }
        let height = max(1, view.bounds.height)
        let offset = height * direction
        stageView.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseIn]) {
            self.stageView.transform = CGAffineTransform(translationX: 0, y: offset)
        } completion: { _ in
            self.showItem(at: index)
            self.stageView.transform = CGAffineTransform(translationX: 0, y: -offset * 0.25)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                self.stageView.transform = .identity
            }
        }
    }

    @objc private func goBack() {
        cleanup()
        if let navigation = navigationController, navigation.viewControllers.first !== self {
            navigation.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    // MARK: - Speed

    @objc private func speedTapped() {
        speedIndex = (speedIndex + 1) % speeds.count
        playbackSpeed = speeds[speedIndex]
        updateSpeedButtonTitle()
        if let player = player, player.timeControlStatus == .playing {
            player.rate = playbackSpeed
        }
    }

    private func updateSpeedButtonTitle() {
        let value = playbackSpeed
        let text: String
        if value == floor(value) {
            text = "\(Int(value))x"
        } else {
            text = "\(value)x"
        }
        speedButton.setTitle(text, for: .normal)
    }

    // MARK: - Slideshow

    private func loadSlideshowPrefs() {
        let defaults = UserDefaults.standard
        let stored = (defaults.object(forKey: "slideshow_interval") as? Int) ?? 4000
        slideIntervalMs = [2000, 3000, 4000, 5000, 10000, 15000].contains(stored) ? stored : 4000
        slideRepeat = ((defaults.object(forKey: "slideshow_repeat") as? Int) ?? 0) == 1
        slideShuffle = defaults.bool(forKey: "slideshow_shuffle")
    }

    private func saveSlideshowPrefs() {
        let defaults = UserDefaults.standard
        defaults.set(slideIntervalMs, forKey: "slideshow_interval")
        defaults.set(slideRepeat ? 1 : 0, forKey: "slideshow_repeat")
        defaults.set(slideShuffle, forKey: "slideshow_shuffle")
    }

    @objc private func slideshowTapped() {
        if slideshowActive {
            stopSlideshow()
        } else {
            presentSlideshowOptions()
        }
    }

    private func presentSlideshowOptions() {
        loadSlideshowPrefs()
        let options = SlideshowOptionsViewController()
        options.initialIntervalSeconds = slideIntervalMs / 1000
        options.initialRepeat = slideRepeat
        options.initialShuffle = slideShuffle
        options.onStart = { [weak self] seconds, repeatAll, shuffle in
            guard let self = self else { return }
            self.slideIntervalMs = seconds * 1000
            self.slideRepeat = repeatAll
            self.slideShuffle = shuffle
            self.saveSlideshowPrefs()
            self.startSlideshow()
        }
        let navigation = UINavigationController(rootViewController: options)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    private func startSlideshow() {
        guard items.contains(where: { $0.kind == .image }) else { return }
        slideshowActive = true
        updateSlideshowButton()
        scheduleSlideshow()
    }

    private func scheduleSlideshow() {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        guard slideshowActive,
              items.indices.contains(currentIndex),
              items[currentIndex].kind == .image else {
            return
        }
        let interval = max(1.0, TimeInterval(slideIntervalMs) / 1000.0)
        slideshowTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            self?.advanceSlideshow()
        }
    }

    private func stopSlideshow() {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        if slideshowActive {
            slideshowActive = false
            updateSlideshowButton()
        }
    }

    private func updateSlideshowButton() {
        slideshowButton.tintColor = slideshowActive
            ? UIColor(red: 1.0, green: 0.76, blue: 0.03, alpha: 1.0)
            : .white
    }

    private func advanceSlideshow() {
        guard slideshowActive else { return }
        let imageIndices = items.indices.filter { items[$0].kind == .image }
        guard !imageIndices.isEmpty else {
            stopSlideshow()
            return
        }
        var next: Int?
        if slideShuffle && imageIndices.count > 1 {
            let candidates = imageIndices.filter { $0 != currentIndex }
            next = candidates.randomElement()
        } else if let after = imageIndices.first(where: { $0 > currentIndex }) {
            next = after
        } else if slideRepeat {
            next = imageIndices.first
        }
        guard let target = next else {
            stopSlideshow()
            return
        }
        if target == currentIndex {
            scheduleSlideshow()
        } else {
            switchTo(target, direction: -1)
        }
    }
}
