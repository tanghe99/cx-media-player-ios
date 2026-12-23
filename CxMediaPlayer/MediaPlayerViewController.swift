import UIKit
import AVFoundation

final class MediaPlayerViewController: UIViewController, UIGestureRecognizerDelegate {

    private enum PanMode {
        case none
        case undecided
        case page
        case brightness
        case volume
        case zoomPan
    }

    private let items: [MediaItem]
    private var currentIndex: Int

    private let stageView = UIView()
    /// 9:16 竖版画框：所有画面层都贴着它铺满，画框高度就是上下滑分页的一屏间距，
    /// 相邻两屏首尾相接、垂直方向没有黑边；宽度超出屏幕的部分由 stageView 裁掉。
    private let mediaFrame = UIView()
    private var mediaFrameWidth: NSLayoutConstraint?
    /// 独立的点击接收层：置于控件层之下，保证 4K 缓冲时单击也能显示菜单
    private let tapArea = UIView()
    private var tapGesture: UITapGestureRecognizer?
    private let playerContainer = UIView()
    private let imageView = UIImageView()
    /// 滑屏渐变过渡用的第二个画面 view：与 imageView 完全重叠，靠 alpha 交叉渐变
    private let nextImageView = UIImageView()
    private var playerLayer: AVPlayerLayer?
    private var player: AVPlayer?

    // MARK: Controls overlay（布局参考安卓版：顶部返回/标题/更多，右侧锁定/收起，底部进度+两排功能键）
    private let controlsContainer = UIView()
    private let topBar = UIView()
    private let topGradient = CAGradientLayer()
    private let bottomGradient = CAGradientLayer()
    private let titleLabel = UILabel()
    private let backButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let bottomPanel = UIView()
    private let positionLabel = UILabel()
    private let durationLabel = UILabel()
    private let progressSlider = UISlider()
    private let prevButton = UIButton(type: .system)
    private let rewindButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let repeatButton = UIButton(type: .system)
    private let shuffleButton = UIButton(type: .system)
    private let fitButton = UIButton(type: .system)
    private let rotateButton = UIButton(type: .system)
    private var videoShuffle = false

    // MARK: 亮度/音量显示条
    private enum RepeatMode: Int {
        case all = 0   // 全部重复
        case one = 1   // 单一重复
        case off = 2   // 顺序播放
    }

    private let levelHUD = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    private let levelIcon = UIImageView()
    private let levelLabel = UILabel()
    private let levelTrack = UIView()
    private let levelFill = UIView()
    private var levelFillWidth: NSLayoutConstraint?
    private var levelHideTimer: Timer?

    // MARK: Loading
    private let loadingView = UIView()
    private let loadingSpinner = UIActivityIndicatorView(style: .large)
    private let loadingLabel = UILabel()

    // MARK: Gesture / zoom state
    private var zoomScale: CGFloat = 1
    private var zoomTranslation: CGPoint = .zero
    private var pinchStartScale: CGFloat = 1
    private var pinchStartTranslation: CGPoint = .zero
    private var pinchStartPoint: CGPoint = .zero
    /// 捏合缩小时跟手的轻微预览缩量（0~1），超过阈值即切到完整原画幅
    private var pinchShrink: CGFloat = 0
    /// 捏合产生的临时「原画幅」态：不改变 UserDefaults 里的默认填充偏好，
    /// 切换素材或开始分页时自动回到 9:16 填充态，保证上下滑依旧没有黑色间隔
    private var fullFrameMode = false
    private var effectiveFillMode: Bool { videoFillMode && !fullFrameMode }
    /// 9:16 画框内的模糊延展背景：仅在完整原画幅态显示，避免缩小后露出死黑
    private let frameBackdrop = UIView()
    private let frameBackdropImage = UIImageView()
    private var panMode: PanMode = .none
    private var panAxisHorizontal = false
    private var panStartBrightness: CGFloat = 0.5
    private var panStartVolume: Float = 1
    private var panStartTranslation: CGPoint = .zero
    private var lastVolume: Float = 1

    // MARK: Playback state
    private var speedIndex = 0
    private let speeds: [Float] = [1.0, 1.5, 2.0]
    private var playbackSpeed: Float = 1.0
    private var repeatMode: RepeatMode = .off
    private var videoFillMode = false
    private var isScrubbing = false
    /// 拖动中暂存目标位置，松手只提交一次 seek
    private var pendingSeekFraction: Double?
    /// seek 后短时间内忽略解码器回报的旧进度，避免滑块回跳造成的「反应慢」
    private var seekIgnoreUntil: Date = .distantPast

    private var loadToken = 0
    private var itemObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var durationObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var resourceLoader: WebDAVResourceLoader?
    private var streamingRemote = false
    private var currentMediaItem: MediaItem?

    // MARK: VLC 解码（WebM/MKV/AVI/4K 高码率等 AVFoundation 不支持的格式）
    private var vlc: VLCPlaybackBackend?
    private var vlcMode = false
    private var vlcFallbackUsed = false
    private var proxyMode = false
    private var directFallbackUsed = false
    private var downloadFallbackUsed = false

    // MARK: Controls auto-hide
    private var controlsVisible = true
    private var controlsHideTimer: Timer?
    private var isPinching = false
    private var controlsAnimationGeneration = 0

    // MARK: Slideshow
    private var slideshowActive = false
    private var slideshowTimer: Timer?
    private var slideIntervalMs = 4000
    private var slideRepeat = false
    private var slideShuffle = false
    private var slideTransition: SlideshowTransition = .slide

    // MARK: 双 view 渐变过渡状态
    private var dualFadeToken = 0
    private var dualFadeTargetIndex: Int?
    private var dualFadeImage: UIImage?
    private var dualFadeProgress: CGFloat = 0
    private var dualFadeDirection: CGFloat = 1   // 下一画面进入方向：+1 从右/下，−1 从左/上
    private var dualFadeVertical = false         // 上下滑时第二画面沿 Y 轴进入
    /// 抖音式整屏分页：两个画面相距一屏、随手指 1:1 推动，不做交叉淡入
    private var dualFadePaging = false
    private var dualFadeInteractive = false
    /// 视频切换后留存的过渡封面，等播放器出帧再淡出
    private var transitionCoverToken = 0
    private var coverInstalledAt: Date = .distantPast
    /// 预取的相邻素材画面（只保留 currentIndex ± 1），让抖音式滑动一开始就有第二画面
    private var neighborCovers: [Int: UIImage] = [:]
    private var prefetchToken = 0

