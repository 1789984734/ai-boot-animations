import AppKit
import CoreImage.CIFilterBuiltins

private final class SteamWorkshopInputWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // The menu-bar app has no Edit menu to dispatch shortcuts to the field editor.
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, let editor = firstResponder as? NSTextView,
              editor.isFieldEditor, editor.isEditable, let field = editor.delegate as? NSTextField else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v": editor.paste(nil)
        case "a": editor.selectAll(nil)
        case "c":
            if !(field is NSSecureTextField) { editor.copy(nil) }
        case "x":
            if !(field is NSSecureTextField) { editor.cut(nil) }
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

@MainActor
final class SteamWorkshopSheet: NSWindowController {
    private enum LoginMode: Int { case saved, qr, credentials }
    private let importer: SteamWorkshopImporter
    private let applyVideo: (URL) -> Bool
    private let link = NSTextField(string: "")
    private let mode = NSPopUpButton()
    private static let temporaryLoginKey = "SteamWorkshopTemporaryLogin"
    private let temporaryLogin = NSButton(checkboxWithTitle: "不保存 Steam 登录", target: nil, action: nil)
    private let account = NSTextField(string: "")
    private let password = NSSecureTextField()
    private let code = NSSecureTextField()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let qrView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let stack = NSStackView()
    private let startButton = NSButton(title: "导入并设为背景", target: nil, action: nil)
    private let closeButton = NSButton(title: "取消", target: nil, action: nil)
    private let forgetButton = NSButton(title: "清除 Steam 登录", target: nil, action: nil)
    private let pasteButton = NSButton(title: "粘贴链接", target: nil, action: nil)
    private let approveButton = NSButton(title: "在手机上确认", target: nil, action: nil)
    private let useCodeButton = NSButton(title: "改用验证码", target: nil, action: nil)
    private let submitCodeButton = NSButton(title: "提交验证码", target: nil, action: nil)
    private var credentials = NSStackView()
    private var approval = NSStackView()
    private var codePrompt = NSStackView()
    private var qrBox = NSBox()
    private var saved: SteamWorkshopSession?
    private var job: Task<Void, Never>?

