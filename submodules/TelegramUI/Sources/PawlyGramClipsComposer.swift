import UIKit
import AsyncDisplayKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import Display
import SwiftSignalKit
import ComponentFlow
import ChatPresentationInterfaceState
import ChatEntityKeyboardInputNode
import ChatTextInputPanelNode
import TextFormat
import DeviceAccess
import UniversalMediaPlayer
import AudioWaveform
import AudioWaveformComponent

// The system owns the entire keyboard rectangle, including during interactive dismissal.
private final class ClipEntityKeyboard: UIInputView {
    private let context: AccountContext
    private let peer: EnginePeer.Id
    private var node: ChatEntityKeyboardInputNode?
    private let ready = MetaDisposable()

    init(context: AccountContext, peer: EnginePeer.Id, interaction: ChatEntityKeyboardInputNode.Interaction) {
        self.context = context
        self.peer = peer
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 300), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = UIColor(white: 0.12, alpha: 1)
        let data = ChatEntityKeyboardInputNode.inputData(
            context: context, chatPeerId: peer, areCustomEmojiEnabled: true, hasTrending: true,
            hasStickers: true, hasGifs: false, maskEdge: .clip, forceHasPremium: true, sendGif: nil
        )
        interaction.forceTheme = defaultDarkColorPresentationTheme
        ready.set((data |> take(1) |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else { return }
            let node = ChatEntityKeyboardInputNode(
                context: context, currentInputData: value, updatedInputData: data,
                defaultToEmojiTab: true, opaqueTopPanelBackground: true, useOpaqueTheme: true,
                interaction: interaction, chatPeerId: peer, stateContext: ChatEntityKeyboardInputNode.StateContext(), forceHasPremium: true
            )
            node.externalTopPanelContainerImpl = nil
            self.node = node
            self.addSubview(node.view)
            self.setNeedsLayout()
        }))
    }

    required init?(coder: NSCoder) { return nil }
    deinit { ready.dispose() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let node, bounds.width > 1, bounds.height > 1 else { return }
        let p = context.sharedContext.currentPresentationData.with { $0 }
        let state = ChatPresentationInterfaceState(
            chatWallpaper: .color(0), theme: defaultDarkColorPresentationTheme, preferredGlassType: .default, strings: p.strings,
            dateTimeFormat: p.dateTimeFormat, nameDisplayOrder: p.nameDisplayOrder,
            limitsConfiguration: context.currentLimitsConfiguration.with { $0 }, fontSize: p.chatFontSize,
            bubbleCorners: p.chatBubbleCorners, accountPeerId: context.account.peerId, mode: .standard(.default),
            chatLocation: .peer(id: peer), subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false,
            activeGroupCallInfo: nil, hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil,
            replyMessage: nil, accountPeerColor: nil, businessIntro: nil
        )
        let _ = node.updateLayout(
            width: bounds.width, leftInset: safeAreaInsets.left, rightInset: safeAreaInsets.right,
            bottomInset: safeAreaInsets.bottom, standardInputHeight: bounds.height, inputHeight: bounds.height,
            maximumHeight: bounds.height, inputPanelHeight: 0, transition: .immediate,
            interfaceState: state, layoutMetrics: LayoutMetrics(widthClass: .compact, heightClass: .compact, orientation: nil),
            deviceMetrics: DeviceMetrics.iPhone12, isVisible: true, isExpanded: false
        )
        node.frame = bounds
    }
}

final class ClipComposer: UIView {
    let context: AccountContext
    let peer: EnginePeer.Id
    let placeholder: String
    let state = ChatTextInputPanelComponent.ExternalState()
    private let host = ComponentView<Empty>()
    private var panel: ChatTextInputPanelComponent.View? { host.view as? ChatTextInputPanelComponent.View }
    private var keyboard: ClipEntityKeyboard?
    private var enabled = true
    private let request = MetaDisposable()
    private let result = MetaDisposable()
    private var recorder: ManagedAudioRecorder?
    private var generation = 0
    private var holding = false
    private var locked = false
    private var encoding = false
    var onChange: (() -> Void)?
    var send: (() -> Void)?
    var media: ((TelegramMediaFile, Bool) -> Void)?
    var presentPanel: ((ViewController) -> Void)?
    var navigation: (() -> NavigationController?)?
    var preview: ((TelegramMediaFile) -> Void)?
    var voiceFocus: ((Bool) -> Void)?
    var error: ((String, String) -> Void)?
    var inputTextState: ChatTextInputState { state.restoreDraft ?? state.textInputState }