    private let accentColor = UIColor(red: 0.32, green: 0.60, blue: 1.0, alpha: 1.0)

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
        controlsHideTimer?.invalidate()
        levelHideTimer?.invalidate()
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
        if let stored = UserDefaults.standard.object(forKey: "video_repeat_mode") as? Int,
           let mode = RepeatMode(rawValue: stored) {
            repeatMode = mode
        } else if UserDefaults.standard.bool(forKey: "video_repeat") {
            repeatMode = .all
        }
        // 默认按 9:16 竖版填充（抖音式满屏），用户仍可用 aspectratio 按钮切回完整显示
        videoFillMode = UserDefaults.standard.object(forKey: "video_fill_mode") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "video_fill_mode")
        videoShuffle = UserDefaults.standard.bool(forKey: "video_shuffle")
        updateFunctionButtons()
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
        // 9:16 竖版画框随屏幕尺寸与旋转更新（值不变时不重复触发布局）
        let targetWidth = mediaFrameSize().width
        if let constraint = mediaFrameWidth, abs(constraint.constant - targetWidth) > 0.5 {
            constraint.constant = targetWidth
        }
        playerLayer?.frame = playerContainer.bounds
        vlc?.layout()
        topGradient.frame = topBar.bounds
        bottomGradient.frame = bottomPanel.bounds
    }

    // MARK: - Views

    /// 9:16 竖版画框尺寸：高度铺满屏幕（即上下滑一屏的间距），宽度按 9:16 且不小于屏宽
    private func mediaFrameSize() -> CGSize {
        let bounds = view.bounds.width > 0 ? view.bounds : UIScreen.main.bounds
        return CGSize(width: max(bounds.width, bounds.height * 9 / 16), height: bounds.height)
    }

    private func setupViews() {
        stageView.backgroundColor = .black
        // 不能 clipsToBounds：第二画面固定在 ±一屏处，靠 stageView 位移带进屏幕；
        // 画框比屏幕宽出的部分由窗口自然裁切即可
        stageView.clipsToBounds = false
        stageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stageView)

        mediaFrame.backgroundColor = .clear
        mediaFrame.isUserInteractionEnabled = false
        mediaFrame.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(mediaFrame)

        // 画框最底层的模糊延展背景：显示完整原画幅时，用它填满画面之外的区域，
        // 避免纯黑留白；默认 9:16 填充态下完全透明，不影响无黑间隔的滑屏
        frameBackdrop.alpha = 0
        frameBackdrop.isUserInteractionEnabled = false
        frameBackdrop.clipsToBounds = true
        frameBackdrop.translatesAutoresizingMaskIntoConstraints = false
        frameBackdropImage.contentMode = .scaleAspectFill
        frameBackdropImage.clipsToBounds = true
        frameBackdropImage.translatesAutoresizingMaskIntoConstraints = false
        frameBackdrop.addSubview(frameBackdropImage)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        blur.isUserInteractionEnabled = false
        blur.translatesAutoresizingMaskIntoConstraints = false
        frameBackdrop.addSubview(blur)
        let dim = UIView()
        dim.backgroundColor = UIColor(white: 0.03, alpha: 0.38)
        dim.isUserInteractionEnabled = false
        dim.translatesAutoresizingMaskIntoConstraints = false
        frameBackdrop.addSubview(dim)
        NSLayoutConstraint.activate([
            frameBackdropImage.leadingAnchor.constraint(equalTo: frameBackdrop.leadingAnchor),
            frameBackdropImage.trailingAnchor.constraint(equalTo: frameBackdrop.trailingAnchor),
            frameBackdropImage.topAnchor.constraint(equalTo: frameBackdrop.topAnchor),
            frameBackdropImage.bottomAnchor.constraint(equalTo: frameBackdrop.bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: frameBackdrop.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: frameBackdrop.trailingAnchor),
            blur.topAnchor.constraint(equalTo: frameBackdrop.topAnchor),
            blur.bottomAnchor.constraint(equalTo: frameBackdrop.bottomAnchor),
            dim.leadingAnchor.constraint(equalTo: frameBackdrop.leadingAnchor),
            dim.trailingAnchor.constraint(equalTo: frameBackdrop.trailingAnchor),
            dim.topAnchor.constraint(equalTo: frameBackdrop.topAnchor),
            dim.bottomAnchor.constraint(equalTo: frameBackdrop.bottomAnchor)
        ])
        mediaFrame.addSubview(frameBackdrop)

        playerContainer.backgroundColor = .black
        playerContainer.clipsToBounds = true
        playerContainer.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(playerContainer)

        imageView.backgroundColor = .black
        imageView.contentMode = effectiveFillMode ? .scaleAspectFill : .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(imageView)

        // 第二画面：透明背景只让图片内容淡入，避免整块黑底盖住旧画面
        nextImageView.backgroundColor = .clear
        nextImageView.contentMode = effectiveFillMode ? .scaleAspectFill : .scaleAspectFit
        nextImageView.clipsToBounds = true
        nextImageView.isUserInteractionEnabled = false
        nextImageView.alpha = 0
        nextImageView.isHidden = true
        nextImageView.translatesAutoresizingMaskIntoConstraints = false
        stageView.addSubview(nextImageView)

        tapArea.backgroundColor = .clear
        tapArea.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tapArea)

        let frameWidth = mediaFrame.widthAnchor.constraint(equalToConstant: mediaFrameSize().width)
        mediaFrameWidth = frameWidth
        NSLayoutConstraint.activate([
            stageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stageView.topAnchor.constraint(equalTo: view.topAnchor),
            stageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // 9:16 竖版画框：高 = 屏高（也就是上下滑一屏的间距），宽 = 屏高 × 9/16，
            // 但至少等于屏宽；居中后垂直方向铺满，两屏首尾相接没有黑色间隔
            mediaFrame.centerXAnchor.constraint(equalTo: stageView.centerXAnchor),
            mediaFrame.centerYAnchor.constraint(equalTo: stageView.centerYAnchor),
            mediaFrame.heightAnchor.constraint(equalTo: stageView.heightAnchor),
            frameWidth,

            frameBackdrop.leadingAnchor.constraint(equalTo: mediaFrame.leadingAnchor),
            frameBackdrop.trailingAnchor.constraint(equalTo: mediaFrame.trailingAnchor),
            frameBackdrop.topAnchor.constraint(equalTo: mediaFrame.topAnchor),
            frameBackdrop.bottomAnchor.constraint(equalTo: mediaFrame.bottomAnchor),

            playerContainer.leadingAnchor.constraint(equalTo: mediaFrame.leadingAnchor),
            playerContainer.trailingAnchor.constraint(equalTo: mediaFrame.trailingAnchor),
            playerContainer.topAnchor.constraint(equalTo: mediaFrame.topAnchor),
            playerContainer.bottomAnchor.constraint(equalTo: mediaFrame.bottomAnchor),

            imageView.leadingAnchor.constraint(equalTo: mediaFrame.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: mediaFrame.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: mediaFrame.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: mediaFrame.bottomAnchor),

            nextImageView.leadingAnchor.constraint(equalTo: mediaFrame.leadingAnchor),
            nextImageView.trailingAnchor.constraint(equalTo: mediaFrame.trailingAnchor),
            nextImageView.topAnchor.constraint(equalTo: mediaFrame.topAnchor),
            nextImageView.bottomAnchor.constraint(equalTo: mediaFrame.bottomAnchor),

            tapArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tapArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tapArea.topAnchor.constraint(equalTo: view.topAnchor),
            tapArea.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        setupControlsOverlay()
        setupLoadingView()
        setupLevelHUD()
    }

    private func setupControlsOverlay() {
        controlsContainer.backgroundColor = .clear
        controlsContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controlsContainer)
        NSLayoutConstraint.activate([
            controlsContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controlsContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controlsContainer.topAnchor.constraint(equalTo: view.topAnchor),
            controlsContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // MARK: 顶部栏：返回 / 标题 / 更多（渐变底）
        topBar.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.addSubview(topBar)
        topGradient.colors = [UIColor(white: 0, alpha: 0.62).cgColor, UIColor(white: 0, alpha: 0).cgColor]
        topGradient.startPoint = CGPoint(x: 0.5, y: 0)
        topGradient.endPoint = CGPoint(x: 0.5, y: 1)
        topBar.layer.insertSublayer(topGradient, at: 0)

        styleBarButton(backButton, symbol: "chevron.left", pointSize: 19)
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        styleBarButton(moreButton, symbol: "ellipsis", pointSize: 18)
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)

        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textAlignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowOpacity = 0.45
        titleLabel.layer.shadowRadius = 3
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(backButton)
        topBar.addSubview(titleLabel)
        topBar.addSubview(moreButton)

        // MARK: 底部面板：全宽渐变（进度 + 功能行 + 传输行）
        bottomPanel.backgroundColor = .clear
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.addSubview(bottomPanel)
        bottomGradient.colors = [
            UIColor(white: 0, alpha: 0).cgColor,
            UIColor(white: 0, alpha: 0.55).cgColor,
            UIColor(white: 0, alpha: 0.82).cgColor
        ]
        bottomGradient.locations = [0, 0.35, 1]
        bottomGradient.startPoint = CGPoint(x: 0.5, y: 0)
        bottomGradient.endPoint = CGPoint(x: 0.5, y: 1)
        bottomPanel.layer.insertSublayer(bottomGradient, at: 0)

        positionLabel.text = "00:00"
        durationLabel.text = "--:--"
        for label in [positionLabel, durationLabel] {
            label.textColor = .white
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 42).isActive = true
        }
        positionLabel.textAlignment = .left
        durationLabel.textAlignment = .right

        progressSlider.minimumTrackTintColor = accentColor
        progressSlider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.32)
        progressSlider.setThumbImage(MediaPlayerViewController.circleImage(diameter: 14, color: accentColor), for: .normal)
        progressSlider.translatesAutoresizingMaskIntoConstraints = false
        progressSlider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        progressSlider.addTarget(self, action: #selector(sliderValueChanged(_:)), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(sliderTouchUp),
                                for: [.touchUpInside, .touchUpOutside, .touchCancel])

        // 第一排功能键：随机 / 快退 / 倍速 / 快进 / 循环
        stylePanelButton(shuffleButton, symbol: "shuffle", pointSize: 19)
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)
        stylePanelButton(rewindButton, symbol: "backward.fill", pointSize: 19)
        rewindButton.addTarget(self, action: #selector(rewindTapped), for: .touchUpInside)
        speedButton.setTitle("1X", for: .normal)
        speedButton.setTitleColor(.white, for: .normal)
        speedButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        speedButton.addTarget(self, action: #selector(speedTapped), for: .touchUpInside)
        stylePanelButton(speedButton, symbol: nil, pointSize: 15)
        stylePanelButton(forwardButton, symbol: "forward.fill", pointSize: 19)
        forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)
        stylePanelButton(repeatButton, symbol: "repeat", pointSize: 19)
        repeatButton.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)

        // 第二排传输键：适应屏幕 / 上一个 / 播放暂停 / 下一个 / 旋转
        stylePanelButton(fitButton, symbol: "aspectratio", pointSize: 19)
        fitButton.addTarget(self, action: #selector(fitTapped), for: .touchUpInside)
        stylePanelButton(prevButton, symbol: "backward.end.fill", pointSize: 21)
        prevButton.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
        playPauseButton.backgroundColor = .white
        playPauseButton.tintColor = .black
        playPauseButton.layer.cornerRadius = 28
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        playPauseButton.widthAnchor.constraint(equalToConstant: 56).isActive = true
        playPauseButton.heightAnchor.constraint(equalToConstant: 56).isActive = true
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        stylePanelButton(nextButton, symbol: "forward.end.fill", pointSize: 21)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        stylePanelButton(rotateButton, symbol: "rotate.right", pointSize: 19)
        rotateButton.addTarget(self, action: #selector(rotateTapped), for: .touchUpInside)

        let progressRow = UIStackView(arrangedSubviews: [positionLabel, progressSlider, durationLabel])
        progressRow.axis = .horizontal
        progressRow.alignment = .center
        progressRow.spacing = 8

        let functionsRow = UIStackView(arrangedSubviews: [shuffleButton, rewindButton, speedButton, forwardButton, repeatButton])
        functionsRow.axis = .horizontal
        functionsRow.alignment = .center
        functionsRow.distribution = .equalSpacing
        functionsRow.spacing = 4

        let transportRow = UIStackView(arrangedSubviews: [fitButton, prevButton, playPauseButton, nextButton, rotateButton])
        transportRow.axis = .horizontal
        transportRow.alignment = .center
        transportRow.distribution = .equalSpacing
        transportRow.spacing = 4

        let panelStack = UIStackView(arrangedSubviews: [progressRow, functionsRow, transportRow])
        panelStack.axis = .vertical
        panelStack.alignment = .fill
        panelStack.spacing = 14
        panelStack.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.addSubview(panelStack)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: controlsContainer.topAnchor),
            topBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48),

            backButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 6),
            backButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -2),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),

            moreButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -6),
            moreButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -2),
            moreButton.widthAnchor.constraint(equalToConstant: 44),
            moreButton.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 4),
            titleLabel.trailingAnchor.constraint(equalTo: moreButton.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),

            bottomPanel.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor),
            bottomPanel.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor),
            bottomPanel.bottomAnchor.constraint(equalTo: controlsContainer.bottomAnchor),

            panelStack.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 16),
            panelStack.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -16),
            panelStack.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 16),
            panelStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6)
        ])
        updateSlideshowButton()
    }

    private func setupLoadingView() {
        loadingView.backgroundColor = UIColor(white: 0.06, alpha: 0.82)
        loadingView.layer.cornerRadius = 18
        loadingView.layer.borderWidth = 0.8
        loadingView.layer.borderColor = UIColor(white: 1, alpha: 0.14).cgColor
        loadingView.isHidden = true
        loadingView.isUserInteractionEnabled = false
        loadingView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loadingView)

        loadingSpinner.color = .white
        loadingSpinner.hidesWhenStopped = true
        loadingSpinner.translatesAutoresizingMaskIntoConstraints = false
        loadingView.addSubview(loadingSpinner)

        loadingLabel.textColor = .white
        loadingLabel.font = .systemFont(ofSize: 14, weight: .medium)
        loadingLabel.numberOfLines = 0
        loadingLabel.textAlignment = .center
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        loadingView.addSubview(loadingLabel)

        NSLayoutConstraint.activate([
            loadingView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            loadingView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            loadingView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            loadingSpinner.topAnchor.constraint(equalTo: loadingView.topAnchor, constant: 18),
            loadingSpinner.centerXAnchor.constraint(equalTo: loadingView.centerXAnchor),

            loadingLabel.topAnchor.constraint(equalTo: loadingSpinner.bottomAnchor, constant: 10),
            loadingLabel.leadingAnchor.constraint(equalTo: loadingView.leadingAnchor, constant: 18),
            loadingLabel.trailingAnchor.constraint(equalTo: loadingView.trailingAnchor, constant: -18),
            loadingLabel.bottomAnchor.constraint(equalTo: loadingView.bottomAnchor, constant: -16)
        ])
    }

    private func setupLevelHUD() {
        levelHUD.alpha = 0
        levelHUD.isUserInteractionEnabled = false
        levelHUD.layer.cornerRadius = 14
        levelHUD.clipsToBounds = true
        levelHUD.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(levelHUD)

        let content = levelHUD.contentView
        levelIcon.tintColor = .white
        levelIcon.contentMode = .scaleAspectFit
        levelIcon.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(levelIcon)

        levelLabel.textColor = .white
        levelLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        levelLabel.textAlignment = .left
        levelLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(levelLabel)

        levelTrack.backgroundColor = UIColor(white: 1, alpha: 0.24)
        levelTrack.layer.cornerRadius = 3
        levelTrack.clipsToBounds = true
        levelTrack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(levelTrack)

        levelFill.backgroundColor = .white
        levelFill.layer.cornerRadius = 3
        levelFill.translatesAutoresizingMaskIntoConstraints = false
        levelTrack.addSubview(levelFill)
        levelFillWidth = levelFill.widthAnchor.constraint(equalTo: levelTrack.widthAnchor, multiplier: 0.5)
        levelFillWidth?.isActive = true

        NSLayoutConstraint.activate([
            levelHUD.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            levelHUD.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -70),
            levelHUD.widthAnchor.constraint(equalToConstant: 220),
            levelHUD.heightAnchor.constraint(equalToConstant: 76),

            levelIcon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            levelIcon.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            levelIcon.widthAnchor.constraint(equalToConstant: 24),
            levelIcon.heightAnchor.constraint(equalToConstant: 24),

            levelLabel.leadingAnchor.constraint(equalTo: levelIcon.trailingAnchor, constant: 10),
            levelLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            levelLabel.centerYAnchor.constraint(equalTo: levelIcon.centerYAnchor),

            levelTrack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            levelTrack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            levelTrack.topAnchor.constraint(equalTo: levelIcon.bottomAnchor, constant: 12),
            levelTrack.heightAnchor.constraint(equalToConstant: 6),

            levelFill.leadingAnchor.constraint(equalTo: levelTrack.leadingAnchor),
            levelFill.topAnchor.constraint(equalTo: levelTrack.topAnchor),
            levelFill.bottomAnchor.constraint(equalTo: levelTrack.bottomAnchor)
        ])
    }

    /// 显示亮度/音量条（value 为 nil 时只显示文字提示，用作模式切换提示）
    private func showLevelHUD(symbol: String, title: String, value: CGFloat?, color: UIColor = .white) {
        levelHideTimer?.invalidate()
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        levelIcon.image = UIImage(systemName: symbol, withConfiguration: config)
        levelIcon.tintColor = color
        levelLabel.text = title
        levelTrack.isHidden = value == nil
        if let value = value {
            let ratio = max(0.02, min(1, value))
            levelFillWidth?.isActive = false
            levelFillWidth = levelFill.widthAnchor.constraint(equalTo: levelTrack.widthAnchor, multiplier: ratio)
            levelFillWidth?.isActive = true
            levelFill.backgroundColor = color
            levelHUD.contentView.layoutIfNeeded()
        }
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.levelHUD.alpha = 1
        }
    }

    private func showHint(_ text: String, symbol: String, color: UIColor = .white) {
        showLevelHUD(symbol: symbol, title: text, value: nil, color: color)
        hideLevelHUDSoon(1.1)
    }

    private func hideLevelHUDSoon(_ delay: TimeInterval = 0.9) {
        levelHideTimer?.invalidate()
        levelHideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self?.levelHUD.alpha = 0
            }
        }
    }

    private func styleBarButton(_ button: UIButton, symbol: String, pointSize: CGFloat) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .white
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.45
        button.layer.shadowRadius = 3
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func stylePanelButton(_ button: UIButton, symbol: String?, pointSize: CGFloat) {
        if let symbol = symbol {
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        }
        button.tintColor = .white
        button.backgroundColor = .clear
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 42).isActive = true
        button.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private static func circleImage(diameter: CGFloat, color: UIColor) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            ctx.cgContext.setFillColor(UIColor.white.cgColor)
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            ctx.cgContext.setFillColor(color.cgColor)
            ctx.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    // MARK: - Gestures

    private func setupGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        view.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        view.addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        tapGesture = tap
        tapArea.addGestureRecognizer(tap)
    }

    private func isDescendant(_ candidate: UIView?, of ancestor: UIView) -> Bool {
        var current = candidate
        while let v = current {
            if v === ancestor { return true }
            current = v.superview
        }
        return false
    }

    private func touchHitsControl(_ touch: UITouch) -> Bool {
        guard let touched = touch.view else { return false }
        if touched is UIControl { return true }
        if isDescendant(touched, of: bottomPanel) || isDescendant(touched, of: topBar) { return true }
        // 向上查找是否为某个 UIControl 的子视图（如按钮里的毛玻璃）
        var current: UIView? = touched
        while let v = current {
            if v is UIControl { return true }
            if v === view { break }
            current = v.superview
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 单击层在控件层之下，本身的 touch 不会落在控件上，直接放行
        if let tap = tapGesture, gestureRecognizer === tap { return true }
        // 双指缩放作用于整个画面层，控件层透明区域不应吃掉 pinch 的触摸
        if gestureRecognizer is UIPinchGestureRecognizer { return true }
        if touchHitsControl(touch) { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 双指缩放与单指拖动允许同时识别，避免单指先触发拖动后双指缩放失效
        if gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer {
            return true
        }
        return false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            if isZoomedContent { return true }
            return zoomScale <= 1.01
        }
        if gestureRecognizer is UIPinchGestureRecognizer {
            guard items.indices.contains(currentIndex) else { return false }
            let kind = items[currentIndex].kind
            if kind == .image { return true }
            return kind == .video && (player != nil || vlcMode)
        }
        return true
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        // 用户明确要求：播放时菜单长期隐藏，单击才显示 2 秒。
        // 不再用 toggle 语义，避免 VLC 缓冲抖动导致状态与界面不一致时单击无反应
        setControlsVisible(true, animated: true)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        let location = gesture.location(in: view)
        let width = max(1, view.bounds.width)
        let height = max(1, view.bounds.height)

        switch gesture.state {
        case .began:
            panMode = .undecided
            // 开始分页就回到 9:16 填充态，保证上下滑两屏首尾相接、没有黑色间隔
            if fullFrameMode { setFullFrameMode(false) }
            resetDualFade()
            imageView.layer.removeAllAnimations()
            playerContainer.layer.removeAllAnimations()
            panStartBrightness = currentBrightness()
            panStartVolume = vlcMode ? (vlc?.volume ?? lastVolume) : (player?.volume ?? lastVolume)
            panStartTranslation = zoomTranslation
            if isZoomedContent {
                panMode = .zoomPan
            }
        case .changed:
            if isPinching {
                // 正在双指缩放中，平移交给缩放手势的锚点计算，避免叠加位移抖动
                return
            }
            if gesture.numberOfTouches >= 2 && !isZoomedContent {
                // 未放大时出现双指，取消单指拖动，避免误触亮度/音量/翻页
                if panMode == .page {
                    stageView.transform = .identity
                }
                resetDualFade()
                panMode = .none
                return
            }
            if panMode == .undecided {
                let horizontalDominant = abs(translation.x) > 8 && abs(translation.x) > abs(translation.y)
                let verticalDominant = abs(translation.y) > 8 && abs(translation.y) >= abs(translation.x)
                if slideshowActive {
                    // 幻灯片模式：左右滑换图，上下滑调亮度/音量
                    if horizontalDominant {
                        panMode = .page
                        panAxisHorizontal = true
                    } else if verticalDominant {
                        panMode = location.x < width / 2 ? .brightness : .volume
                        panAxisHorizontal = false
                    }
                } else {
                    if verticalDominant {
                        panMode = .page
                        panAxisHorizontal = false
                    } else if horizontalDominant {
                        panMode = location.y < height / 2 ? .brightness : .volume
                        panAxisHorizontal = true
                    }
                }
                if panMode == .page && controlsVisible {
                    setControlsVisible(false, animated: true)
                }
            }
            // 缩放结束后若还有手指停留在屏幕上，无缝接着平移
            if panMode == .none && !isPinching && isZoomedContent {
                panMode = .zoomPan
                panStartTranslation = zoomTranslation
                gesture.setTranslation(.zero, in: view)
            }
            switch panMode {
            case .page:
                if items.count > 1 {
                    if panAxisHorizontal {
                        // 幻灯片模式：两个画面 view 随手指交叉渐变，位移仍保留跟手感
                        if slideshowActive {
                            updateInteractiveDualFade(translation: translation.x, extent: width, vertical: false)
                        }
                        stageView.transform = CGAffineTransform(translationX: translation.x * 0.55, y: 0)
                    } else {
                        // 抖音式上下刷：相邻素材画面固定在当前画面下方/上方一屏处，
                        // 整个 stage 随手指 1:1 位移，两个 view 一起推入/推出，无淡入淡出
                        let forward = translation.y < 0
                        let expected = currentIndex + (forward ? 1 : -1)
                        let canPage = items.indices.contains(expected)
                        if canPage {
                            updateInteractiveDualFade(translation: translation.y, extent: height, vertical: true)
                        }
                        // 首条/末条没有相邻画面时给橡胶阻尼，不露出黑边
                        let factor: CGFloat = canPage ? 1 : 0.3
                        stageView.transform = CGAffineTransform(translationX: 0, y: translation.y * factor)
                    }
                }
            case .brightness:
                let delta = panAxisHorizontal ? translation.x / width : translation.y / height
                let raw = panStartBrightness + delta
                setBrightness(raw)
                let value = max(0.05, min(1.0, raw))
                showLevelHUD(symbol: "sun.max.fill",
                             title: String(format: "亮度 %d%%", Int((value * 100).rounded())),
                             value: value, color: .systemYellow)
            case .volume:
                let delta = Float(panAxisHorizontal ? translation.x / width : translation.y / height)
                let value = max(0, min(1, panStartVolume + delta))
                lastVolume = value
                player?.volume = value
                vlc?.volume = value
                showLevelHUD(symbol: "speaker.wave.2.fill",
                             title: String(format: "音量 %d%%", Int((value * 100).rounded())),
                             value: CGFloat(value))
            case .zoomPan:
                // 放大后拖动图片查看细节
                let target = CGPoint(x: panStartTranslation.x + translation.x,
                                     y: panStartTranslation.y + translation.y)
                zoomTranslation = clampedZoomTranslation(target, scale: zoomScale)
                applyZoomTransform()
            default:
                break
            }
        case .ended, .cancelled, .failed:
            if panMode == .page {
                if panAxisHorizontal {
                    let velocityX = gesture.velocity(in: view).x
                    let threshold = width * 0.18
                    if (translation.x < -threshold || velocityX < -800) && currentIndex < items.count - 1 {
                        commitPageSwitch(to: currentIndex + 1, horizontal: true)
                    } else if (translation.x > threshold || velocityX > 800) && currentIndex > 0 {
                        commitPageSwitch(to: currentIndex - 1, horizontal: true)
                    } else {
                        UIView.animate(withDuration: 0.25, delay: 0,
                                       usingSpringWithDamping: 0.85, initialSpringVelocity: 0.5,
                                       options: [.beginFromCurrentState]) {
                            self.stageView.transform = .identity
                            self.nextImageView.alpha = 0
                            self.nextImageView.transform = .identity
                            self.imageView.alpha = 1
                        } completion: { _ in
                            self.resetDualFade()
                            // 手势取消可能打断自动渐变，重新排下一次切换
                            if self.slideshowActive { self.scheduleSlideshow() }
                        }
                    }
                } else {
                    // 抖音式吸附：短距离或快速甩动即翻页，未达标回弹到当前画面
                    let velocityY = gesture.velocity(in: view).y
                    let threshold = height * 0.12
                    if (translation.y < -threshold || velocityY < -600) && currentIndex < items.count - 1 {
                        commitPageSwitch(to: currentIndex + 1, horizontal: false)
                    } else if (translation.y > threshold || velocityY > 600) && currentIndex > 0 {
                        commitPageSwitch(to: currentIndex - 1, horizontal: false)
                    } else {
                        UIView.animate(withDuration: 0.24, delay: 0,
                                       usingSpringWithDamping: 0.9, initialSpringVelocity: 0.4,
                                       options: [.beginFromCurrentState]) {
                            self.stageView.transform = .identity
                        } completion: { _ in
                            self.resetDualFade()
                            if self.slideshowActive { self.scheduleSlideshow() }
                        }
                    }
                }
            } else if panMode == .zoomPan {
                let velocity = gesture.velocity(in: view)
                let speed = hypot(velocity.x, velocity.y)
                if speed > 80 {
                    // 松手后带惯性继续滑动，限制在画面边界内
                    let projected = CGPoint(x: panStartTranslation.x + translation.x + velocity.x * 0.16,
                                            y: panStartTranslation.y + translation.y + velocity.y * 0.16)
                    let target = clampedZoomTranslation(projected, scale: zoomScale)
                    animateZoomTranslation(to: target, duration: 0.32)
                } else {
                    zoomTranslation = clampedZoomTranslation(zoomTranslation, scale: zoomScale)
                    applyZoomTransform()
                }
            }
            if panMode == .brightness || panMode == .volume {
                hideLevelHUDSoon()
            }
            panMode = .none
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard items.indices.contains(currentIndex) else { return }
        let kind = items[currentIndex].kind
        // 4K WebM 等由 VLC 后端解码，此时 AVPlayer 为 nil；必须与
        // gestureRecognizerShouldBegin 的判定保持一致，否则双指缩放/移动直接失效
        guard kind == .image || (kind == .video && (player != nil || vlcMode)) else { return }
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        switch gesture.state {
        case .began:
            isPinching = true
            panMode = .none
            stageView.transform = .identity
            imageView.layer.removeAllAnimations()
            playerContainer.layer.removeAllAnimations()
            if controlsVisible {
                setControlsVisible(false, animated: true)
            }
            pinchStartScale = zoomScale
            pinchStartTranslation = zoomTranslation
            pinchStartPoint = gesture.location(in: view)
        case .changed:
            // 捏合缩小：先给一点跟手的画面回缩 + 淡入延展背景，
            // 缩到阈值就切换到「完整原画幅」（不再裁切），松手按幅度吸附
            if gesture.scale < 1 && zoomScale <= 1.01 && effectiveFillMode {
                let progress = max(0, min(1, (1 - gesture.scale) / 0.18))
                pinchShrink = progress
                updateFrameBackdropIfNeeded()
                setFrameBackdropVisible(true)
                applyZoomTransform()
                if gesture.scale <= 0.82 {
                    setFullFrameMode(true)
                }
                return
            }
            // 完整原画幅态下双指张开：回到 9:16 填充态
            if fullFrameMode && gesture.scale > 1.12 {
                setFullFrameMode(false)
                return
            }
            let newScale = max(1, min(4, pinchStartScale * gesture.scale))
            if newScale <= 1.005 {
                zoomScale = 1
                zoomTranslation = .zero
                applyZoomTransform()
                return
            }
            // 以双指起始中心为缩放锚点：同时支持双指开合缩放与双指平行移动画面
            let point = gesture.location(in: view)
            let qx = (pinchStartPoint.x - center.x - pinchStartTranslation.x) / pinchStartScale
            let qy = (pinchStartPoint.y - center.y - pinchStartTranslation.y) / pinchStartScale
            var tx = point.x - center.x - newScale * qx
            var ty = point.y - center.y - newScale * qy
            if !tx.isFinite { tx = pinchStartTranslation.x }
            if !ty.isFinite { ty = pinchStartTranslation.y }
            zoomScale = newScale
            zoomTranslation = clampedZoomTranslation(CGPoint(x: tx, y: ty), scale: newScale)
            applyZoomTransform()
        case .ended, .cancelled, .failed:
            isPinching = false
            if pinchShrink > 0 {
                if pinchShrink >= 0.6 {
                    setFullFrameMode(true)
                } else {
                    pinchShrink = 0
                    setFrameBackdropVisible(false)
                    applyZoomTransform()
                }
                return
            }
            if zoomScale <= 1.02 {
                resetZoom()
            } else {
                zoomTranslation = clampedZoomTranslation(zoomTranslation, scale: zoomScale)
                applyZoomTransform()
            }
        default:
            break
        }
    }

    // MARK: - 画幅：填充 / 完整原画幅

    /// 统一的画幅应用：图片、AVPlayer、VLC 三条链路保持同一显示方式
    private func applyDisplayFillMode() {
        let fill = effectiveFillMode
        let mode: UIView.ContentMode = fill ? .scaleAspectFill : .scaleAspectFit
        imageView.contentMode = mode
        nextImageView.contentMode = mode
        // 原画幅态下画面层自身的黑底会盖住延展背景，必须一起透明
        let backdropColor: UIColor = fill ? .black : .clear
        imageView.backgroundColor = backdropColor
        playerContainer.backgroundColor = backdropColor
        vlc?.videoView.backgroundColor = backdropColor
        playerLayer?.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        vlc?.setFill(fill)
        setFrameBackdropVisible(!fill)
        updateFunctionButtons()
    }

    /// 捏合产生的临时原画幅态：不动 UserDefaults 默认填充偏好，切素材/分页自动复原
    private func setFullFrameMode(_ on: Bool) {
        guard fullFrameMode != on else { return }
        fullFrameMode = on
        resetZoom()
        updateFrameBackdropIfNeeded()
        applyDisplayFillMode()
    }

    /// 右下角画幅按钮：切换的是持久默认偏好
    private func setDefaultFillMode(_ fill: Bool) {
        videoFillMode = fill
        fullFrameMode = false
        UserDefaults.standard.set(fill, forKey: "video_fill_mode")
        resetZoom()
        applyDisplayFillMode()
    }

    private func setFrameBackdropVisible(_ visible: Bool) {
        let target: CGFloat = visible ? 1 : 0
        guard abs(frameBackdrop.alpha - target) > 0.01 else { return }
        UIView.animate(withDuration: 0.18, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.frameBackdrop.alpha = target
        }
    }

    /// 延展背景用当前素材的画面（首帧封面 / 已解码图片），一次赋值不额外解码
    private func updateFrameBackdropIfNeeded() {
        if let image = imageView.image ?? nextImageView.image ?? neighborCovers[currentIndex] {
            frameBackdropImage.image = image
        }
    }

    /// 当前内容（图片或视频画面）是否处于放大状态
    private var isZoomedContent: Bool {
        guard items.indices.contains(currentIndex) else { return false }
        return zoomScale > 1.01
    }

    /// 当前画面层的统一变换：放大倍率 × 捏合缩小时的轻微跟手回缩
    private func contentTransform(_ translation: CGPoint) -> CGAffineTransform {
        let scale = zoomScale * (1 - 0.10 * pinchShrink)
        return CGAffineTransform(translationX: translation.x, y: translation.y)
            .scaledBy(x: scale, y: scale)
    }

    private func applyZoomTransform() {
        let transform = contentTransform(zoomTranslation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isCurrentItemVideo {
            playerContainer.transform = transform
        } else {
            imageView.transform = transform
        }
        CATransaction.commit()
    }

    /// 松手后的惯性滑行：用 UIView 动画平滑过渡到目标位移
    private func animateZoomTranslation(to target: CGPoint, duration: TimeInterval) {
        zoomTranslation = target
        let transform = contentTransform(target)
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            if self.isCurrentItemVideo {
                self.playerContainer.transform = transform
            } else {
                self.imageView.transform = transform
            }
        }
    }

    private func resetZoom() {
        zoomScale = 1
        zoomTranslation = .zero
        pinchShrink = 0
        imageView.transform = .identity
        playerContainer.transform = .identity
    }

    /// 限制放大后的平移范围，避免图片/视频画面被拖出屏幕
    private func clampedZoomTranslation(_ translation: CGPoint, scale: CGFloat) -> CGPoint {
        let bounds = mediaFrameSize()
        guard bounds.width > 0, bounds.height > 0 else { return translation }
        var contentW: CGFloat
        var contentH: CGFloat
        if isCurrentItemVideo {
            // 视频按播放器容器尺寸（aspect fit 后的画面不超过容器）
            contentW = bounds.width
            contentH = bounds.height
        } else if let image = imageView.image, image.size.width > 0, image.size.height > 0 {
            let fitScale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            contentW = image.size.width * fitScale
            contentH = image.size.height * fitScale
        } else {
            return .zero
        }
        let maxX = max(0, (contentW * scale - bounds.width) / 2)
        let maxY = max(0, (contentH * scale - bounds.height) / 2)
        return CGPoint(x: max(-maxX, min(maxX, translation.x)),
                       y: max(-maxY, min(maxY, translation.y)))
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

    // MARK: - Controls visibility

    private var isCurrentItemVideo: Bool {
        return items.indices.contains(currentIndex) && items[currentIndex].kind == .video
    }

    private var isActivelyPlaying: Bool {
        return vlcMode ? (vlc?.isPlaying ?? false) : (player?.timeControlStatus == .playing)
    }

    /// AVFoundation 不支持（或大码率下表现差）的容器，直接用 VLC 解码
    private func requiresVLC(_ name: String) -> Bool {
        return MediaTypes.requiresVLC(forName: name)
    }

    private func setControlsVisible(_ visible: Bool, animated: Bool) {
        if controlsVisible == visible && controlsContainer.isHidden == !visible && controlsContainer.alpha == (visible ? 1 : 0) {
            if visible {
                scheduleAutoHide()
            }
            return
        }
        cancelAutoHide()
        controlsAnimationGeneration += 1
        let generation = controlsAnimationGeneration
        controlsVisible = visible
        if visible {
            controlsContainer.isHidden = false
            controlsContainer.isUserInteractionEnabled = true
        } else {
            controlsContainer.isUserInteractionEnabled = false
        }
        let apply = {
            self.controlsContainer.alpha = visible ? 1 : 0
            self.bottomPanel.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: 14)
            self.topBar.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: -10)
        }
        let complete: (Bool) -> Void = { [weak self] _ in
            guard let self = self, self.controlsAnimationGeneration == generation else { return }
            if !self.controlsVisible {
                self.controlsContainer.isHidden = true
            } else {
                self.scheduleAutoHide()
            }
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0,
                           options: [.beginFromCurrentState, .curveEaseOut, .allowUserInteraction],
                           animations: apply, completion: complete)
        } else {
            apply()
            complete(true)
        }
    }

    private func scheduleAutoHide() {
        cancelAutoHide()
        guard controlsVisible, !isScrubbing else { return }
        // VLC 边下边播时状态会在 Buffering/Playing 抖动，不能拿瞬时状态卡住菜单计时；
        // 原生播放器仍按 timeControlStatus 判断
        if isCurrentItemVideo && !vlcMode {
            guard isActivelyPlaying else { return }
        }
        // 播放期间（图片浏览同样适用）控制菜单只短暂显示 2 秒后自动隐藏，单击屏幕再重新显示 2 秒
        controlsHideTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            self?.setControlsVisible(false, animated: true)
        }
    }

    private func cancelAutoHide() {
        controlsHideTimer?.invalidate()
        controlsHideTimer = nil
    }

    private func handleTimeControlChange() {
        updatePlayPauseIcon()
        guard let player = player else { return }
        if player.timeControlStatus == .playing {
            if controlsVisible {
                scheduleAutoHide()
            }
        } else if player.timeControlStatus == .paused {
            cancelAutoHide()
            if !controlsVisible && !isScrubbing {
                setControlsVisible(true, animated: true)
            }
        }
    }

    private func updatePlayPauseIcon() {
        let playing = vlcMode ? (vlc?.isPlaying ?? false) : (player?.timeControlStatus == .playing)
        let symbol = playing ? "pause.fill" : "play.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        playPauseButton.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
    }

    private func updateTransportButtons() {
        let hasPrev = currentIndex > 0
        let hasNext = currentIndex < items.count - 1
        prevButton.isEnabled = hasPrev
        nextButton.isEnabled = hasNext
        prevButton.alpha = hasPrev ? 1 : 0.3
        nextButton.alpha = hasNext ? 1 : 0.3
    }

    private func updateFunctionButtons() {
        speedButton.setTitle(speedText(playbackSpeed), for: .normal)
        let repeatSymbol: String
        let repeatColor: UIColor
        switch repeatMode {
        case .all:
            repeatSymbol = "repeat"
            repeatColor = accentColor
        case .one:
            repeatSymbol = "repeat.1"
            repeatColor = accentColor
        case .off:
            repeatSymbol = "arrow.forward"
            repeatColor = .white
        }
        repeatButton.setImage(UIImage(systemName: repeatSymbol,
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
                              for: .normal)
        repeatButton.tintColor = repeatColor
        repeatButton.accessibilityLabel = repeatModeTitle(repeatMode)
        let fitSymbol = effectiveFillMode ? "aspectratio.fill" : "aspectratio"
        fitButton.setImage(UIImage(systemName: fitSymbol,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
                            for: .normal)
        fitButton.tintColor = effectiveFillMode ? accentColor : .white
        shuffleButton.tintColor = videoShuffle ? accentColor : .white
    }

    private func speedText(_ value: Float) -> String {
        if value == floor(value) {
            return "\(Int(value))X"
        }
        return String(format: "%.2gX", value)
    }

    // MARK: - Playback controls

    @objc private func playPauseTapped() {
        if vlcMode, let vlc = vlc {
            if vlc.isPlaying {
                vlc.pause()
            } else if vlc.hasEnded {
                vlc.replay()
            } else {
                vlc.play()
            }
            updatePlayPauseIcon()
            scheduleAutoHide()
            return
        }
        guard let player = player else { return }
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            if let item = player.currentItem, item.duration.isNumeric,
               CMTimeCompare(player.currentTime(), item.duration) >= 0 {
                player.seek(to: .zero)
            }
            if playbackSpeed == 1.0 {
                player.play()
            } else {
                player.playImmediately(atRate: playbackSpeed)
            }
        }
        updatePlayPauseIcon()
        scheduleAutoHide()
    }

    @objc private func prevTapped() {
        guard currentIndex > 0 else { return }
        switchTo(currentIndex - 1, direction: 1)
    }

    @objc private func nextTapped() {
        guard currentIndex < items.count - 1 else { return }
        switchTo(currentIndex + 1, direction: -1)
    }

    @objc private func rewindTapped() {
        seek(by: -10)
        scheduleAutoHide()
    }

    @objc private func forwardTapped() {
        seek(by: 10)
        scheduleAutoHide()
    }

    private func seek(by delta: Double) {
        if vlcMode {
            vlc?.seek(by: delta)
            return
        }
        guard let player = player, let item = player.currentItem else { return }
        var target = player.currentTime().seconds + delta
        if !target.isFinite { target = 0 }
        let total = item.duration.seconds
        if total.isFinite && total > 0 {
            target = min(max(0, target), total)
        } else {
            target = max(0, target)
        }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func repeatModeTitle(_ mode: RepeatMode) -> String {
        switch mode {
        case .all: return "全部重复"
        case .one: return "单一重复"
        case .off: return "顺序播放"
        }
    }

    @objc private func repeatTapped() {
        // 循环按钮三态轮流：全部重复 → 单一重复 → 顺序播放 → 全部重复
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        UserDefaults.standard.set(repeatMode.rawValue, forKey: "video_repeat_mode")
        updateFunctionButtons()
        let symbol: String
        switch repeatMode {
        case .all: symbol = "repeat"
        case .one: symbol = "repeat.1"
        case .off: symbol = "arrow.forward"
        }
        showHint(repeatModeTitle(repeatMode), symbol: symbol,
                 color: repeatMode == .off ? .white : accentColor)
        scheduleAutoHide()
    }

    @objc private func fitTapped() {
        setDefaultFillMode(!effectiveFillMode)
        showHint(effectiveFillMode ? "铺满画框" : "完整原画幅", symbol: "aspectratio",
                 color: .white)
        scheduleAutoHide()
    }

    @objc private func rotateTapped() {
        defer { scheduleAutoHide() }
        guard let windowScene = view.window?.windowScene else { return }
        let isLandscape = windowScene.interfaceOrientation.isLandscape
        let targetMask: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: targetMask)) { _ in }
        } else {
            let orientation: UIInterfaceOrientation = isLandscape ? .portrait : .landscapeRight
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    // MARK: - Progress slider

    @objc private func sliderTouchDown() {
        isScrubbing = true
        cancelAutoHide()
    }

    @objc private func sliderValueChanged(_ sender: UISlider) {
        // 拖动过程中绝不发起 seek：4K 网络流每次 seek 都要重新发 Range 请求并重新缓冲，
        // UISlider 连续回调会把几十次 seek 堆在解码线程上，表现为拖不动、松手后迟迟不跳。
        // 这里只做即时的时间文本反馈，松手时提交一次。
        let fraction = Double(sender.value)
        if vlcMode, isCurrentItemVideo {
            positionLabel.text = formatTime(fraction * (vlc?.durationSeconds ?? 0))
            pendingSeekFraction = fraction
            return
        }
        guard isCurrentItemVideo, let item = player?.currentItem else { return }
        let total = item.duration.seconds
        guard total.isFinite, total > 0 else { return }
        positionLabel.text = formatTime(fraction * total)
        pendingSeekFraction = fraction
    }

    @objc private func sliderTouchUp() {
        isScrubbing = false
        if let fraction = pendingSeekFraction {
            pendingSeekFraction = nil
            seekIgnoreUntil = Date().addingTimeInterval(1.0)
            if vlcMode {
                vlc?.seek(toFraction: fraction)
            } else if let item = player?.currentItem, item.duration.seconds.isFinite, item.duration.seconds > 0 {
                player?.seek(to: CMTime(seconds: fraction * item.duration.seconds, preferredTimescale: 600),
                             toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
        scheduleAutoHide()
    }

    private func updateProgress(time: CMTime, total: Double? = nil) {
        if let total = total {
            // VLC 后端自行给出当前时间与总时长
            guard isCurrentItemVideo, vlcMode else { return }
            var current = time.seconds
            if !current.isFinite || current < 0 { current = 0 }
            let duration = (total.isFinite && total > 0) ? total : 0
            if duration > 0 { current = min(current, duration) }
            if !isScrubbing && Date() > seekIgnoreUntil {
                progressSlider.value = duration > 0 ? Float(current / duration) : 0
                positionLabel.text = formatTime(current)
            }
            durationLabel.text = duration > 0 ? formatTime(duration) : "--:--"
            return
        }
        guard isCurrentItemVideo, let item = player?.currentItem else { return }
        let totalRaw = item.duration.seconds
        let total = (totalRaw.isFinite && totalRaw > 0) ? totalRaw : 0
        var current = time.seconds
        if !current.isFinite || current < 0 { current = 0 }
        if total > 0 { current = min(current, total) }
        if !isScrubbing && Date() > seekIgnoreUntil {
            progressSlider.value = total > 0 ? Float(current / total) : 0
            positionLabel.text = formatTime(current)
        }
        durationLabel.text = total > 0 ? formatTime(total) : "--:--"
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Media display

    private func showItem(at index: Int, transition: SlideshowTransition? = nil,
                           preloadedImage: UIImage? = nil,
                           transitionCover: UIImage? = nil) {
        guard items.indices.contains(index) else { return }
        currentIndex = index
        let item = items[index]
        currentMediaItem = item

        if slideshowActive && item.kind == .video {
            stopSlideshow()
        }

        loadToken += 1
        let token = loadToken
        // 换素材一律回到默认 9:16 填充态，捏合看原画幅只对当前素材生效
        fullFrameMode = false
        resetZoom()
        applyDisplayFillMode()
        stageView.transform = .identity
        imageView.image = nil
        imageView.isHidden = true
        imageView.alpha = 1
        imageView.layer.removeAllAnimations()
        resetDualFade()
        // 先盖封面再起播：起播过程中的转圈/黑屏都被封面遮住，实现抖音式「封面直接变画面」
        if let cover = transitionCover { presentTransitionCover(cover) }

        // 先掐断旧素材未完成的 Range 请求，避免它们和下一素材的首帧请求抢连接池
        resourceLoader?.cancelAll()
        resourceLoader = nil
        releasePlayer()
        streamingRemote = false
        vlcFallbackUsed = false
        downloadFallbackUsed = false
        proxyMode = false
        directFallbackUsed = false
        hideLoadingOverlay()

        refreshPanelVisibility()
        progressSlider.value = 0
        positionLabel.text = "00:00"
        durationLabel.text = "--:--"
        titleLabel.text = item.name
        titleLabel.accessibilityLabel = "第 \(index + 1) 个，共 \(items.count) 个"
        updateTransportButtons()
        updateSlideshowButton()
        updatePlayPauseIcon()
        // 首次进入或切换素材时都保持菜单隐藏，用户单击画面后才显示 2 秒
        setControlsVisible(false, animated: false)
        // 抖音式上下刷：进入某条素材就预取前后两条的画面，滑动时无需等待加载
        prefetchNeighborCovers()

        if item.kind == .image {
            imageView.isHidden = false
            if let preloaded = preloadedImage {
                // 双 view 渐变已把下一张解码好，直接落到主画面避免二次加载闪黑
                imageView.image = preloaded
                if slideshowActive { scheduleSlideshow() }
                return
            }
            let bounds = view.bounds.width > 0 ? view.bounds : UIScreen.main.bounds
            let screenScale = UIScreen.main.scale
            let maxDimension = max(720, min(4096, max(bounds.width, bounds.height) * screenScale))
            DispatchQueue.global(qos: .userInitiated).async {
                let image = ImageLoader.load(item: item, maxDimension: maxDimension)
                DispatchQueue.main.async {
                    guard token == self.loadToken else { return }
                    if let effect = transition, !effect.usesStageSlide {
                        self.applyImageTransition(effect, image: image)
                    } else {
                        self.imageView.image = image
                    }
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
            if requiresVLC(item.name) {
                startVLCPlayback(url: local, headers: [:], token: token)
            } else {
                startPlayback(url: local, token: token)
            }
            return
        }
        guard let remote = item.remoteURL else {
            showPlaybackError("无效的视频地址")
            return
        }
        // WebM/VP9/AV1、MKV、AVI 等容器 iOS 原生播放器不支持，直接交给 VLC 解码，
        // 由 libVLC 对 WebDAV 发 Range 请求实现 4K 大文件边下边播。
        // SMB / FTP 等非 HTTP 协议也必须交给 libVLC（AVPlayer 与 URLSession 都不支持）
        let scheme = remote.scheme?.lowercased() ?? ""
        let nonHTTP = !scheme.isEmpty && scheme != "http" && scheme != "https"
        if requiresVLC(item.name) || nonHTTP {
            if !nonHTTP {
                startProxyPlayback(item, token: token)
            } else {
                startVLCPlayback(url: remote, headers: item.headers, token: token)
            }
            return
        }
        // 优先边下边播：AVAssetResourceLoader 代发携带鉴权/允许自签证书的 Range 请求，
        // 无需等待整段视频下载完成，打开即可播放；失败时自动切 VLC 解码
        showLoadingOverlay(text: "正在缓冲视频…")
        if let (asset, loader) = WebDAVResourceLoader.makeAsset(remoteURL: remote, headers: item.headers) {
            resourceLoader = loader
            startStreamingPlayback(asset: asset, token: token)
        } else {
            startVLCPlayback(url: remote, headers: item.headers, token: token)
        }
    }

    // MARK: - VLC playback

    /// 4K WebM 等 VLC 专属格式：先起本地回环代理，由已验证鉴权/证书的 URLSession
    /// 转发 Range 请求，避免 libVLC 直连被自签证书或鉴权挡住而退化成整段下载
    private func startProxyPlayback(_ item: MediaItem, token: Int) {
        guard let remote = item.remoteURL else {
            showPlaybackError("无效的视频地址")
            return
        }
        showLoadingOverlay(text: "正在连接视频…")
        LocalStreamProxy.shared.prepare(remoteURL: remote, headers: item.headers) { [weak self] local in
            guard let self = self, self.loadToken == token else { return }
            if let local = local {
                self.proxyMode = true
                self.startVLCPlayback(url: local, headers: [:], token: token)
            } else {
                self.proxyMode = false
                self.startVLCPlayback(url: remote, headers: item.headers, token: token)
            }
        }
    }

    private func startVLCPlayback(url: URL, headers: [String: String], token: Int) {
        guard token == loadToken else { return }
        releasePlayer()
        resourceLoader?.cancelAll()
        resourceLoader = nil
        streamingRemote = false

        let backend = VLCPlaybackBackend(url: url, headers: headers, proxyMode: proxyMode)
        vlc = backend
        vlcMode = true
        backend.videoView.frame = playerContainer.bounds
        backend.videoView.backgroundColor = effectiveFillMode ? .black : .clear
        backend.videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        playerContainer.addSubview(backend.videoView)
        playerContainer.isHidden = false
        backend.volume = lastVolume
        backend.rate = playbackSpeed
        backend.setFill(effectiveFillMode)

        backend.onReady = { [weak self] in
            guard let self = self, self.loadToken == token else { return }
            self.hideLoadingOverlay()
            self.updatePlayPauseIcon()
            if self.controlsVisible { self.scheduleAutoHide() }
        }
        backend.onProgress = { [weak self] current, duration in
            guard let self = self, self.loadToken == token else { return }
            self.updateProgress(time: CMTime(seconds: current, preferredTimescale: 600),
                                total: duration)
        }
        backend.onPlayingChanged = { [weak self] _ in
            guard let self = self, self.loadToken == token else { return }
            self.updatePlayPauseIcon()
            // 菜单显隐完全由用户单击与 2 秒计时决定；VLC 缓冲抖动不得干预，
            // 否则 onPlayingChanged(false) 会反复 cancelAutoHide 造成菜单行为异常
        }
        backend.onEnded = { [weak self] in
            guard let self = self, self.loadToken == token else { return }
            self.handlePlaybackDidEnd()
        }
        backend.onFailure = { [weak self] message in
            guard let self = self, self.loadToken == token else { return }
            self.handleVLCFailure(message, token: token)
        }

        backend.watchdogSeconds = proxyMode ? 10 : 6
        showLoadingOverlay(text: "正在连接视频…")
        updatePlayPauseIcon()
        updateFunctionButtons()
        updateProgress(time: .zero)
        backend.play()
        // 2.5 秒还没出首帧就切阶段提示，避免用户长时间只看到一个转圈
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self, self.loadToken == token, self.vlcMode,
                  !self.loadingView.isHidden, self.vlc?.isReady == false else { return }
            self.loadingLabel.text = "正在缓冲 4K 视频…"
        }
    }

    private func handleVLCFailure(_ message: String, token: Int) {
        guard token == loadToken else { return }
        // 代理失败先试直连（仍保持边下边播），只有直连也失败才整段下载
        if proxyMode, let item = currentMediaItem, let remote = item.remoteURL, !directFallbackUsed {
            directFallbackUsed = true
            proxyMode = false
            showLoadingOverlay(text: "本地代理失败，尝试直连…")
            startVLCPlayback(url: remote, headers: item.headers, token: token)
            return
        }
        let itemURL = currentMediaItem?.remoteURL
        let scheme = itemURL?.scheme?.lowercased() ?? ""
        let isHTTP = scheme.isEmpty || scheme == "http" || scheme == "https"
        if let item = currentMediaItem, item.localURL == nil, isHTTP, !downloadFallbackUsed {
            downloadFallbackUsed = true
            showLoadingOverlay(text: "直连失败，正在下载缓存…")
            downloadAndPlay(item, token: token)
        } else {
            showPlaybackError(message)
        }
    }

    private func startStreamingPlayback(asset: AVURLAsset, token: Int) {
        guard token == loadToken else { return }
        streamingRemote = true
        let playerItem = AVPlayerItem(asset: asset)
        // 数据由 WebDAVResourceLoader 分块代发，不需要 AVPlayer 预攒 20 秒；
        // 4K 高码率下 20 秒前向缓冲意味着起播前先下几十 MB，是「转圈久」的直接原因
        playerItem.preferredForwardBufferDuration = 3
        itemObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self, self.loadToken == token else { return }
                switch item.status {
                case .readyToPlay:
                    self.hideLoadingOverlay()
                case .failed:
                    // 原生解码失败（4K HEVC/编码/容器不支持、服务器不支持 Range 等）
                    // 优先切 VLC 解码，避免为 4K 大文件做整段下载
                    self.handleAVPlaybackFailure(item.error, token: token)
                default:
                    break
                }
            }
        }
        attachPlayer(playerItem: playerItem)
    }

    private func handleAVPlaybackFailure(_ error: Error?, token: Int) {
        guard token == loadToken else { return }
        if !vlcFallbackUsed, let item = currentMediaItem {
            vlcFallbackUsed = true
            streamingRemote = false
            releasePlayer()
            resourceLoader?.cancelAll()
            resourceLoader = nil
            if let remote = item.remoteURL {
                let scheme = remote.scheme?.lowercased() ?? ""
                if scheme == "http" || scheme == "https" {
                    // 原生解码失败转 VLC 时同样走本地代理，避免证书/鉴权问题退化成整段下载
                    startProxyPlayback(item, token: token)
                } else {
                    startVLCPlayback(url: remote, headers: item.headers, token: token)
                }
            } else if let local = item.localURL {
                startVLCPlayback(url: local, headers: [:], token: token)
            }
        } else {
            player?.pause()
            showPlaybackError(playbackErrorMessage(error))
        }
    }

    private func downloadAndPlay(_ item: MediaItem, token: Int) {
        showLoadingOverlay(text: "正在下载缓存…")
        VideoLoader.shared.load(item: item, progress: { [weak self] ratio in
            guard let self = self, self.loadToken == token else { return }
            let percent = Int(max(0, min(1, ratio)) * 100)
            self.loadingLabel.text = "已缓存 \(percent)%"
        }, completion: { [weak self] result in
            guard let self = self, self.loadToken == token else { return }
            switch result {
            case .success(let url):
                self.hideLoadingOverlay()
                if self.requiresVLC(item.name) || self.vlcFallbackUsed {
                    self.startVLCPlayback(url: url, headers: [:], token: token)
                } else {
                    self.startPlayback(url: url, token: token)
                }
            case .failure(let message):
                self.showPlaybackError(message)
            }
        })
    }

    /// 正在展示视频过渡封面时，不把系统转圈盖到封面上——那正是「缓存停顿」的观感来源
    private var transitionCoverVisible: Bool {
        return !dualFadeInteractive && !dualFadePaging
            && !nextImageView.isHidden && nextImageView.image != nil
            && Date().timeIntervalSince(coverInstalledAt) < 16
    }

    private func showLoadingOverlay(text: String) {
        loadingLabel.text = text
        if transitionCoverVisible {
            loadingSpinner.stopAnimating()
            loadingView.isHidden = true
            return
        }
        loadingView.isHidden = false
        loadingSpinner.startAnimating()
    }

    private func hideLoadingOverlay() {
        loadingSpinner.stopAnimating()
        loadingView.isHidden = true
        loadingLabel.text = nil
        // 播放器真正出帧时立即淡出视频过渡封面，形成「封面 → 画面」的无黑帧衔接
        fadeOutTransitionCover()
    }

    private func showPlaybackError(_ message: String) {
        loadingSpinner.stopAnimating()
        loadingLabel.text = "无法播放此视频\n\(message)"
        loadingView.isHidden = false
        coverInstalledAt = .distantPast
        fadeOutTransitionCover()
    }

    /// 把 AVFoundation 错误转成可读原因，便于判断 4K 视频是编码不支持还是网络/鉴权问题
    private func playbackErrorMessage(_ error: Error?) -> String {
        guard let error = error else { return "视频格式不受支持" }
        let ns = error as NSError
        var message = error.localizedDescription
        if ns.domain == AVFoundationErrorDomain {
            message += "\n(AVFoundation 错误码 \(ns.code)：编码或容器不被 iOS 原生播放器支持，"
            message += "常见于 4K HEVC 10-bit、MKV/AVI 等，需要第三方解码器)"
        }
        return message
    }

    private func startPlayback(url: URL, token: Int) {
        guard token == loadToken else { return }
        if requiresVLC(url.lastPathComponent) {
            startVLCPlayback(url: url, headers: [:], token: token)
            return
        }
        streamingRemote = false
        let asset = AVURLAsset(url: url)
        let playerItem = AVPlayerItem(asset: asset)
        itemObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self, self.loadToken == token else { return }
                if item.status == .readyToPlay {
                    self.hideLoadingOverlay()
                } else if item.status == .failed {
                    self.handleAVPlaybackFailure(item.error, token: token)
                }
            }
        }
        attachPlayer(playerItem: playerItem)
    }

    private func attachPlayer(playerItem: AVPlayerItem) {
        let newPlayer = AVPlayer(playerItem: playerItem)
        newPlayer.volume = lastVolume
        newPlayer.automaticallyWaitsToMinimizeStalling = true
        playerContainer.isHidden = false
        let layer = AVPlayerLayer(player: newPlayer)
        layer.videoGravity = effectiveFillMode ? .resizeAspectFill : .resizeAspect
        layer.frame = playerContainer.bounds
        playerContainer.layer.addSublayer(layer)
        playerLayer = layer
        player = newPlayer

        updatePlayPauseIcon()
        updateFunctionButtons()
        updateProgress(time: .zero)

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { [weak self] time in
                self?.updateProgress(time: time)
        }
        timeControlObservation = newPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.handleTimeControlChange()
            }
        }
        durationObservation = playerItem.observe(\.duration, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateProgress(time: self.player?.currentTime() ?? .zero)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
                self?.handlePlaybackDidEnd()
        }

        if playbackSpeed == 1.0 {
            newPlayer.play()
        } else {
            newPlayer.playImmediately(atRate: playbackSpeed)
        }
    }

    /// 播放结束后的统一处理（原生播放器与 VLC 后端共用循环/随机/顺序逻辑）
    private func handlePlaybackDidEnd() {
        if repeatMode == .one {
            if vlcMode {
                vlc?.replay()
            } else if let player = player {
                replayCurrent(player: player)
            }
        } else if videoShuffle, items.count > 1 {
            let candidates = items.indices.filter { $0 != currentIndex }
            if let target = candidates.randomElement() {
                let direction: CGFloat = target > currentIndex ? -1 : 1
                switchTo(target, direction: direction)
            } else {
                updatePlayPauseIcon()
                setControlsVisible(true, animated: true)
            }
        } else if repeatMode == .all {
            if items.count > 1 {
                let target = currentIndex + 1 < items.count ? currentIndex + 1 : 0
                switchTo(target, direction: -1)
            } else if vlcMode {
                vlc?.replay()
            } else if let player = player {
                replayCurrent(player: player)
            }
        } else if currentIndex < items.count - 1 {
            // 顺序播放：按列表顺序播放下一个，最后一个播放结束停止
            switchTo(currentIndex + 1, direction: -1)
        } else {
            updatePlayPauseIcon()
            setControlsVisible(true, animated: true)
        }
    }

    private func replayCurrent(player: AVPlayer) {
        player.seek(to: .zero)
        if playbackSpeed == 1.0 {
            player.play()
        } else {
            player.playImmediately(atRate: playbackSpeed)
        }
        updatePlayPauseIcon()
        if controlsVisible { scheduleAutoHide() }
    }

    private func releasePlayer() {
        cancelAutoHide()
        if let observer = timeObserver, let player = player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        timeControlObservation = nil
        durationObservation = nil
        itemObservation = nil
        if let end = endObserver {
            NotificationCenter.default.removeObserver(end)
            endObserver = nil
        }
        isScrubbing = false
        pendingSeekFraction = nil
        seekIgnoreUntil = .distantPast
        player?.pause()
        player = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        vlc?.stop()
        vlc?.videoView.removeFromSuperview()
        vlc = nil
        vlcMode = false
        playerContainer.isHidden = true
    }

    private func cleanup() {
        stopSlideshow()
        releasePlayer()
        streamingRemote = false
        resourceLoader?.cancelAll()
        resourceLoader = nil
        currentMediaItem = nil
        hideLoadingOverlay()
    }

    // MARK: - Switching

    private func switchTo(_ index: Int, direction: CGFloat, horizontal: Bool = false) {
        guard items.indices.contains(index), index != currentIndex else {
            if index == currentIndex && slideshowActive {
                scheduleSlideshow()
            }
            return
        }
        if controlsVisible {
            setControlsVisible(false, animated: false)
        }
        let length = horizontal ? max(1, view.bounds.width) : max(1, view.bounds.height)
        let offset = length * direction
        let outTransform = horizontal
            ? CGAffineTransform(translationX: offset, y: 0)
            : CGAffineTransform(translationX: 0, y: offset)
        let inTransform = horizontal
            ? CGAffineTransform(translationX: -offset * 0.25, y: 0)
            : CGAffineTransform(translationX: 0, y: -offset * 0.25)
        stageView.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseIn]) {
            self.stageView.transform = outTransform
        } completion: { _ in
            self.showItem(at: index)
            self.stageView.transform = inTransform
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                self.stageView.transform = .identity
            }
        }
    }

    // MARK: - 双 view 滑屏渐变过渡

    /// 两个画面 view 叠加：imageView 是旧画面，nextImageView 是下一素材的过渡封面，
    /// 靠 nextImageView.alpha 0→1 + 沿滑屏轴向的轻微位移做交叉渐变，手势可实时驱动进度。
    private func resetDualFade() {
        dualFadeToken += 1
        transitionCoverToken += 1
        coverInstalledAt = .distantPast
        dualFadeTargetIndex = nil
        dualFadeImage = nil
        dualFadeProgress = 0
        dualFadeInteractive = false
        dualFadeVertical = false
        dualFadePaging = false
        nextImageView.layer.removeAllAnimations()
        nextImageView.alpha = 0
        nextImageView.transform = .identity
        nextImageView.image = nil
        nextImageView.isHidden = true
        imageView.alpha = 1
    }

    private func dualFadeMaxDimension() -> CGFloat {
        let bounds = view.bounds.width > 0 ? view.bounds : UIScreen.main.bounds
        let scale = UIScreen.main.scale
        return max(720, min(4096, max(bounds.width, bounds.height) * scale))
    }

    /// 预加载相邻素材的过渡封面：先同步命中预取缓存/本地磁盘让手势立刻有第二画面，
    /// 未命中才在后台补全（图片原图、视频首帧），全部靠 token 防过期回调。
    private func prepareDualFade(for index: Int, direction: CGFloat, vertical: Bool) {
        guard items.indices.contains(index) else { return }
        dualFadeTargetIndex = index
        dualFadeDirection = direction
        dualFadeVertical = vertical
        dualFadePaging = vertical
        dualFadeToken += 1
        let token = dualFadeToken
        let dimension = dualFadeMaxDimension()
        let item = items[index]
        if vertical, item.kind == .video, let remote = item.remoteURL,
           let scheme = remote.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            // 手指已确定方向就预连接下一条视频（DNS/TLS/首个 Range），
            // 不改代理目标、不断开当前播放，提交时可直接复用连接起播
            LocalStreamProxy.shared.prefetch(remoteURL: remote, headers: item.headers)
        }
        let cached = neighborCovers[index]
            ?? TransitionCoverLoader.cachedCover(for: item, maxDimension: dimension)
        if let cached = cached {
            installDualFadeCover(cached, token: token, index: index)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let image = TransitionCoverLoader.load(item: item, maxDimension: dimension)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, token == self.dualFadeToken,
                      self.dualFadeTargetIndex == index else { return }
                guard let image = image else { return }
                self.neighborCovers[index] = image
                self.installDualFadeCover(image, token: token, index: index)
            }
        }
    }

    /// 进入素材后预取前后两条的画面，模拟抖音「下一条已就绪」的滑动手感
    private func prefetchNeighborCovers() {
        prefetchToken += 1
        let token = prefetchToken
        let dimension = dualFadeMaxDimension()
        let neighbors = [currentIndex - 1, currentIndex + 1].filter { items.indices.contains($0) }
        let keep = Set(neighbors + [currentIndex])
        neighborCovers = neighborCovers.filter { keep.contains($0.key) }
        for idx in neighbors where neighborCovers[idx] == nil {
            let item = items[idx]
            // 相邻视频提前完成 DNS/TLS/Basic 握手并启动本地回环代理，
            // 真正要播时首个 Range 请求不必再等待连接建立
            if item.kind == .video, let remote = item.remoteURL,
               let scheme = remote.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                LocalStreamProxy.shared.prefetch(remoteURL: remote, headers: item.headers)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let image = TransitionCoverLoader.load(item: item, maxDimension: dimension)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, token == self.prefetchToken else { return }
                    if let image = image { self.neighborCovers[idx] = image }
                }
            }
        }
    }

    private func installDualFadeCover(_ image: UIImage, token: Int, index: Int) {
        guard token == dualFadeToken, dualFadeTargetIndex == index else { return }
        dualFadeImage = image
        nextImageView.image = image
        nextImageView.isHidden = false
        if dualFadePaging {
            // 抖音式：相邻画面固定在当前画面下方（+1）或上方（−1）整整一屏处，
            // stage 随手指位移时会把它一起带进屏幕，两个画面之间始终没有缝隙
            nextImageView.alpha = 1
            nextImageView.transform = CGAffineTransform(
                translationX: 0, y: dualFadeDirection * view.bounds.height)
        } else {
            applyDualFadeProgress(dualFadeProgress)
        }
    }

    private func applyDualFadeProgress(_ progress: CGFloat) {
        guard !dualFadePaging else { return }
        let p = max(0, min(1, progress))
        dualFadeProgress = p
        guard dualFadeImage != nil else { return }
        nextImageView.alpha = p
        let extent = dualFadeVertical ? view.bounds.height : view.bounds.width
        let shift = dualFadeDirection * extent * 0.06 * (1 - p)
        nextImageView.transform = dualFadeVertical
            ? CGAffineTransform(translationX: 0, y: shift)
            : CGAffineTransform(translationX: shift, y: 0)
        imageView.alpha = 1 - 0.28 * p
    }

    /// 手指位置实时驱动两个 view 的渐变比例（水平/垂直通用，图片/视频通用）
    private func updateInteractiveDualFade(translation: CGFloat, extent: CGFloat, vertical: Bool) {
        guard abs(translation) > 4 else { return }
        let forward = translation < 0
        let expected = currentIndex + (forward ? 1 : -1)
        if let target = dualFadeTargetIndex, target != expected {
            resetDualFade()
            return
        }
        if dualFadeTargetIndex == nil {
            guard items.indices.contains(expected) else { return }
            dualFadeInteractive = true
            prepareDualFade(for: expected, direction: forward ? 1 : -1, vertical: vertical)
        }
        // 抖音式分页不做 alpha 渐变：两个画面始终不透明，靠 1:1 位移完成推入
        if dualFadePaging {
            installPagingPlaceholder()
        } else {
            applyDualFadeProgress(abs(translation) / (extent * 0.55))
        }
    }

    /// 相邻封面尚未解码出来时，先给第二屏一个不透明画面，避免两屏之间露出纯黑间隔
    private func installPagingPlaceholder() {
        guard dualFadePaging, dualFadeImage == nil else { return }
        nextImageView.image = pagingPlaceholderImage()
        nextImageView.alpha = 1
        nextImageView.isHidden = false
        nextImageView.transform = CGAffineTransform(
            translationX: 0, y: dualFadeDirection * view.bounds.height)
    }

    private func pagingPlaceholderImage() -> UIImage {
        if let current = imageView.image { return current }
        if let cached = neighborCovers[currentIndex] { return cached }
        let size = CGSize(width: 8, height: 8)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.06, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// 松手后：已备好第二画面就把渐变补完，否则回退到原有位移动画
    private func commitPageSwitch(to index: Int, horizontal: Bool) {
        // 已确定要换素材：立刻停掉旧解码与拉流，让 4K 首帧的 Range 请求不排队
        pauseOldPlaybackForPaging()
        if dualFadeInteractive, dualFadeTargetIndex == index, let cover = dualFadeImage {
            let targetIsImage = items[index].kind == .image
            if dualFadePaging {
                // 抖音式吸附：当前画面整屏推出，相邻画面顺势占满屏幕（无淡入淡出）
                let height = max(1, view.bounds.height)
                let targetY = index > currentIndex ? -height : height
                UIView.animate(withDuration: 0.20, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.stageView.transform = CGAffineTransform(translationX: 0, y: targetY)
                } completion: { _ in
                    if targetIsImage {
                        self.showItem(at: index, preloadedImage: cover)
                    } else {
                        self.showItem(at: index, transitionCover: cover)
                    }
                }
            } else {
                UIView.animate(withDuration: 0.24, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.stageView.transform = .identity
                    self.nextImageView.alpha = 1
                    self.nextImageView.transform = .identity
                    self.imageView.alpha = targetIsImage ? 0.72 : 1
                } completion: { _ in
                    if targetIsImage {
                        // 图片：直接复用已解码画面落到主 view，不二次加载、不闪黑
                        self.showItem(at: index, preloadedImage: cover)
                    } else {
                        // 视频：先提交切换（内部会清空双 view 状态），再把首帧封面盖到
                        // 播放器上面，等真正解码出帧或超时后淡出，避免黑屏/转圈
                        self.showItem(at: index, transitionCover: cover)
                    }
                }
            }
        } else {
            let paging = dualFadePaging
            let direction = dualFadeDirection
            let placeholder = paging ? pagingPlaceholderImage() : nil
            resetDualFade()
            stageView.transform = .identity
            if paging, let placeholder = placeholder {
                nextImageView.image = placeholder
                nextImageView.alpha = 1
                nextImageView.isHidden = false
                nextImageView.transform = CGAffineTransform(
                    translationX: 0, y: direction * view.bounds.height)
            }
            switchTo(index, direction: index > currentIndex ? -1 : 1, horizontal: horizontal)
        }
    }

    /// 分页已确定要换素材：先停掉旧解码与拉流，让 4K 首帧的 Range 请求不排队
    private func pauseOldPlaybackForPaging() {
        player?.pause()
        vlc?.pause()
    }

    /// 视频起播需要时间，封面先盖住播放器容器，实现「封面直接变画面」的抖音式衔接
    private func presentTransitionCover(_ image: UIImage) {
        let token = loadToken
        transitionCoverToken += 1
        let coverToken = transitionCoverToken
        coverInstalledAt = Date()
        nextImageView.layer.removeAllAnimations()
        nextImageView.image = image
        nextImageView.alpha = 1
        nextImageView.transform = .identity
        nextImageView.isHidden = false
        updateFrameBackdropIfNeeded()
        // hideLoadingOverlay() 会在真正出帧时立即淡出；这里只做兜底轮询，
        // 缓冲期间一直保持封面，不闪转圈、不露黑屏
        scheduleCoverFallback(token: token, coverToken: coverToken, waited: 0)
    }

    private func scheduleCoverFallback(token: Int, coverToken: Int, waited: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, token == self.loadToken,
                  coverToken == self.transitionCoverToken else { return }
            // 出帧时 fadeOutTransitionCover() 会自增 transitionCoverToken，
            // 上面的 guard 自然终止轮询；封面期间转圈本来就是隐藏的，不能用它判断出帧
            let next = waited + 3
            if next >= 15 {
                // 只有长时间仍缓冲不了，才恢复系统「正在缓冲」提示，避免永久定住封面
                self.coverInstalledAt = .distantPast
                self.fadeOutTransitionCover()
                self.showLoadingOverlay(text: "正在缓冲视频…")
            } else {
                self.scheduleCoverFallback(token: token, coverToken: coverToken, waited: next)
            }
        }
    }

    private func fadeOutTransitionCover() {
        // 手势期间 nextImageView 是抖音式分页的第二画面，绝不能被旧的出帧回调淡出
        guard !dualFadeInteractive, !dualFadePaging else { return }
        // showItem 起手的 hideLoadingOverlay 与封面安装只差几毫秒，不是出帧信号。
        // 若真出帧恰好早于 0.15 秒，不能丢掉这次信号（否则封面会卡住十几秒），
        // 稍后重试一次即可，让「封面 → 画面」始终在首帧那一刻衔接
        let elapsed = Date().timeIntervalSince(coverInstalledAt)
        if elapsed <= 0.15 {
            DispatchQueue.main.asyncAfter(deadline: .now() + (0.16 - elapsed)) { [weak self] in
                self?.fadeOutTransitionCover()
            }
            return
        }
        guard !nextImageView.isHidden, nextImageView.image != nil else { return }
        transitionCoverToken += 1
        coverInstalledAt = .distantPast
        UIView.animate(withDuration: 0.3, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState]) {
            self.nextImageView.alpha = 0
        } completion: { [weak self] _ in
            guard let self = self else { return }
            self.nextImageView.image = nil
            self.nextImageView.isHidden = true
            self.nextImageView.transform = .identity
            self.nextImageView.alpha = 0
        }
    }

    /// 自动幻灯片选用「滑屏渐变（双画面）」时：下一张淡入 + 轻微滑入
    private func switchWithDualViewFade(to index: Int) {
        guard items.indices.contains(index) else { return }
        if controlsVisible { setControlsVisible(false, animated: false) }
        let item = items[index]
        guard item.kind == .image else { showItem(at: index); return }
        dualFadeToken += 1
        let token = dualFadeToken
        let dimension = dualFadeMaxDimension()
        DispatchQueue.global(qos: .userInitiated).async {
            let image = ImageLoader.load(item: item, maxDimension: dimension)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, token == self.dualFadeToken else { return }
                guard let image = image else { self.showItem(at: index); return }
                self.dualFadeImage = image
                self.dualFadeTargetIndex = index
                self.dualFadeDirection = index > self.currentIndex ? 1 : -1
                self.dualFadeVertical = false
                self.dualFadePaging = false
                self.nextImageView.image = image
                self.nextImageView.alpha = 0
                self.nextImageView.isHidden = false
                self.nextImageView.transform = CGAffineTransform(
                    translationX: self.dualFadeDirection * self.view.bounds.width * 0.06, y: 0)
                UIView.animate(withDuration: 0.72, delay: 0,
                               options: [.curveEaseInOut, .beginFromCurrentState]) {
                    self.nextImageView.alpha = 1
                    self.nextImageView.transform = .identity
                    self.imageView.alpha = 0.72
                } completion: { _ in
                    self.showItem(at: index, preloadedImage: image)
                }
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
        updateFunctionButtons()
        if let player = player, player.timeControlStatus == .playing {
            player.rate = playbackSpeed
        }
        if let vlc = vlc, vlc.isPlaying {
            vlc.rate = playbackSpeed
        }
        scheduleAutoHide()
    }

    // MARK: - Slideshow

    private func loadSlideshowPrefs() {
        let defaults = UserDefaults.standard
        let stored = (defaults.object(forKey: "slideshow_interval") as? Int) ?? 4000
        slideIntervalMs = [2000, 3000, 4000, 5000, 10000, 15000].contains(stored) ? stored : 4000
        slideRepeat = ((defaults.object(forKey: "slideshow_repeat") as? Int) ?? 0) == 1
        slideShuffle = defaults.bool(forKey: "slideshow_shuffle")
        slideTransition = SlideshowTransition.fromStored(defaults.object(forKey: "slideshow_transition") as? Int)
    }

    private func saveSlideshowPrefs() {
        let defaults = UserDefaults.standard
        defaults.set(slideIntervalMs, forKey: "slideshow_interval")
        defaults.set(slideRepeat ? 1 : 0, forKey: "slideshow_repeat")
        defaults.set(slideShuffle, forKey: "slideshow_shuffle")
        defaults.set(slideTransition.rawValue, forKey: "slideshow_transition")
    }

    private func presentSlideshowOptions() {
        loadSlideshowPrefs()
        let options = SlideshowOptionsViewController()
        options.initialIntervalSeconds = slideIntervalMs / 1000
        options.initialRepeat = slideRepeat
        options.initialShuffle = slideShuffle
        options.initialTransition = slideTransition
        options.onStart = { [weak self] seconds, repeatAll, shuffle, effect in
            guard let self = self else { return }
            self.slideIntervalMs = seconds * 1000
            self.slideRepeat = repeatAll
            self.slideShuffle = shuffle
            self.slideTransition = effect
            self.saveSlideshowPrefs()
            self.startSlideshow()
        }
        options.onStop = { [weak self] in
            self?.stopSlideshow()
        }
        options.showsStopOption = slideshowActive
        options.onDismiss = { [weak self] in
            self?.scheduleAutoHide()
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
        // 取消进行中的双 view 预加载 / 渐变，停止后不再自动翻到下一张
        resetDualFade()
        if slideshowActive {
            slideshowActive = false
            updateSlideshowButton()
        }
    }

    private func updateSlideshowButton() {
        moreButton.tintColor = slideshowActive
            ? UIColor(red: 1.0, green: 0.76, blue: 0.03, alpha: 1.0)
            : .white
    }

    // MARK: - 顶部更多菜单 / 锁定 / 收起 / 随机

    @objc private func moreTapped() {
        // 右上角「…」直接打开幻灯片播放设置
        cancelAutoHide()
        presentSlideshowOptions()
    }

    @objc private func shuffleTapped() {
        videoShuffle.toggle()
        UserDefaults.standard.set(videoShuffle, forKey: "video_shuffle")
        updateFunctionButtons()
        scheduleAutoHide()
    }

    private func refreshPanelVisibility() {
        bottomPanel.isHidden = !isCurrentItemVideo
        bottomPanel.alpha = 1
        topBar.isHidden = false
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
        } else if slideTransition == .dualFade {
            // 两个 view 交叉渐变 + 轻微滑入
            switchWithDualViewFade(to: target)
        } else if slideTransition.usesStageSlide {
            // 位移动画：左右滑动（默认）或上下推入
            let direction: CGFloat = target > currentIndex ? -1 : 1
            switchTo(target, direction: direction, horizontal: slideTransition == .slide)
        } else {
            // 渐变 / 黑场 / 缩放 / 翻转：在下一张图片加载完成后对画面做过渡动画
            showItem(at: target, transition: slideTransition)
        }
    }

    /// 图片加载完成后应用幻灯片切换效果
    private func applyImageTransition(_ effect: SlideshowTransition, image: UIImage?) {
        imageView.layer.removeAllAnimations()
        switch effect {
        case .fade:
            UIView.transition(with: imageView, duration: 0.75,
                              options: [.transitionCrossDissolve, .curveEaseInOut],
                              animations: { self.imageView.image = image }, completion: nil)
        case .fadeThroughBlack:
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
                self.imageView.alpha = 0
            } completion: { _ in
                self.imageView.image = image
                UIView.animate(withDuration: 0.42, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.imageView.alpha = 1
                }
            }
        case .zoom:
            imageView.image = image
            imageView.alpha = 0
            imageView.transform = CGAffineTransform(scaleX: 1.14, y: 1.14)
            UIView.animate(withDuration: 0.72, delay: 0,
                           usingSpringWithDamping: 0.88, initialSpringVelocity: 0.2,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.imageView.alpha = 1
                self.imageView.transform = .identity
            } completion: { _ in
                self.imageView.transform = .identity
                self.imageView.alpha = 1
            }
        case .flip:
            UIView.transition(with: imageView, duration: 0.72,
                              options: [.transitionFlipFromRight, .curveEaseInOut],
                              animations: { self.imageView.image = image }, completion: nil)
        default:
            imageView.image = image
        }
    }
}
