import UIKit
import WebKit

/// Плеер: отдельное окно с видео. Бывает мини (полоска над вкладками) и развёрнутым (на весь экран).
/// В режиме музыки развёрнутый плеер — нативный экран `MusicPlayerView`, а веб-плеер играет под ним.
final class PlayerView: UIView, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    enum Mode { case mini, expanded }

    var onExpand: (() -> Void)?
    var onCollapse: (() -> Void)?
    var onClose: (() -> Void)?
    /// Сменился трек — фон приложения подстраивается под его обложку.
    var onTrackChanged: ((String) -> Void)?
    var onOpenInBrowse: ((URL) -> Void)?
    /// Исполнитель текущего трека: id канала и его название.
    var onOpenArtist: ((String, String) -> Void)?
    var onMusicModeChanged: (() -> Void)?
    /// (включён ли, вертикальное ли видео)
    var onFullscreenChanged: ((Bool, Bool) -> Void)?
    var onSearch: ((String?) -> Void)?
    /// Трек вот-вот закончится (или закончился) в фоне — приложению надо продержаться до следующего.
    var onTrackEnding: (() -> Void)?

    static let miniHeight: CGFloat = 64

    static let accent = UIColor(red: 1, green: 0.2, blue: 0.3, alpha: 1)

    private(set) var mode: Mode = .expanded
    /// Полноэкранное видео — наше собственное, а не системное: остаются субтитры и настройки YouTube.
    private(set) var isFullscreen = false
    /// В режиме музыки открыта страница YouTube (очередь, похожие) вместо нативного плеера.
    private var showingPage = false
    private var musicMode: Bool { Settings.musicMode }
    private var nativeMusic: Bool { mode == .expanded && musicMode && !showingPage && !isFullscreen }
    private(set) var currentVideoID: String?
    private var webView: WKWebView!
    private var urlObservation: NSKeyValueObservation?
    private let musicView = MusicPlayerView()
    private var queueIDs: Set<String>?
    private var queueOrder: [String]?
    /// Где веб-плеер и на паузе ли — чтобы при возврате в режим музыки передать трек системному плееру.
    private var webTime: Double = 0
    private var webPaused = false
    /// Переход видео → музыка: веб-плеер играет, пока системный не заиграет (трек, время веб-плеера, когда).
    private var takeover: (id: String, time: Double, at: Date)?
    /// Последний трек с прошлого запуска: мини-плеер уже стоит, но ничего не играет, пока не нажмут ▶
    /// (просьба владельца после 1.110: «как в стриминговых сервисах»).
    private var pendingResume: LastSession?
    private var lastSessionSaved = Date.distantPast

    // Мини-полоска
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let playPauseButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    /// ♡ в мини-полоске (просьба владельца после 1.69) — то же, что ♡ в плеере.
    private let miniLikeButton = UIButton(type: .system)
    private let progressView = UIView()
    private let miniArtwork = UIImageView()
    private var miniArtworkID: String?
    /// Мини-плеер режима музыки — «стекло» под оформление (владелец после 1.96: не вписывался — сплошной серый):
    /// полупрозрачная подложка, сквозь которую виден живой фон, оттенок цвета обложки и тонкая светлая кромка.
    /// Без живого размытия (правило: плавность важнее).
    private let miniTint = CALayer()
    private var progress: CGFloat = 0

    // Шапка развёрнутого плеера (режим видео или страница YouTube в режиме музыки)
    private let topBar = UIView()
    private let collapseButton = UIButton(type: .system)
    private let topTitleLabel = UILabel()
    private let musicButton = UIButton(type: .system)
    private let pipButton = UIButton(type: .system)
    /// Свой видеоплеер (SABR, просьба владельца после 1.100): качество, скорость, фон, PiP.
    private let nativeVideoButton = UIButton(type: .system)
    private var nativeVideoShown = false
    /// ♡ в режиме видео — сохраняет видео в «Понравившиеся» режима музыки (плейлист «Fon — музыка»).
    private let likeButton = UIButton(type: .system)
    /// Полный экран: сверху кнопка выхода и название — показываются вместе с панелью YouTube (просьба владельца после 1.71).
    private let fullBar = FullscreenBar()
    private var controlsShown = false
    /// Высота шапки m.youtube (логотип, поиск) на странице видео: 48 pt, дальше уточняет сама страница (`{type:'header'}`).
    private var pageHeaderHeight: CGFloat = 48
    private var currentTrack: Track?
    private var shownPaused: Bool?
    private var likeShown: Bool?
    private var miniGestures: [UIGestureRecognizer] = []
    private let dragGesture = UIPanGestureRecognizer()
    private var backgroundWatch: Timer?
    private var dragStartedInFullscreen = false
    /// Скорость пальца в момент отпускания — чтобы анимация сворачивания/разворачивания продолжила движение.
    private var releaseVelocity: CGFloat = 0

    /// Скорость последнего свайпа (pt/с) для пружинной анимации; читается один раз.
    func takeReleaseVelocity() -> CGFloat {
        defer { releaseVelocity = 0 }
        return releaseVelocity
    }
    /// Открыто меню YouTube (⚙ и др.): свайп вниз закрывает его, а не плеер и не полный экран.
    private var youTubeMenuOpen = false
    /// Верх открытого меню YouTube в точках страницы (-1 — неизвестно).
    private var youTubeMenuTop: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.09, alpha: 1)
        clipsToBounds = true
        miniTint.isHidden = true
        layer.insertSublayer(miniTint, at: 0)
        NotificationCenter.default.addObserver(forName: Settings.designChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateVisibility()
        }

        webView = WebViewFactory.make(scripts: [Scripts.common, Scripts.player], handler: self)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        addSubview(webView)

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.urlChanged(webView.url) }
        }

        // Мини-полоска
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = UIColor(white: 0.67, alpha: 1)
        let symbols = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        playPauseButton.setImage(UIImage(systemName: "play.fill", withConfiguration: symbols), for: .normal)
        playPauseButton.tintColor = .white
        playPauseButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: symbols), for: .normal)
        closeButton.tintColor = .white
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        miniLikeButton.addTarget(self, action: #selector(likeTapped(_:)), for: .touchUpInside)
        progressView.backgroundColor = Self.accent
        miniArtwork.contentMode = .scaleAspectFill
        miniArtwork.clipsToBounds = true
        miniArtwork.layer.cornerRadius = 6
        miniArtwork.backgroundColor = UIColor(white: 0.18, alpha: 1)
        [miniArtwork, titleLabel, subtitleLabel, miniLikeButton, playPauseButton, closeButton, progressView].forEach { addSubview($0) }

        // Нативный музыкальный плеер
        musicView.onCommand = { [weak self] name in self?.command(name) }
        musicView.onSeek = { [weak self] t in
            if self?.pendingResume != nil { self?.pendingResume?.time = t; return }
            if NativeAudio.shared.active { NativeAudio.shared.seek(t) } else { self?.runJS("window.__fon && __fon.cmd && __fon.cmd('seek', \(t))") }
        }
        musicView.onCollapse = { [weak self] in self?.onCollapse?() }
        musicView.onShowQueue = { [weak self] in self?.setShowingPage(true) }
        musicView.onShowUpNext = { [weak self] in self?.showUpNext() }
        WebQueue.shared.runJS = { [weak self] code in self?.runJS(code) }
        musicView.onVideoMode = { [weak self] in self?.toggleMusicMode() }
        musicView.onArtist = { [weak self] in self?.openArtist() }
        musicView.onVolume = { value in NativeAudio.shared.setVolume(value) }
        musicView.videoPlayer = NativeAudio.shared.output
        addSubview(musicView)

        // Системный плеер (настройка): его состояние показываем так же, как сообщения веб-плеера.
        NativeAudio.shared.liveWebTime = { [weak self] id in
            guard let takeover = self?.takeover, takeover.id == id else { return nil }
            return takeover.time + Date().timeIntervalSince(takeover.at) + 0.2
        }
        NativeAudio.shared.onState = { [weak self] s in
            // Системный плеер заиграл — веб-плеер, игравший при переходе из режима видео, гасим.
            if let takeover = self?.takeover, NativeAudio.shared.isPlaying, s.id == takeover.id { self?.endTakeover() }
            self?.applyState(id: s.id, title: s.title, artist: s.artist, paused: s.paused, time: s.time, duration: s.duration, loop: s.loop)
        }
        NativeAudio.shared.onFallback = { [weak self] url, reason in
            guard let self else { return }
            // Возврат из режима видео: та же страница всё ещё играет. Не перезагружаем её.
            let keepPage = self.takeover.map { $0.id == NativeAudio.shared.fellBackID } ?? false
            self.takeover = nil
            self.musicView.systemPlayer = false
            if !keepPage { self.webView.load(URLRequest(url: url)) }
            // Неожиданная причина — окном с кнопкой «Скопировать»; «только SABR» (iPad) и простой таймаут — тихо.
            if let reason { self.showFallbackReason(reason) }
        }

        // Шапка развёрнутого плеера
        topBar.backgroundColor = .black
        collapseButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: symbols), for: .normal)
        collapseButton.tintColor = .white
        collapseButton.addTarget(self, action: #selector(collapseTapped), for: .touchUpInside)
        topTitleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        topTitleLabel.textColor = .white
        topTitleLabel.textAlignment = .center
        musicButton.addTarget(self, action: #selector(musicTapped), for: .touchUpInside)
        pipButton.setImage(UIImage(systemName: "pip.enter", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        pipButton.tintColor = .white
        pipButton.accessibilityLabel = tr("Картинка в картинке")
        pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        likeButton.tintColor = .white
        likeButton.addTarget(self, action: #selector(likeTapped(_:)), for: .touchUpInside)
        nativeVideoButton.setImage(UIImage(systemName: "play.tv", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        nativeVideoButton.tintColor = .white
        nativeVideoButton.accessibilityLabel = tr("Свой плеер")
        nativeVideoButton.addTarget(self, action: #selector(nativeVideoTapped), for: .touchUpInside)
        updateLikeButton()
        NotificationCenter.default.addObserver(self, selector: #selector(updateLikeButton), name: CloudLikes.didChange, object: nil)
        NotificationCenter.default.addObserver(forName: Settings.headphonesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applyPageState()
        }
        [collapseButton, likeButton, pipButton, nativeVideoButton, topTitleLabel, musicButton].forEach { topBar.addSubview($0) }
        addSubview(topBar)
        fullBar.exitButton.addTarget(self, action: #selector(exitFullTapped), for: .touchUpInside)
        fullBar.alpha = 0
        fullBar.isHidden = true
        addSubview(fullBar)

        // Мини: нажатие или свайп вверх — развернуть.
        let tap = UITapGestureRecognizer(target: self, action: #selector(miniTapped))
        addGestureRecognizer(tap)
        let swipeUp = UIPanGestureRecognizer(target: self, action: #selector(handleMiniDrag(_:)))
        addGestureRecognizer(swipeUp)
        miniGestures = [tap, swipeUp]

        // Развёрнутый: тянем видео (или обложку) вниз — плеер едет за пальцем и сворачивается, как в YouTube.
        dragGesture.addTarget(self, action: #selector(handleDrag(_:)))
        dragGesture.delegate = self
        addGestureRecognizer(dragGesture)

        setMode(.expanded)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Управление

    /// source — откуда играем (название плейлиста); без него «Микс» или «YouTube».
    /// queue — id треков своего плейлиста: когда YouTube доиграет их и включит что-то своё,
    /// подпись «Играет из» сменится на «Похожие треки».
    func load(_ url: URL, source: String? = nil, queue: [String]? = nil) {
        takeover = nil
        Self.hasMedia = true
        AppJournal.add("плеер: открыть \(url.path)?\(url.query?.prefix(60) ?? "") — \(Settings.musicMode ? "музыка" : "видео")\(source.map { ", из «\($0)»" } ?? "")")
        queueIDs = queue.map { Set($0) }
        queueOrder = queue
        currentVideoID = Self.videoID(from: url)
        currentTrack = nil
        youTubeMenuOpen = false
        updateLikeButton()
        let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value
        musicView.sourceName = source ?? (list?.hasPrefix("RD") == true ? tr("Микс") : "YouTube")
        musicView.reset(id: currentVideoID)
        showingPage = false
        titleLabel.text = tr("Загрузка…")
        subtitleLabel.text = nil
        topTitleLabel.text = nil
        progress = 0
        if let id = currentVideoID { updateMiniArtwork(id) }
        let firstID = currentVideoID ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "video_ids" }?.value?.split(separator: ",").first.map(String.init)
        if Settings.nativeAudio && musicMode && NativeAudio.canPlay(url) && NativeAudio.shared.canStartMusic(firstID) {
            // Системный плеер: веб-страница молчит (иначе два звука), очередь «Играет из» — своя.
            webView.load(URLRequest(url: URL(string: "about:blank")!))
            musicView.systemPlayer = true
            NativeAudio.shared.start(url: url, queue: queue)
        } else {
            NativeAudio.shared.deactivate()
            musicView.systemPlayer = false
            webView.load(URLRequest(url: url))
        }
        updateVisibility()
    }

    func stop() {
        // Закрыли плеер — при следующем запуске мини-плеера с этим треком не будет.
        pendingResume = nil
        UserDefaults.standard.removeObject(forKey: Self.lastSessionKey)
        Self.coversContent = false
        Self.hasMedia = false
        NativeAudio.shared.deactivate()
        runJS("window.__fon && __fon.cmd('pause')")
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        currentVideoID = nil
    }

    /// Развёрнутый плеер закрывает ленту (автовоспроизведение в ленте в это время не играет).
    static private(set) var coversContent = false
    /// Что-то открыто в плеере (и в мини тоже): превью в ленте тогда не играет — иначе мини-плеер вставал (жалоба после 1.102).
    static private(set) var hasMedia = false

    func setMode(_ newMode: Mode) {
        Self.coversContent = newMode == .expanded
        if newMode == .mini {
            if isFullscreen { exitFullscreen() }
            showingPage = false // при следующем открытии — снова нативный плеер
        }
        mode = newMode
        let isMini = newMode == .mini
        applyPageState()
        // Пока плеер разворачивается, страница не принимает нажатий: иначе тап по мини-полоске
        // (или второй тап) «проваливается» в страницу и открывает, например, описание видео.
        webView.isUserInteractionEnabled = false
        if !isMini {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.mode == .expanded else { return }
                self.webView.isUserInteractionEnabled = true
            }
        }
        miniGestures.forEach { $0.isEnabled = isMini } // в развёрнутом виде не мешаем нажатиям на странице
        updateVisibility()
        setNeedsLayout()
    }

    private func updateVisibility() {
        let isMini = mode == .mini
        [titleLabel, subtitleLabel, miniLikeButton, playPauseButton, closeButton, progressView].forEach { $0.isHidden = !isMini }
        // Окно видео: без подписей и ♡, кнопки — на тёмных кружках поверх картинки.
        if isMini && !musicMode { [titleLabel, subtitleLabel, miniLikeButton].forEach { $0.isHidden = true } }
        for button in [playPauseButton, closeButton] {
            button.backgroundColor = isMini && !musicMode ? UIColor(white: 0, alpha: 0.45) : .clear
            button.layer.cornerRadius = isMini && !musicMode ? 18 : 0
        }
        let miniSymbols = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        closeButton.setImage(UIImage(systemName: musicMode ? "forward.fill" : "xmark", withConfiguration: miniSymbols), for: .normal)
        closeButton.accessibilityLabel = musicMode ? tr("Следующий трек") : tr("Закрыть")
        // Мини-плеер режима музыки — карточка чуть светлее фона, как в Apple Music.
        let glass = isMini && musicMode
        let frost = Settings.panelStyle == .frost
        backgroundColor = glass ? UIColor(white: frost ? 1 : 0.06, alpha: frost ? 0.16 : 0.5) : UIColor(white: 0.09, alpha: 1)
        miniTint.isHidden = !glass
        layer.borderWidth = glass ? 0.5 : 0
        layer.borderColor = UIColor(white: 1, alpha: frost ? 0.35 : 0.16).cgColor
        miniArtwork.isHidden = !(isMini && musicMode)
        musicView.isHidden = !nativeMusic
        topBar.isHidden = isMini || nativeMusic || isFullscreen
        pipButton.isHidden = musicMode
        nativeVideoButton.isHidden = musicMode
        likeButton.isHidden = musicMode // в режиме музыки ♡ — в самом музыкальном плеере
        updateMusicButton()
    }

    /// Передаём странице текущий вид: мини или нет, режим музыки или видео.
    private func applyPageState() {
        runJS("window.__fon && __fon.setMini && __fon.setMini(\(mode == .mini))")
        runJS("window.__fon && __fon.setMusic && __fon.setMusic(\(musicMode))")
        runJS("window.__fon && (__fon.ignoreRemote = \(Settings.skipRemoteNow))")
    }

    private func updateMusicButton() {
        let symbols = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        musicButton.setImage(UIImage(systemName: musicMode ? "music.note" : "play.rectangle", withConfiguration: symbols), for: .normal)
        musicButton.tintColor = musicMode ? Self.accent : .white
        musicButton.accessibilityLabel = musicMode ? tr("Вернуться к плееру") : tr("Режим видео")
    }

    @objc private func musicTapped() {
        if musicMode && showingPage {
            setShowingPage(false)
        } else {
            toggleMusicMode()
        }
    }

    private func toggleMusicMode() {
        Settings.musicMode.toggle()
        showingPage = false
        musicModeDidChange()
        onMusicModeChanged?()
        showToast(musicMode ? tr("Режим музыки") : tr("Режим видео"), at: CGPoint(x: bounds.midX, y: safeAreaInsets.top + 90))
    }

    /// Режим сменили (здесь или во вкладке приложения) — обновляем экран и страницу.
    func musicModeDidChange() {
        AppJournal.add("режим: \(musicMode ? "музыка" : "видео"); системный плеер \(NativeAudio.shared.active ? "играл" : "не играл"), трек \(currentVideoID ?? "—")")
        // Режим видео — картинку показывает только веб-плеер: передаём ему трек с того же места.
        if !musicMode, NativeAudio.shared.active, takeover != nil {
            // Веб-плеер ещё играет этот трек (системный не успел заиграть) — просто остаёмся на нём.
            takeover = nil
            NativeAudio.shared.deactivate()
            musicView.systemPlayer = false
        } else if !musicMode, NativeAudio.shared.active, let url = NativeAudio.shared.handOver() {
            // Звук системного плеера играет, пока страница грузится (`finishHandover` по первому «играет»).
            musicView.systemPlayer = false
            webView.load(URLRequest(url: url))
        } else if musicMode, Settings.nativeAudio, !NativeAudio.shared.active, let id = currentVideoID, NativeAudio.shared.canStartMusic(id),
                  NativeAudio.shared.fellBackID != id,
                  var components = URLComponents(string: "https://m.youtube.com/watch") {
            // Обратно в режим музыки — тот же трек снова в системный плеер, с того же места
            // (владелец: «после переключения на ютуб и обратно системный плеер пропадает»).
            let list = webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?
                .first { $0.name == "list" }?.value
            // Вернулись, пока страница видео ещё грузилась, — звук всё ещё у системного плеера: его место, без паузы.
            let handover = NativeAudio.shared.handoverSeconds
            let time = handover ?? webTime
            let paused = handover == nil && webPaused
            components.queryItems = [URLQueryItem(name: "v", value: id), URLQueryItem(name: "t", value: "\(time.safeInt)s")]
                + (list.map { [URLQueryItem(name: "list", value: $0)] } ?? [])
            if let url = components.url {
                // Играет — веб-плеер не гасим, пока не заиграет системный (без тишины между ними); на паузе — сразу.
                if paused || handover != nil {
                    webView.load(URLRequest(url: URL(string: "about:blank")!))
                } else {
                    takeover = (id, webTime, Date())
                }
                musicView.systemPlayer = true
                NativeAudio.shared.start(url: url, queue: queueOrder?.contains(id) == true ? queueOrder : nil, paused: paused)
            }
        }
        UIView.transition(with: self, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.updateVisibility()
        }
        if let id = currentVideoID { updateMiniArtwork(id) }
        applyPageState()
        setNeedsLayout()
    }

    /// Канал исполнителя: у системного плеера — со страницы трека, у веб-плеера — из ответа плеера YouTube.
    private func openArtist() {
        guard let id = currentVideoID else { return }
        if NativeAudio.shared.active {
            if let channel = NativeAudio.shared.channel(for: id) { onOpenArtist?(channel.id, channel.name) }
            return
        }
        let js = "(() => { try { const r = document.getElementById('movie_player').getPlayerResponse().videoDetails; "
            + "return [r.channelId, r.author]; } catch (e) {} const d = (window.ytInitialPlayerResponse || {}).videoDetails; "
            + "return d ? [d.channelId, d.author] : null; })()"
        webView.evaluateJavaScript(js) { [weak self] value, _ in
            guard let pair = value as? [String], pair.count == 2, !pair[0].isEmpty else { return }
            self?.onOpenArtist?(pair[0], pair[1])
        }
    }

    private func showFallbackReason(_ reason: String) {
        AppJournal.add("окно причины: \(reason)")
        guard var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let device = UIDevice.current
        let details = "\(reason)\n\n\(device.model), \(device.systemName) \(device.systemVersion)\n\(YouTubeSession.summary)"
        let alert = UIAlertController(title: "Системный плеер не смог включить трек", message: details + "\n\nИграет обычный плеер.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: tr("Скопировать"), style: .default) { _ in UIPasteboard.general.string = details })
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        top.present(alert, animated: true)
    }

    /// «Далее» — снизу листом поверх плеера.
    private func showUpNext() {
        guard musicMode, var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        guard !((top as? UINavigationController)?.viewControllers.first is UpNextViewController) else { return }
        let upNext = UpNextViewController()
        // У обычного плеера YouTube — ещё и его страница (раньше её открывала кнопка списка).
        if !NativeAudio.shared.active { upNext.onShowPage = { [weak self] in self?.setShowingPage(true) } }
        let nav = UINavigationController(rootViewController: upNext)
        nav.overrideUserInterfaceStyle = .dark
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        top.present(nav, animated: true)
    }

    private func setShowingPage(_ on: Bool) {
        showingPage = on
        UIView.transition(with: self, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.updateVisibility()
        }
    }

    @objc private func updateLikeButton() {
        let liked = currentTrack.map { CloudLikes.shared.isLiked($0.id) } ?? false
        likeButton.isEnabled = currentTrack != nil
        miniLikeButton.isEnabled = currentTrack != nil
        guard liked != likeShown else { return }
        likeShown = liked
        for (button, size) in [(likeButton, CGFloat(18)), (miniLikeButton, CGFloat(20))] {
            button.setImage(UIImage(systemName: liked ? "heart.fill" : "heart",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)), for: .normal)
            button.tintColor = liked ? Self.accent : .white
            button.accessibilityLabel = liked ? tr("Убрать из «Понравившихся»") : tr("Добавить в «Понравившиеся»")
        }
    }

    @objc private func likeTapped(_ sender: UIButton) {
        guard let track = currentTrack else { return }
        let liked = !CloudLikes.shared.isLiked(track.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        CloudLikes.shared.setLiked(track, liked)
        UIView.animate(withDuration: 0.12, animations: { sender.transform = CGAffineTransform(scaleX: 1.3, y: 1.3) }) { _ in
            UIView.animate(withDuration: 0.2) { sender.transform = .identity }
        }
        guard sender === likeButton else { return } // в мини-полоске хватает закрашенного ♡
        showToast(liked ? tr("Добавлено в «Понравившиеся»") : tr("Убрано из «Понравившихся»"),
                  at: CGPoint(x: bounds.midX, y: topBar.frame.maxY + 40))
    }

    /// «Картинка в картинке». Вызов из приложения WebKit считает нажатием пользователя, поэтому PiP разрешён.
    @objc private func pipTapped() {
        command("pip")
    }

    /// Видео — в свой плеер (SABR) с того же места; веб-страница на паузе, а когда свой заиграл — выгружается
    /// (два плеера спорили бы за экран блокировки). Закрыли — страница снова с того места, где остановились.
    @objc private func nativeVideoTapped() {
        guard !musicMode, !nativeVideoShown, let id = currentVideoID, var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let pageURL = webView.url
        let wasPaused = webPaused
        var unloaded = false
        nativeVideoShown = true
        command("pause")
        let controller = SabrVideoViewController(videoID: id, title: topTitleLabel.text ?? "", startTime: webTime)
        controller.onStarted = { [weak self] in
            unloaded = true
            self?.webView.load(URLRequest(url: URL(string: "about:blank")!))
        }
        controller.onClose = { [weak self] time in
            guard let self else { return }
            self.nativeVideoShown = false
            guard unloaded else {
                if !wasPaused { self.command("play") }
                return
            }
            // Страница снова — с того места, где остановился свой плеер.
            var components = URLComponents(string: "https://m.youtube.com/watch")
            let list = pageURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }?.first { $0.name == "list" }?.value
            components?.queryItems = [URLQueryItem(name: "v", value: id), URLQueryItem(name: "t", value: "\((time ?? self.webTime).safeInt)s")]
                + (list.map { [URLQueryItem(name: "list", value: $0)] } ?? [])
            if let url = components?.url { self.webView.load(URLRequest(url: url)) }
        }
        top.present(controller, animated: true)
    }

    /// Веб-плеер замолкает: системный плеер заиграл (или владелец что-то нажал, пока он грузился).
    private func endTakeover() {
        guard takeover != nil else { return }
        takeover = nil
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    func command(_ name: String) {
        if let resume = pendingResume {
            startResume(resume, from: name == "next" ? 0 : resume.time)
            if name == "next" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.command("next") } }
            return
        }
        endTakeover()
        if NativeAudio.shared.active {
            NativeAudio.shared.handle(name)
        } else {
            runJS("window.__fon && __fon.cmd && __fon.cmd('\(name)')")
        }
    }

    /// Приложение ушло в фон. Пока звук не пошёл (видео ещё грузится или WebKit поставил паузу),
    /// iOS усыпляет и приложение, и WebKit — видео так и не начнёт играть. Поэтому раз в секунду
    /// (до ~25 с, сколько iOS даёт фоновой задаче) зовём страницу: вызов будит WebKit, а страница
    /// помогает видео стартовать. Когда звук идёт, iOS уже не усыпляет приложение — done().
    func watchBackgroundStart(done: @escaping () -> Void) {
        stopBackgroundWatch()
        // Системный плеер играет в фоне сам — помогать ему не нужно.
        guard !NativeAudio.shared.active, let url = webView.url, WebViewFactory.isYouTube(url) else { return done() }
        var tick = 0
        var finished = false
        let finish: () -> Void = { [weak self] in
            guard !finished else { return }
            finished = true
            self?.stopBackgroundWatch()
            done()
        }
        // Первый толчок — сразу (раньше ждали секунду, отсюда пауза ~1 с при сворачивании), дальше раз в 0,5 с.
        let step: () -> Void = { [weak self] in
            guard let self else { return finish() }
            tick += 1
            let js = "window.__fon && __fon.backgroundTick ? __fon.backgroundTick(\(tick == 1)) : 'none'"
            self.webView.evaluateJavaScript(js) { result, _ in
                let state = result as? String ?? "none"
                // iOS ставит паузу не сразу при сворачивании, а через долю секунды — секунду (в 1.52 следили
                // ~1 с и пропускали её). Поэтому следим всё время, что iOS даёт фоновой задаче (~25 с),
                // а раньше отпускаем, только если пользователь сам поставил паузу.
                if tick == 50 && state != "playing" { AppJournal.add("веб-плеер в фоне не заиграл за 25 с: \(state)") }
                if state == "idle" || tick >= 50 { finish() }
            }
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in step() }
        RunLoop.main.add(timer, forMode: .common)
        backgroundWatch = timer
        step()
    }

    func stopBackgroundWatch() {
        backgroundWatch?.invalidate()
        backgroundWatch = nil
    }

    /// Наушники отключили: это пауза, в фоне сами звук не включаем.
    func markUserPaused() {
        stopBackgroundWatch()
        if NativeAudio.shared.active { NativeAudio.shared.pause() }
        runJS("window.__fon && __fon.markUserPaused && __fon.markUserPaused()")
    }

    // MARK: - Полный экран

    private func setFullscreen(_ on: Bool, vertical: Bool = false) {
        guard on != isFullscreen else { return }
        isFullscreen = on
        if !on { controlsShown = false }
        sentSafeArea = nil // страница могла перезагрузиться — отступы передаём заново
        updateVisibility()
        updateFullBar()
        setNeedsLayout()
        onFullscreenChanged?(on, vertical)
        // После поворота экрана — ещё раз перерисовать видео, когда раскладка устоится.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.repaint() }
    }

    /// WebKit иногда теряет картинку видео после поворота или смены раскладки — просим перерисовать.
    func repaint() {
        runJS("window.__fon && __fon.repaint && __fon.repaint()")
    }

    func exitFullscreen() {
        runJS("window.__fon && __fon.setFull && __fon.setFull(false)")
    }

    @objc private func exitFullTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        exitFullscreen()
    }

    /// Кнопка выхода и название сверху — пока видна панель YouTube.
    private func updateFullBar() {
        let show = isFullscreen && controlsShown
        if show { fullBar.isHidden = false }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            self.fullBar.alpha = show ? 1 : 0
        }, completion: { _ in
            if !(self.isFullscreen && self.controlsShown) { self.fullBar.isHidden = true }
        })
    }

    // MARK: - Перетаскивание вниз

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dragGesture else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        guard mode == .expanded else { return false }
        let v = dragGesture.velocity(in: self)
        guard v.y > 0, v.y > abs(v.x) * 1.5 else { return false }
        // Меню YouTube тянут вниз, чтобы закрыть его, — там свайп не наш. Выше меню (по видео) — наш.
        if youTubeMenuOpen && !nativeMusic {
            let y = dragGesture.location(in: webView).y
            if youTubeMenuTop < 0 || y >= youTubeMenuTop - 12 { return false }
        }
        if isFullscreen { return true }
        let p = dragGesture.location(in: self)
        if nativeMusic { return !musicView.blocksDrag(at: convert(p, to: musicView)) }
        // На странице — только по самому видео (и шапке над ним), чтобы не мешать прокрутке.
        let videoHeight = min(bounds.width, bounds.height * 1.4) * 9 / 16
        return p.y < webView.frame.minY + videoHeight
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func handleDrag(_ pan: UIPanGestureRecognizer) {
        let ty = max(0, pan.translation(in: superview).y)
        let velocity = pan.velocity(in: superview).y

        // Жест, начатый в полном экране, только выходит из него — до самого конца жеста.
        // Иначе YouTube (у него свой свайп выхода) закрывал полный экран посреди жеста,
        // остаток свайпа сворачивал плеер, и видео пропадало (чёрный экран со звуком).
        if pan.state == .began { dragStartedInFullscreen = isFullscreen }
        if dragStartedInFullscreen {
            // Видео в полном экране тоже едет за пальцем (с сопротивлением) и плавно возвращается.
            switch pan.state {
            case .changed:
                webView.transform = CGAffineTransform(translationX: 0, y: rubberBand(ty, limit: bounds.height * 0.35))
            case .ended, .cancelled, .failed:
                let exit = pan.state == .ended && isFullscreen && (ty > 80 || velocity > 800)
                springBack(webView, from: ty, velocity: velocity)
                if exit { exitFullscreen() }
                dragStartedInFullscreen = false
            default:
                break
            }
            return
        }

        switch pan.state {
        case .began:
            // Страница не должна прокручиваться вместе с плеером.
            webView.scrollView.panGestureRecognizer.isEnabled = false
            webView.scrollView.panGestureRecognizer.isEnabled = true
        case .changed:
            transform = CGAffineTransform(translationX: 0, y: ty)
            layer.cornerRadius = min(24, ty / 6)
        case .ended, .cancelled, .failed:
            if pan.state == .ended, (ty > 140 && velocity > -200) || velocity > 900 {
                let current = frame
                transform = .identity
                frame = current
                releaseVelocity = max(0, velocity)
                onCollapse?() // дальше пружина от MainViewController со скоростью пальца
                UIView.animate(withDuration: 0.3) { self.layer.cornerRadius = 0 }
            } else {
                springBack(self, from: ty, velocity: velocity)
                UIView.animate(withDuration: 0.3) { self.layer.cornerRadius = 0 }
            }
        default:
            break
        }
    }

    /// Мини-плеер: тянем вверх — полоска едет за пальцем, отпустили — разворачивается с той же скоростью.
    @objc private func handleMiniDrag(_ pan: UIPanGestureRecognizer) {
        guard mode == .mini else { return }
        let dy = pan.translation(in: superview).y
        let velocity = pan.velocity(in: superview).y
        switch pan.state {
        case .changed:
            transform = CGAffineTransform(translationX: 0, y: dy < 0 ? -rubberBand(-dy, limit: 120) : rubberBand(dy, limit: 24))
        case .ended, .cancelled, .failed:
            if pan.state == .ended, dy < -30 || velocity < -400 {
                let current = frame
                transform = .identity
                frame = current
                releaseVelocity = max(0, -velocity)
                onExpand?()
            } else if pan.state == .ended, dy > 40 || velocity > 500 {
                // Вниз — закрыть (в режиме музыки вместо ✕ теперь ⏭).
                UIView.animate(withDuration: 0.2, animations: {
                    self.alpha = 0
                }, completion: { _ in
                    self.alpha = 1
                    self.transform = .identity
                    self.stop()
                    self.onClose?()
                })
            } else {
                springBack(self, from: abs(dy), velocity: -abs(velocity))
            }
        default:
            break
        }
    }

    /// Сопротивление, как у прокрутки iOS: чем дальше тянешь, тем медленнее едет.
    private func rubberBand(_ offset: CGFloat, limit: CGFloat) -> CGFloat {
        guard offset > 0, limit > 0 else { return 0 }
        return limit * (1 - 1 / (offset / limit * 0.55 + 1))
    }

    /// Вернуть вид на место пружиной, подхватив скорость пальца.
    private func springBack(_ view: UIView, from distance: CGFloat, velocity: CGFloat) {
        let initial = distance > 1 ? max(-8, min(8, -velocity / distance)) : 0
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: initial,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            view.transform = .identity
        }
    }

    // MARK: - Раскладка

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        miniTint.frame = bounds
        CATransaction.commit()
        let w = bounds.width
        musicView.frame = bounds
        switch mode {
        case .mini:
            let h = bounds.height
            let leftWidth: CGFloat
            if musicMode {
                // Обложка трека (16:9, как видео); маленький веб-плеер прячется под ней и продолжает играть.
                let side = h - 16
                miniArtwork.frame = CGRect(x: 8, y: 8, width: (side * 16 / 9).rounded(), height: side)
                webView.frame = miniArtwork.frame
                leftWidth = miniArtwork.frame.maxX
            } else {
                // Режим видео — маленькое окно с видео, как в приложении YouTube (просьба владельца после 1.78):
                // видео на всё окно, ⏸ снизу слева, ✕ сверху справа; нажатие — развернуть, вниз — закрыть.
                webView.frame = bounds
                let b: CGFloat = 36
                playPauseButton.frame = CGRect(x: 6, y: h - b - 6, width: b, height: b)
                closeButton.frame = CGRect(x: w - b - 6, y: 6, width: b, height: b)
                progressView.frame = CGRect(x: 0, y: h - 3, width: w * progress, height: 3)
                return
            }
            let buttonW: CGFloat = 48
            closeButton.frame = CGRect(x: w - buttonW, y: 0, width: buttonW, height: h)
            playPauseButton.frame = CGRect(x: w - buttonW * 2, y: 0, width: buttonW, height: h)
            miniLikeButton.frame = CGRect(x: w - buttonW * 3, y: 0, width: buttonW, height: h)
            let textX = leftWidth + 12
            let textW = max(0, miniLikeButton.frame.minX - textX - 4)
            titleLabel.frame = CGRect(x: textX, y: h / 2 - 19, width: textW, height: 20)
            subtitleLabel.frame = CGRect(x: textX, y: h / 2 + 1, width: textW, height: 18)
            progressView.frame = CGRect(x: 0, y: h - 2, width: w * progress, height: 2)
        case .expanded:
            if isFullscreen {
                // Видео — на весь экран (с полями видео стало мельче — владельцу не понравилось),
                // а кнопки YouTube — в безопасной области: странице передаём отступы «чёлки» и полоски «домой».
                webView.frame = bounds
                fullBar.insets = safeAreaInsets
                fullBar.frame = CGRect(x: 0, y: 0, width: w, height: safeAreaInsets.top + 56)
                bringSubviewToFront(fullBar)
                sendSafeArea()
                return
            }
            let top = safeAreaInsets.top
            topBar.frame = CGRect(x: 0, y: 0, width: w, height: top + 44)
            collapseButton.frame = CGRect(x: safeAreaInsets.left + 4, y: top, width: 48, height: 44)
            pipButton.frame = CGRect(x: w - safeAreaInsets.right - 100, y: top, width: 48, height: 44)
            likeButton.frame = CGRect(x: w - safeAreaInsets.right - 148, y: top, width: 48, height: 44)
            nativeVideoButton.frame = CGRect(x: w - safeAreaInsets.right - 196, y: top, width: 48, height: 44)
            musicButton.frame = CGRect(x: w - safeAreaInsets.right - 52, y: top, width: 48, height: 44)
            topTitleLabel.frame = CGRect(x: safeAreaInsets.left + 56, y: top, width: max(0, w - safeAreaInsets.left - safeAreaInsets.right - 56 - 200), height: 44)
            // Шапку YouTube (логотип, поиск, ⋮; 48 pt) прячем под нашей верхней панелью: страница сдвинута вверх на её высоту.
            // Убирать шапку стилями нельзя — от её высоты считаются прилипающие блоки страницы (вышел зазор над чипами).
            webView.frame = CGRect(x: safeAreaInsets.left, y: topBar.frame.maxY - pageHeaderHeight,
                                   width: w - safeAreaInsets.left - safeAreaInsets.right,
                                   height: bounds.height - topBar.frame.maxY + pageHeaderHeight)
        }
    }

    private var sentSafeArea: UIEdgeInsets?

    private func sendSafeArea() {
        let i = safeAreaInsets
        guard i != sentSafeArea else { return }
        sentSafeArea = i
        runJS("window.__fon && __fon.setSafe && __fon.setSafe(\(i.top), \(i.right), \(i.bottom), \(i.left))")
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    private func updateMiniArtwork(_ id: String) {
        guard id != miniArtworkID else { return }
        miniArtworkID = id
        onTrackChanged?(id)
        ArtworkLoader.shared.load(id, size: .small) { [weak self] image, color in
            guard let self, self.miniArtworkID == id else { return }
            self.miniArtwork.image = image
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.8)
            self.miniTint.backgroundColor = (color ?? .clear).withAlphaComponent(0.3).cgColor
            CATransaction.commit()
        }
    }

    // MARK: - Кнопки

    @objc private func togglePlay() { command("toggle") }

    @objc private func closeTapped() {
        // Режим музыки — как в Apple Music: справа ⏭, а закрыть — смахнуть мини-плеер вниз.
        if musicMode {
            command("next")
            return
        }
        stop()
        onClose?()
    }

    @objc private func miniTapped() {
        if mode == .mini { onExpand?() }
    }

    @objc private func collapseTapped() {
        if mode == .expanded { onCollapse?() }
    }

    // MARK: - JavaScript

    private func runJS(_ code: String) {
        webView?.evaluateJavaScript("try { \(code) } catch (e) {} ; void 0", completionHandler: nil)
    }

    /// Что играет сейчас (веб-плеер раз в секунду или системный плеер) — мини-полоска, шапка и музыкальный экран.
    // MARK: - Последний трек при запуске

    struct LastSession: Codable {
        var id: String
        var title: String
        var artist: String
        var time: Double
        var duration: Double
        var queue: [String]?
        var list: String?
        var source: String?
    }

    static let lastSessionKey = "lastSession"

    /// При запуске (режим музыки): последний трек — в мини-плеер на паузе. true — есть что показать.
    func prepareResume() -> Bool {
        guard musicMode, currentVideoID == nil,
              let data = UserDefaults.standard.data(forKey: Self.lastSessionKey),
              let saved = try? JSONDecoder().decode(LastSession.self, from: data), !saved.id.isEmpty else { return false }
        pendingResume = saved
        Self.hasMedia = true
        queueOrder = saved.queue
        queueIDs = saved.queue.map { Set($0) }
        musicView.sourceName = saved.source ?? (saved.list?.hasPrefix("RD") == true ? tr("Микс") : "YouTube")
        musicView.reset(id: saved.id)
        musicView.systemPlayer = Settings.nativeAudio && NativeAudio.shared.canStartMusic(saved.id)
        AppJournal.add("запуск: в мини-плеере последний трек \(saved.id)")
        applyState(id: saved.id, title: saved.title, artist: saved.artist, paused: true, time: saved.time, duration: saved.duration, loop: false)
        updateVisibility()
        return true
    }

    /// Нажали ▶ (или ⏭) в мини-плеере с последним треком — включаем его с того же места, тем же списком.
    private func startResume(_ saved: LastSession, from time: Double) {
        pendingResume = nil
        guard var components = URLComponents(string: "https://m.youtube.com/watch") else { return }
        let list = saved.list ?? (saved.queue == nil ? "RD" + saved.id : nil)
        components.queryItems = [URLQueryItem(name: "v", value: saved.id), URLQueryItem(name: "t", value: "\(time.safeInt)s")]
            + (list.map { [URLQueryItem(name: "list", value: $0)] } ?? [])
        guard let url = components.url else { return }
        load(url, source: saved.source, queue: saved.queue)
    }

    /// Что играет — раз в 5 с (и при паузе) в UserDefaults: при следующем запуске мини-плеер покажет этот трек.
    private func saveSession(id: String, title: String, artist: String, paused: Bool, time: Double, duration: Double) {
        guard musicMode, pendingResume == nil, !title.isEmpty, title != tr("Загрузка…"), time.isFinite, duration.isFinite else { return }
        guard Date().timeIntervalSince(lastSessionSaved) > 5 || paused != shownPaused else { return }
        lastSessionSaved = Date()
        let list = NativeAudio.shared.active ? NativeAudio.shared.listID
            : webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value }
        let near = duration > 0 && time > duration - 5 // почти доиграл — в следующий раз с начала
        let session = LastSession(id: id, title: title, artist: artist, time: near ? 0 : time, duration: duration,
                                  queue: queueOrder.map { Array($0.prefix(50)) }, list: list, source: musicView.sourceName)
        if let data = try? JSONEncoder().encode(session) { UserDefaults.standard.set(data, forKey: Self.lastSessionKey) }
    }

    private func applyState(id: String?, title: String, artist: String, paused: Bool, time: Double, duration: Double, loop: Bool) {
        if let id { saveSession(id: id, title: title, artist: artist, paused: paused, time: time, duration: duration) }
        let shown = musicMode ? TrackTitle.clean(title: title, artist: artist) : (title: title, artist: artist)
        // Состояние приходит дважды в секунду — подписи и значок трогаем, только если они изменились.
        if titleLabel.text != shown.title { titleLabel.text = shown.title }
        if subtitleLabel.text != shown.artist { subtitleLabel.text = shown.artist }
        if topTitleLabel.text != title {
            topTitleLabel.text = title
            fullBar.titleLabel.text = title
        }
        if shownPaused != paused {
            shownPaused = paused
            let symbols = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            playPauseButton.setImage(UIImage(systemName: paused ? "play.fill" : "pause.fill", withConfiguration: symbols), for: .normal)
        }
        progress = duration > 0 ? CGFloat(min(1, max(0, time / duration))) : 0
        if !NativeAudio.shared.active {
            webTime = time
            webPaused = paused
        }
        if mode == .mini { progressView.frame.size.width = bounds.width * progress }
        guard let id else { return }
        currentVideoID = id
        let clean = TrackTitle.clean(title: title, artist: artist)
        if currentTrack?.id != id || currentTrack?.title != clean.title {
            currentTrack = Track(id: id, title: clean.title, artist: clean.artist)
            updateLikeButton()
        }
        // «Далее» у обычного плеера (режим музыки на iPad): текущий трек и список YouTube.
        if musicMode, !NativeAudio.shared.active, let track = currentTrack { WebQueue.shared.update(track: track, rawTitle: title, url: webView.url) }
        // Дослушал или пропустил — для «Открытий» и миксов (`Taste`).
        if musicMode, let track = currentTrack { Taste.shared.progress(track, time: time, duration: duration) }
        if let queue = queueIDs, !queue.contains(id) {
            queueIDs = nil
            musicView.sourceName = tr("Похожие треки")
        }
        updateMiniArtwork(id)
        musicView.update(id: id, title: title, artist: artist, paused: paused, time: time, duration: duration, loop: loop)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "state":
            let webTimeNow = (body["time"] as? NSNumber)?.doubleValue ?? 0
            let webPlaying = body["active"] as? Bool == true && body["paused"] as? Bool == false
            // Режим видео: страница заиграла — звук системного плеера, игравший всё это время, выключаем;
            // угадали с загрузкой неточно (>1,5 с) — веб-плеер догоняет.
            if NativeAudio.shared.handingOver, webPlaying, webTimeNow > 0.2,
               let native = NativeAudio.shared.finishHandover(webID: body["id"] as? String), abs(native - webTimeNow) > 1.5 {
                runJS("window.__fon && __fon.cmd && __fon.cmd('seek', \(native))")
            }
            // Режим музыки: веб-плеер ещё играет, пока системный ищет поток, — запоминаем, где он.
            if let current = takeover, NativeAudio.shared.active {
                if webPlaying, body["id"] as? String == current.id { takeover = (current.id, webTimeNow, Date()) } else { endTakeover() }
            }
            guard body["active"] as? Bool == true, !NativeAudio.shared.active else { return }
            applyState(id: body["id"] as? String, title: body["title"] as? String ?? "", artist: body["artist"] as? String ?? "",
                       paused: body["paused"] as? Bool ?? true, time: (body["time"] as? NSNumber)?.doubleValue ?? 0,
                       duration: (body["duration"] as? NSNumber)?.doubleValue ?? 0, loop: body["loop"] as? Bool ?? false)
        case "account":
            YouTubeAccount.update(body)
        case "search":
            onSearch?(body["query"] as? String)
        case "played":
            guard musicMode, let id = body["id"] as? String else { return }
            let clean = TrackTitle.clean(title: body["title"] as? String ?? "", artist: body["artist"] as? String ?? "")
            Library.shared.recordPlay(Track(id: id, title: clean.title, artist: clean.artist))
        case "queueTook":
            if let id = body["id"] as? String { WebQueue.shared.took(id) }
        case "trackEnding":
            AppJournal.add("веб-плеер: трек заканчивается")
            onTrackEnding?()
        case "menu":
            youTubeMenuOpen = body["open"] as? Bool == true
            youTubeMenuTop = CGFloat((body["top"] as? NSNumber)?.doubleValue ?? -1)
        case "fullscreen":
            setFullscreen(body["on"] as? Bool == true, vertical: body["vertical"] as? Bool == true)
        case "header":
            let height = CGFloat((body["height"] as? NSNumber)?.doubleValue ?? 48)
            if height > 0, height < 100, height != pageHeaderHeight {
                pageHeaderHeight = height
                setNeedsLayout()
            }
        case "controls":
            controlsShown = body["shown"] as? Bool == true
            updateFullBar()
        case "browse":
            if let s = body["url"] as? String, let url = URL(string: s) { onOpenInBrowse?(url) }
        default:
            break
        }
    }

    /// Если внутри плеера всё-таки открылась не страница видео — переносим её в основное окно.
    private func urlChanged(_ url: URL?) {
        guard let url, WebViewFactory.isYouTube(url) else { return }
        if url.path == "/watch" {
            currentVideoID = Self.videoID(from: url) ?? currentVideoID
            return
        }
        if url.path == "/watch_videos" { return } // свой плейлист: YouTube сейчас перенаправит на /watch
        onOpenInBrowse?(url)
        if webView.canGoBack { webView.goBack() }
    }

    static func videoID(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    // MARK: - WKNavigationDelegate / WKUIDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(WebViewFactory.policy(for: navigationAction))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        applyPageState() // повторно применяем режимы после перезагрузки страницы
        WebQueue.shared.pageReloaded()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { onOpenInBrowse?(url) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        AppJournal.add("iOS выгрузила страницу плеера из памяти — грузим снова")
        if let url = webView.url { webView.load(URLRequest(url: url)) }
    }
}

extension UIView {
    /// Короткая подсказка поверх экрана, сама исчезает.
    func showToast(_ text: String, at center: CGPoint, duration: Double = 1.4) {
        let toast = UILabel()
        toast.text = text
        toast.font = .systemFont(ofSize: 14, weight: .semibold)
        toast.textColor = .white
        toast.textAlignment = .center
        toast.numberOfLines = 0
        toast.backgroundColor = UIColor(white: 0.15, alpha: 0.95)
        toast.layer.cornerRadius = 16
        toast.clipsToBounds = true
        // Длинный текст переносится: ширина — не больше ширины экрана без полей.
        let fit = toast.sizeThatFits(CGSize(width: max(100, bounds.width - 64), height: .greatestFiniteMagnitude))
        toast.frame.size = CGSize(width: min(fit.width + 24, bounds.width - 32), height: max(32, fit.height + 14))
        toast.center = center
        addSubview(toast)
        UIView.animate(withDuration: 0.3, delay: duration, options: []) { toast.alpha = 0 } completion: { _ in toast.removeFromSuperview() }
    }
}


/// Верхняя полоса полного экрана: кнопка выхода и название видео на мягком затемнении. Касания принимает только кнопка —
/// остальное достаётся странице (панель YouTube, свайпы).
private final class FullscreenBar: UIView {
    let exitButton = UIButton(type: .system)
    let titleLabel = UILabel()
    var insets: UIEdgeInsets = .zero { didSet { setNeedsLayout() } }
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.colors = [UIColor(white: 0, alpha: 0.65).cgColor, UIColor(white: 0, alpha: 0).cgColor]
        layer.addSublayer(gradient)
        exitButton.setImage(UIImage(systemName: "arrow.down.right.and.arrow.up.left",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        exitButton.tintColor = .white
        exitButton.accessibilityLabel = tr("Выйти из полного экрана")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)
        addSubview(exitButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
        let top = insets.top
        exitButton.frame = CGRect(x: insets.left + 4, y: top + 4, width: 48, height: 44)
        // Справа у панели YouTube субтитры и ⚙ — название до них.
        let x = insets.left + 56
        titleLabel.frame = CGRect(x: x, y: top + 4, width: max(0, bounds.width - x - insets.right - 150), height: 44)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let p = convert(point, to: exitButton)
        return exitButton.point(inside: p, with: event) && !isHidden && alpha > 0.1 ? exitButton : nil
    }
}