    init(context: AccountContext, peer: EnginePeer.Id, placeholder: String) {
        self.context = context
        self.peer = peer
        self.placeholder = placeholder
        super.init(frame: .zero)
        state.beginVoice = { [weak self] in self?.begin() }
        state.endVoice = { [weak self] send in self?.finish(send) }
        state.previewVoice = { [weak self] in self?.finish(true, previewOnly: true) }
        state.lockVoice = { [weak self] in
            guard let self, self.holding else { return }
            self.locked = true
            if let recorder = self.recorder {
                self.state.embeddedRecording = .audio(recorder: recorder, isLocked: true)
                self.invalidatePanel()
            }
        }
        state.textChanged = { [weak self] in self?.invalidatePanel() }
        NotificationCenter.default.addObserver(self, selector: #selector(cancelVoice), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { return nil }
    deinit {
        recorder?.stop()
        result.dispose()
        request.dispose()
    }

    private func invalidatePanel() {
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
    }

    func restore(_ value: ChatTextInputState) {
        state.restoreDraft = value
        invalidatePanel()
    }

    func activateInput() { panel?.activateInput() }
    func configure(enabled: Bool) {
        self.enabled = enabled
        isUserInteractionEnabled = enabled && !encoding
    }

    func measure(width: CGFloat, maximum: CGFloat) -> CGFloat {
        let p = context.sharedContext.currentPresentationData.with { $0 }
        let control = ChatTextInputPanelComponent(
            externalState: state, context: context, theme: defaultDarkColorPresentationTheme, strings: p.strings, chatPeerId: peer,
            inlineActions: [.init(kind: .inputMode(state.embeddedKeyboard == nil ? .emoji : .text), action: { [weak self] in self?.toggleKeyboard() })],
            leftAction: .init(kind: .empty, action: {}), secondaryLeftAction: nil, rightAction: nil,
            secondaryRightAction: nil, sendAsConfiguration: nil, placeholder: placeholder, isEnabled: enabled,
            paidMessagePrice: nil, sendColor: .systemBlue, isSendDisabled: !enabled,
            hideKeyboard: false, insets: .zero, maxHeight: min(154, maximum), maxLength: 4096, allowConsecutiveNewlines: true,
            sendAction: { [weak self] in
                guard let self else { return }
                if self.holding { self.finish(true) }
                else if self.enabled && !self.encoding { self.send?() }
            }, sendContextAction: nil
        )
        let size = host.update(transition: .immediate, component: AnyComponent(control), environment: {}, forceUpdate: true, containerSize: CGSize(width: width, height: maximum))
        if let view = host.view {
            if view.superview == nil { addSubview(view) }
            view.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
        }
        return max(48, size.height)
    }

    private func toggleKeyboard() {
        if state.embeddedKeyboard != nil {
            state.embeddedKeyboard = nil
        } else {
            if keyboard == nil {
                let interaction = ChatEntityKeyboardInputNode.Interaction(
                    sendSticker: { [weak self] reference, _, scheduled, _, _, _, _, _, _ in
                        guard let self, self.enabled, !scheduled, !self.holding else { return false }
                        self.media?(reference.media, false)
                        return true
                    },
                    sendEmoji: { [weak self] text, attribute, _ in
                        self?.panel?.insertText(text: NSAttributedString(string: text, attributes: [ChatTextInputAttributes.customEmoji: attribute]))
                    },
                    sendGif: { _, _, _, _, _ in false }, sendBotContextResultAsGif: { _, _, _, _, _, _ in false },
                    editGif: { _, _ in }, updateChoosingSticker: { _ in },
                    switchToTextInput: { [weak self] in self?.state.embeddedKeyboard = nil; self?.invalidatePanel() },
                    dismissTextInput: { [weak self] in self?.panel?.deactivateInput() },
                    insertText: { [weak self] text in self?.panel?.insertText(text: text) },
                    backwardsDeleteText: { [weak self] in self?.panel?.deleteBackward() }, openStickerEditor: {},
                    presentController: { [weak self] screen, _ in self?.presentPanel?(screen) },
                    presentGlobalOverlayController: { [weak self] screen, _ in self?.presentPanel?(screen) },
                    getNavigationController: { [weak self] in self?.navigation?() },
                    requestLayout: { [weak self] _ in self?.keyboard?.setNeedsLayout() }
                )
                keyboard = ClipEntityKeyboard(context: context, peer: peer, interaction: interaction)
            }
            state.embeddedKeyboard = keyboard
        }
        onChange?()
        superview?.superview?.layoutIfNeeded()
        DispatchQueue.main.async { [weak self] in self?.activateInput() }
    }

    private func begin() {
        guard enabled, !holding, !encoding, inputTextState.isEmpty else { return }
        generation += 1
        let token = generation
        holding = true
        locked = false
        DeviceAccess.authorizeAccess(to: .microphone(.audio), onlyCheck: false, { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self, self.holding, self.generation == token, self.window != nil else { return }
                guard allowed else {
                    self.holding = false
                    self.error?("Разрешите доступ к микрофону в настройках iOS", "Allow microphone access in iOS Settings")
                    return
                }
                self.voiceFocus?(true)
                let shared = self.context.sharedContext
                self.request.set((shared.mediaManager.audioRecorder(resumeData: nil, beginWithTone: false, pauseMusicOnRecording: true, applicationBindings: shared.applicationBindings, beganWithTone: { _ in })
                |> take(1) |> deliverOnMainQueue).start(next: { [weak self] recorder in
                    guard let self, self.holding, self.generation == token else { return }
                    guard let recorder else { self.cancelVoice(); return }
                    self.recorder = recorder
                    self.state.embeddedRecording = .audio(recorder: recorder, isLocked: self.locked)
                    recorder.start()
                    self.invalidatePanel()
                }))
            }
        })
    }

    @objc func cancelVoice() { finish(false) }

    private func finish(_ submit: Bool, previewOnly: Bool = false) {
        guard holding else { return }
        holding = false
        generation += 1
        request.set(nil)
        let value = recorder
        recorder = nil
        state.embeddedRecording = nil
        value?.stop()
        invalidatePanel()
        voiceFocus?(false)
        guard submit else { return }
        guard let value else {
            error?("Удерживайте микрофон для записи", "Hold the microphone to record")
            return
        }
        encoding = true
        isUserInteractionEnabled = false
        result.set((value.takenRecordedData() |> take(1) |> deliverOnMainQueue).start(next: { [weak self, value] data in
            _ = value
            guard let self else { return }
            self.encoding = false
            self.isUserInteractionEnabled = self.enabled
            guard let data, data.duration >= 0.5, !data.compressedData.isEmpty else {
                self.error?("Слишком короткая запись", "Recording too short")
                return
            }
            let id = Int64.random(in: Int64.min ... Int64.max)
            let resource = LocalFileMediaResource(fileId: id)
            self.context.engine.resources.storeResourceData(id: EngineMediaResource.Id(resource.id), data: data.compressedData, synchronous: true)
            let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: id), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "audio/ogg", size: Int64(data.compressedData.count), attributes: [.Audio(isVoice: true, duration: max(1, Int(data.duration.rounded())), title: nil, performer: nil, waveform: data.waveform)], alternativeRepresentations: [])
            if previewOnly { self.preview?(file) }
            else { self.media?(file, true) }
        }))
    }
}