    init(importer: SteamWorkshopImporter, applyVideo: @escaping (URL) -> Bool) {
        self.importer = importer
        self.applyVideo = applyVideo
        let sheet = SteamWorkshopInputWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 265),
                                           styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "从 Steam 创意工坊导入"
        super.init(window: sheet)
        buildView()
        window?.initialFirstResponder = link
        reloadSession()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildView() {
        link.placeholderString = "Steam 创意工坊作品链接"
        link.setAccessibilityLabel("Steam 创意工坊作品链接")
        link.widthAnchor.constraint(equalToConstant: 310).isActive = true
        account.placeholderString = "Steam 账号名"
        account.setAccessibilityLabel("Steam 账号名")
        password.placeholderString = "Steam 密码"
        password.setAccessibilityLabel("Steam 密码")
        code.placeholderString = "Steam Guard 验证码"
        code.setAccessibilityLabel("Steam Guard 验证码")
        for field in [account, password] { field.widthAnchor.constraint(equalToConstant: 394).isActive = true }
        code.widthAnchor.constraint(equalToConstant: 210).isActive = true
        status.preferredMaxLayoutWidth = 394
        status.textColor = .secondaryLabelColor
        temporaryLogin.state = UserDefaults.standard.bool(forKey: Self.temporaryLoginKey) ? .on : .off
        temporaryLogin.toolTip = "启用后不使用或保存登录会话。钥匙串中已有的登录会保留。"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        prepareQRView()
        bindActions()

        let linkRow = horizontal([link, pasteButton])
        credentials = NSStackView(views: [account, password])
        credentials.orientation = .vertical
        approval = horizontal([approveButton, useCodeButton])
        codePrompt = horizontal([code, submitCodeButton])
        let actions = horizontal([forgetButton, closeButton, startButton])
        let feedback = horizontal([spinner, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        for view in [linkRow, mode, temporaryLogin, credentials, feedback, qrBox, approval, codePrompt, actions] {
            stack.addArrangedSubview(view)
        }
        window?.contentView = stack
        hideAuthentication()
    }

    private func horizontal(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.spacing = 8
        return row
    }

    private func bindActions() {
        let actions: [(NSControl, Selector)] = [
            (temporaryLogin, #selector(loginPreferenceChanged)),
            (mode, #selector(modeChanged)), (pasteButton, #selector(pasteLink)),
            (startButton, #selector(startImport)), (closeButton, #selector(closeSheet)),
            (forgetButton, #selector(forgetSession)), (approveButton, #selector(approveOnPhone)),
            (useCodeButton, #selector(useGuardCode)), (submitCodeButton, #selector(submitGuardCode)),
            (code, #selector(submitGuardCode))
        ]
        for (control, action) in actions {
            control.target = self
            control.action = action
        }
        closeButton.keyEquivalent = "\u{1b}"
        startButton.keyEquivalent = "\r"
    }

    private func prepareQRView() {
        qrBox.boxType = .custom
        qrBox.borderType = .noBorder
        qrBox.fillColor = .white
        qrBox.contentViewMargins = NSSize(width: 17, height: 17)
        qrView.imageScaling = .scaleNone
        qrView.setAccessibilityLabel("Steam 登录二维码")
        qrView.translatesAutoresizingMaskIntoConstraints = false
        qrView.widthAnchor.constraint(equalToConstant: 180).isActive = true
        qrView.heightAnchor.constraint(equalToConstant: 180).isActive = true
        qrBox.contentView = qrView
    }

    @objc private func loginPreferenceChanged() {
        UserDefaults.standard.set(temporaryLogin.state == .on, forKey: Self.temporaryLoginKey)
        status.stringValue = temporaryLogin.state == .on ? "将临时登录，跳过已有会话。取消勾选可恢复使用。" : ""
        let keepCredentials = mode.selectedTag() == LoginMode.credentials.rawValue
        reloadSession()
        if keepCredentials {
            mode.selectItem(withTag: LoginMode.credentials.rawValue)
            refresh()
        }
    }

    private func reloadSession() {
        do { saved = temporaryLogin.state == .on ? nil : try importer.keychain.load() }
        catch {
            saved = nil
            status.stringValue = "无法读取已保存的 Steam 登录。可重新登录。"
        }
        mode.removeAllItems()
        if saved != nil { addMode("使用已保存的 Steam 登录", .saved) }
        addMode("Steam 手机 App 扫码", .qr)
        addMode("使用 Steam 账号密码", .credentials)
        mode.selectItem(at: 0)
        refresh()
    }

    private func addMode(_ title: String, _ loginMode: LoginMode) {
        mode.addItem(withTitle: title)
        mode.lastItem?.tag = loginMode.rawValue
    }

    private func refresh() {
        let running = job != nil
        link.isEnabled = !running
        pasteButton.isEnabled = !running
        mode.isEnabled = !running
        temporaryLogin.isEnabled = !running
        startButton.isEnabled = !running
        forgetButton.isHidden = saved == nil
        forgetButton.isEnabled = !running
        credentials.isHidden = running || mode.selectedTag() != LoginMode.credentials.rawValue
        if running { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        startButton.keyEquivalent = running ? "" : "\r"
        stack.layoutSubtreeIfNeeded()
        window?.setContentSize(NSSize(width: 440, height: stack.fittingSize.height))
    }

    @objc private func pasteLink() {
        if let string = NSPasteboard.general.string(forType: .string) { link.stringValue = string }
    }

    @objc private func modeChanged() {
        password.stringValue = ""
        refresh()
    }

    private func loginChoice() -> SteamWorkshopLogin? {
        switch LoginMode(rawValue: mode.selectedTag()) {
        case .saved: return saved.map(SteamWorkshopLogin.saved)
        case .qr: return .qr
        case .credentials:
            let name = account.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = password.stringValue
            guard SteamWorkshopLogin.validAccount(name), !secret.isEmpty,
                  !secret.contains(where: \.isNewline), !secret.contains("\0") else { return nil }
            return .credentials(account: name, password: secret)
        case nil: return nil
        }
    }

    @objc private func startImport() {
        guard job == nil else { return }
        let text = link.stringValue
        guard SteamWorkshopItem.id(from: text) != nil else {
            show(SteamWorkshopError.invalidLink.localizedDescription)
            return
        }
        guard let login = loginChoice() else {
            show("请输入 Steam 账号名和密码。")
            return
        }
        password.stringValue = ""
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performImport(text, login: login)
        }
        show("正在读取创意工坊作品…")
    }

    private func performImport(_ text: String, login: SteamWorkshopLogin) async {
        defer { job = nil; hideAuthentication(); refresh() }
        do {
            let remember = temporaryLogin.state == .off
            let result = try await importer.importVideo(link: text, login: login, remember: remember, progress: onProgress)
            try Task.checkCancellation()
            guard applyVideo(result.video) else {
                show("MP4 已下载，但无法保存循环背景设置。")
                return
            }
            if !remember || result.savedSession {
                dismiss()
            } else {
                closeButton.title = "完成"
                show("已设为循环背景。钥匙串未能保存 Steam 登录，下次需要重新登录。")
            }
        } catch {
            if Task.isCancelled { return }
            if case SteamWorkshopError.sessionExpired = error { reloadSession() }
            show((error as? SteamWorkshopError)?.localizedDescription ?? SteamWorkshopError.downloadFailed.localizedDescription)
        }
    }

    private func onProgress(_ progress: SteamWorkshopProgress) {
        hideAuthentication()
        switch progress {
        case .checking: show("正在读取创意工坊作品…")
        case .signingIn: show("正在连接 Steam…")
        case .qr(let url):
            qrView.image = qrImage(url)
            qrBox.isHidden = false
            show("用 Steam 手机 App 扫码，并确认登录。")
        case .approval:
            approval.isHidden = false
            show("Steam Guard 需要你确认登录。")
        case .code(let email, let retry):
            codePrompt.isHidden = false
            code.stringValue = ""
            show(retry ? "验证码有误，请重新输入。" : (email ? "请输入邮件中的 Steam Guard 验证码。" : "请输入 Steam 手机 App 中的验证码。"))
            window?.makeFirstResponder(code)
        case .downloading: show("已登录，正在从 Steam 下载 MP4…")
        }
    }

    private func hideAuthentication() {
        qrBox.isHidden = true
        approval.isHidden = true
        codePrompt.isHidden = true
        qrView.image = nil
        code.stringValue = ""
    }

    private func qrImage(_ url: URL) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let image = filter.outputImage, image.extent.width > 0 else { return nil }
        let scale = max(1, floor(180 / image.extent.width))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: scaled.extent.size)
    }

    @objc private func approveOnPhone() { respond("approve", status: "请在 Steam 手机 App 确认登录。") }
    @objc private func useGuardCode() { respond("code", status: "正在切换到验证码登录…") }

    @objc private func submitGuardCode() {
        let value = code.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { respond(value, status: "正在验证 Steam Guard 验证码…") }
    }

    private func respond(_ value: String, status message: String) {
        do {
            try importer.downloader.send(value)
            hideAuthentication()
            show(message)
        } catch { show(SteamWorkshopError.loginFailed.localizedDescription) }
    }

    @objc private func forgetSession() {
        do {
            try importer.keychain.clear()
            reloadSession()
            show("已清除本机保存的 Steam 登录。")
        } catch { show(error.localizedDescription) }
    }

    private func show(_ message: String) {
        status.stringValue = message
        refresh()
    }

    @objc func closeSheet() {
        job?.cancel()
        importer.downloader.cancel()
        dismiss()
    }

    private func dismiss() {
        password.stringValue = ""
        hideAuthentication()
        if let window { window.sheetParent?.endSheet(window) }
    }
}