final class ClipVoiceRow: UIView {
    private let context: AccountContext
    private let file: TelegramMediaFile
    private let control = UIButton(type: .system)
    private let speed = UIButton(type: .system)
    private let time = UILabel()
    private let waveform = ComponentView<Empty>()
    private let samples: AudioWaveform?
    private let duration: Double
    private let progress = Promise<MediaPlayerStatus>()
    private var player: MediaPlayer?
    private let observer = MetaDisposable()
    private var playing = false
    private var rate: Double = 1
    var focus: ((Bool) -> Void)?

    init(context: AccountContext, file: TelegramMediaFile) {
        self.context = context
        self.file = file
        var seconds = 0
        var data: Data?
        for attribute in file.attributes {
            if case let .Audio(true, length, _, _, waveform) = attribute {
                seconds = length
                data = waveform
            }
        }
        duration = Double(max(1, seconds))
        if let data, !data.isEmpty, data.count <= 1024 {
            samples = AudioWaveform(bitstream: data, bitsPerSample: 5)
        } else { samples = nil }
        super.init(frame: .zero)
        backgroundColor = UIColor.systemBlue.withAlphaComponent(0.14)
        layer.cornerRadius = 19
        control.tintColor = .white
        control.backgroundColor = .systemBlue
        control.layer.cornerRadius = 17
        control.setImage(UIImage(systemName: "play.fill"), for: .normal)
        control.addTarget(self, action: #selector(toggleVoice), for: .touchUpInside)
        speed.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        speed.setTitle("1×", for: .normal)
        speed.addTarget(self, action: #selector(changeSpeed), for: .touchUpInside)
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        time.textColor = .secondaryLabel
        time.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
        addSubview(control)
        addSubview(speed)
        addSubview(time)
        progress.set(.single(MediaPlayerStatus(generationTimestamp: 0, duration: duration, dimensions: .zero, timestamp: 0, baseRate: 1, seekId: 0, status: .paused, soundEnabled: true)))
    }
    required init?(coder: NSCoder) { return nil }
    deinit { observer.dispose(); player?.pause() }

    override func layoutSubviews() {
        super.layoutSubviews()
        control.frame = CGRect(x: 7, y: 8, width: 34, height: 34)
        speed.frame = CGRect(x: bounds.width - 44, y: 3, width: 44, height: 44)
        time.frame = CGRect(x: 49, y: 31, width: 66, height: 14)
        let size = CGSize(width: max(10, bounds.width - 94), height: 24)
        let _ = waveform.update(transition: .immediate, component: AnyComponent(AudioWaveformComponent(
            backgroundColor: UIColor.systemBlue.withAlphaComponent(0.36), foregroundColor: .systemBlue,
            shimmerColor: nil, style: .middle, samples: samples?.samples ?? Data(), peak: samples?.peak ?? 0,
            status: progress.get(), isViewOnceMessage: false,
            seek: { [weak self] timestamp in
                guard let self, timestamp.isFinite else { return }
                self.preparePlayer()
                self.player?.seek(timestamp: timestamp, play: self.playing)
            }, updateIsSeeking: nil
        )), environment: {}, containerSize: size)
        if let wave = waveform.view {
            if wave.superview == nil { addSubview(wave) }
            wave.frame = CGRect(origin: CGPoint(x: 48, y: 6), size: size)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }

    func stop() {
        player?.pause()
        if playing {
            playing = false
            control.setImage(UIImage(systemName: "play.fill"), for: .normal)
            focus?(false)
        }
    }

    private func preparePlayer() {
        if player == nil {
            let item = MediaPlayer(voiceMessage: file, account: context.account, audioSession: context.sharedContext.mediaManager.audioSession)
            player = item
            progress.set(item.status)
            item.actionAtEnd = .action { [weak self] in
                DispatchQueue.main.async {
                    self?.player?.seek(timestamp: 0, play: false)
                    self?.stop()
                }
            }
            observer.set((item.status |> deliverOnMainQueue).start(next: { [weak self] value in
                guard let self, value.timestamp.isFinite else { return }
                let seconds = Int(max(0, self.duration - value.timestamp).rounded(.up))
                self.time.text = String(format: "%d:%02d", seconds / 60, seconds % 60)
            }))
        }
    }

    @objc private func toggleVoice() {
        guard !playing else { stop(); return }
        focus?(true)
        preparePlayer()
        playing = true
        player?.setBaseRate(rate)
        player?.play()
        control.setImage(UIImage(systemName: "pause.fill"), for: .normal)
    }
    @objc private func changeSpeed() {
        rate = rate == 1 ? 1.5 : (rate == 1.5 ? 2 : 1)
        speed.setTitle(rate == 1 ? "1×" : (rate == 1.5 ? "1.5×" : "2×"), for: .normal)
        player?.setBaseRate(rate)
    }
}
