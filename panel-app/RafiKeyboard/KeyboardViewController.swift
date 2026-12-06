import UIKit

// MARK: - كيبورد «رافي» — وحدة التحكم الرئيسية
//
// FOOTPRINT LAW (absolute, Rafi's order): the keyboard matches the
// stock Apple Arabic keyboard's size and layout exactly —
// 3 letter rows + one function row (globe / 123 / emoji / wide
// spacebar / diacritics / return) under a slim strip that occupies
// the suggestion-bar slot. NO custom height constraint is ever set:
// iOS sizes a custom keyboard to match the system keyboard by
// default, and every feature lives in in-place panel swaps inside
// that same footprint.
// NO NUMBER ROW anywhere (Rafi's explicit personal order) — digits
// live only behind the 123 key, exactly as stock.
// Carbon×Volt skin: carbon #101208, volt #C9F24E, coral #E04A08
// (accent only), cold white #F4F6EE.

enum KBTheme {
    static let carbon = UIColor(red: 0.063, green: 0.071, blue: 0.031, alpha: 1)   // #101208
    static let keyFill = UIColor(red: 0.149, green: 0.161, blue: 0.106, alpha: 1)  // #26291B
    static let funcFill = UIColor(red: 0.106, green: 0.118, blue: 0.067, alpha: 1) // #1B1E11
    static let keyHi = UIColor(red: 0.227, green: 0.243, blue: 0.157, alpha: 1)
    static let volt = UIColor(red: 0.788, green: 0.949, blue: 0.306, alpha: 1)    // #C9F24E
    static let coral = UIColor(red: 0.878, green: 0.290, blue: 0.031, alpha: 1)   // #E04A08
    static let cold = UIColor(red: 0.957, green: 0.965, blue: 0.933, alpha: 1)    // #F4F6EE
    static let muted = UIColor(red: 0.608, green: 0.631, blue: 0.518, alpha: 1)
}

enum KBPanel {
    case letters, numbers, emoji, clipboard, services, editing, diacritics
}

enum KBLanguage {
    case arabic, english
}

final class KeyButton: UIButton {
    var restingColor: UIColor = KBTheme.keyFill {
        didSet { if !isHighlighted { backgroundColor = restingColor } }
    }
    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? KBTheme.keyHi : restingColor }
    }
}

class KeyboardViewController: UIInputViewController {

    // MARK: State

    var currentPanel: KBPanel = .letters
    var language: KBLanguage = .arabic
    var shiftState = 0                    // 0 off, 1 once, 2 lock (English)
    var symbolsPage2 = false              // 123 layer, second page
    var translateMode = false
    var translateBuffer = ""
    var translateTargetIndex = 0
    var undoBuffer: String?
    var clips: [ClipRecord] = []

    let translateLanguages: [(name: String, code: String)] = [
        ("الإنجليزية", "en"), ("الأوردو", "ur"), ("الهندية", "hi"),
        ("الفلبينية", "fil"), ("التركية", "tr"), ("العربية", "ar"),
        ("البنغالية", "bn"), ("الفرنسية", "fr"), ("الإسبانية", "es"),
        ("الألمانية", "de"),
    ]

    // MARK: Views

    let rootStack = UIStackView()
    let normalStrip = UIStackView()
    let translateStrip = UIStackView()
    let panelContainer = UIView()
    let functionRow = UIStackView()
    var statusLabel: UILabel!
    var translatePill: UIButton!
    var translateInputLabel: UILabel!
    var lettersStack: UIStackView!
    var numbersStack: UIStackView!

    // Panel views (built in KeyboardPanels.swift)
    var emojiView: UIView?
    var clipboardView: UIView?
    var servicesView: UIView?
    var editingView: UIView?
    var diacriticsView: UIView?
    var clipTable: UITableView?

    // Backspace machinery
    var deleteTimer: Timer?
    var deleteDidRepeat = false
    var deleteDragCount = 0
    var deleteDragActive = false

    // Trackpad remainders (editing panel)
    var trackpadRemainderX: CGFloat = 0
    var trackpadRemainderY: CGFloat = 0

    // MARK: Layout data — stock Apple Arabic grid, no number row

    let arabicRows: [[String]] = [
        ["ض", "ص", "ث", "ق", "ف", "غ", "ع", "ه", "خ", "ح", "ج", "د"],
        ["ش", "س", "ي", "ب", "ل", "ا", "ت", "ن", "م", "ك", "ط"],
        ["ئ", "ء", "ؤ", "ر", "لا", "ى", "ة", "و", "ز", "ظ"],
    ]
    let englishRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]
    let digitRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", "؛", "(", ")", "$", "&", "@", "\""],
        [".", ",", "؟", "!", "'", "…"],
    ]
    let symbolRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "·"],
    ]
    let diacritics: [String] = ["ً", "ٌ", "ٍ", "َ", "ُ", "ِ", "ّ", "ْ", "ٰ", "ـ"]

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = KBTheme.carbon
        buildRoot()
        buildStrip()
        buildTranslateStrip()
        buildPanels()
        buildFunctionRow()
        showPanel(.letters)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Capture-at-keyboard-open (marker rules live in ClipStore).
        if hasFullAccess {
            ClipStore.captureFromPasteboardIfNeeded()
            clips = ClipStore.allClips()
            clipTable?.reloadData()
        }
    }

    // MARK: Root construction

    private func buildRoot() {
        rootStack.axis = .vertical
        rootStack.spacing = 6
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
        ])
        // Strip slot (suggestion-bar footprint), then the swappable
        // panel area (3 rows), then the function row. Deliberately NO
        // height constraint on the input view itself.
        normalStrip.heightAnchor.constraint(equalToConstant: 36).isActive = true
        translateStrip.heightAnchor.constraint(equalToConstant: 36).isActive = true
        panelContainer.heightAnchor.constraint(equalToConstant: 168).isActive = true
        functionRow.heightAnchor.constraint(equalToConstant: 50).isActive = true
        rootStack.addArrangedSubview(normalStrip)
        rootStack.addArrangedSubview(translateStrip)
        rootStack.addArrangedSubview(panelContainer)
        rootStack.addArrangedSubview(functionRow)
        translateStrip.isHidden = true
    }

    private func buildStrip() {
        normalStrip.axis = .horizontal
        normalStrip.spacing = 6
        normalStrip.alignment = .fill

        let services = stripButton("▦", fontSize: 17) { [weak self] in self?.showPanel(.services) }
        let clip = stripButton("📋", fontSize: 15) { [weak self] in self?.showPanel(.clipboard) }
        let edit = stripButton("✂️", fontSize: 15) { [weak self] in self?.showPanel(.editing) }
        statusLabel = UILabel()
        statusLabel.textColor = KBTheme.muted
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textAlignment = .center
        let lang = stripButton("EN", fontSize: 14) { [weak self] in self?.toggleLanguage() }
        lang.tag = 77   // relabelled on language change
        let hide = stripButton("⌄", fontSize: 18) { [weak self] in self?.dismissKeyboard() }

        for v in [services, clip, edit] { normalStrip.addArrangedSubview(v) }
        normalStrip.addArrangedSubview(statusLabel)
        normalStrip.addArrangedSubview(lang)
        normalStrip.addArrangedSubview(hide)
        for v in [services, clip, edit, lang, hide] {
            v.widthAnchor.constraint(equalToConstant: 40).isActive = true
        }
    }

    private func buildTranslateStrip() {
        translateStrip.axis = .horizontal
        translateStrip.spacing = 8
        translateStrip.alignment = .center

        translatePill = UIButton(type: .system)
        translatePill.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        translatePill.setTitleColor(KBTheme.carbon, for: .normal)
        translatePill.backgroundColor = KBTheme.volt
        translatePill.layer.cornerRadius = 16
        translatePill.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        translatePill.addTarget(self, action: #selector(cycleTranslateLanguage), for: .touchUpInside)

        translateInputLabel = UILabel()
        translateInputLabel.textColor = KBTheme.cold
        translateInputLabel.font = .systemFont(ofSize: 15)
        translateInputLabel.textAlignment = .right
        translateInputLabel.lineBreakMode = .byTruncatingHead

        let close = UIButton(type: .system)
        close.setTitle("✕", for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 16, weight: .bold)
        close.setTitleColor(KBTheme.coral, for: .normal)
        close.widthAnchor.constraint(equalToConstant: 34).isActive = true
        close.addTarget(self, action: #selector(exitTranslateMode), for: .touchUpInside)

        translateStrip.addArrangedSubview(translatePill)
        translateStrip.addArrangedSubview(translateInputLabel)
        translateStrip.addArrangedSubview(close)
        updateTranslateStrip()
    }

    // MARK: Key factories

    func stripButton(_ title: String, fontSize: CGFloat, action: @escaping () -> Void) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .medium)
        b.setTitleColor(KBTheme.cold, for: .normal)
        b.restingColor = KBTheme.funcFill
        b.backgroundColor = KBTheme.funcFill
        b.layer.cornerRadius = 8
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    func letterKey(_ title: String) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 21)
        b.setTitleColor(KBTheme.cold, for: .normal)
        b.restingColor = KBTheme.keyFill
        b.backgroundColor = KBTheme.keyFill
        styleKey(b)
        b.addAction(UIAction { [weak self] _ in self?.insertKey(title) }, for: .touchUpInside)
        return b
    }

    func functionKey(_ title: String, fontSize: CGFloat = 15,
                     textColor: UIColor = KBTheme.volt,
                     action: @escaping () -> Void) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .semibold)
        b.setTitleColor(textColor, for: .normal)
        b.restingColor = KBTheme.funcFill
        b.backgroundColor = KBTheme.funcFill
        styleKey(b)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    func styleKey(_ b: UIButton) {
        b.layer.cornerRadius = 6
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOffset = CGSize(width: 0, height: 1)
        b.layer.shadowRadius = 0
        b.layer.shadowOpacity = 0.3
    }

    func makeBackspaceKey() -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle("⌫", for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 19)
        b.setTitleColor(KBTheme.cold, for: .normal)
        b.restingColor = KBTheme.funcFill
        b.backgroundColor = KBTheme.funcFill
        styleKey(b)
        b.addTarget(self, action: #selector(deleteTouchDown), for: .touchDown)
        b.addTarget(self, action: #selector(deleteTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(deletePan(_:)))
        pan.delegate = self
        b.addGestureRecognizer(pan)
        return b
    }

    // MARK: Letters / numbers panels

    func buildLettersPanel() {
        lettersStack?.removeFromSuperview()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fillEqually
        let rows = language == .arabic ? arabicRows : englishRows
        for (index, row) in rows.enumerated() {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = 5
            rowStack.distribution = .fillEqually
            if index == 2 {
                // Third row: [shift (EN only)] letters … backspace.
                let outer = UIStackView()
                outer.axis = .horizontal
                outer.spacing = 5
                let letters = UIStackView()
                letters.axis = .horizontal
                letters.spacing = 5
                letters.distribution = .fillEqually
                for ch in row {
                    letters.addArrangedSubview(letterKey(displayChar(ch)))
                }
                if language == .english {
                    let shift = functionKey(shiftState == 0 ? "⇧" : "⇪",
                                            fontSize: 18,
                                            textColor: shiftState == 0 ? KBTheme.cold : KBTheme.volt) {
                        [weak self] in self?.tapShift()
                    }
                    shift.widthAnchor.constraint(equalToConstant: 46).isActive = true
                    outer.addArrangedSubview(shift)
                }
                outer.addArrangedSubview(letters)
                let del = makeBackspaceKey()
                del.widthAnchor.constraint(equalToConstant: 46).isActive = true
                outer.addArrangedSubview(del)
                stack.addArrangedSubview(outer)
            } else {
                for ch in row {
                    rowStack.addArrangedSubview(letterKey(displayChar(ch)))
                }
                stack.addArrangedSubview(rowStack)
            }
        }
        lettersStack = stack
        attach(stack, to: panelContainer)
    }

    func buildNumbersPanel() {
        numbersStack?.removeFromSuperview()
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fillEqually
        let rows = symbolsPage2 ? symbolRows : digitRows
        for (index, row) in rows.enumerated() {
            if index == 2 {
                let outer = UIStackView()
                outer.axis = .horizontal
                outer.spacing = 5
                let toggle = functionKey(symbolsPage2 ? "123" : "#+=", fontSize: 14) {
                    [weak self] in
                    guard let self else { return }
                    self.symbolsPage2.toggle()
                    self.buildNumbersPanel()
                }
                toggle.widthAnchor.constraint(equalToConstant: 52).isActive = true
                outer.addArrangedSubview(toggle)
                let letters = UIStackView()
                letters.axis = .horizontal
                letters.spacing = 5
                letters.distribution = .fillEqually
                for ch in row { letters.addArrangedSubview(letterKey(ch)) }
                outer.addArrangedSubview(letters)
                let del = makeBackspaceKey()
                del.widthAnchor.constraint(equalToConstant: 46).isActive = true
                outer.addArrangedSubview(del)
                stack.addArrangedSubview(outer)
            } else {
                let rowStack = UIStackView()
                rowStack.axis = .horizontal
                rowStack.spacing = 5
                rowStack.distribution = .fillEqually
                for ch in row { rowStack.addArrangedSubview(letterKey(ch)) }
                stack.addArrangedSubview(rowStack)
            }
        }
        numbersStack = stack
        attach(stack, to: panelContainer)
    }

    func attach(_ stack: UIStackView, to container: UIView) {
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    // MARK: Function row (always visible, stock shape)

    func buildFunctionRow() {
        functionRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        functionRow.axis = .horizontal
        functionRow.spacing = 5
        functionRow.alignment = .fill

        if needsInputModeSwitchKey {
            let globe = functionKey("🌐", fontSize: 17, textColor: KBTheme.cold) { [weak self] in
                self?.advanceToNextInputMode()
            }
            globe.widthAnchor.constraint(equalToConstant: 42).isActive = true
            functionRow.addArrangedSubview(globe)
        }

        let inNumbers = currentPanel == .numbers
        let layerKey = functionKey(inNumbers ? "ABC" : "123", fontSize: 15) { [weak self] in
            self?.showPanel(inNumbers ? .letters : .numbers)
        }
        layerKey.widthAnchor.constraint(equalToConstant: 52).isActive = true
        functionRow.addArrangedSubview(layerKey)

        let emoji = functionKey("😊", fontSize: 17, textColor: KBTheme.cold) { [weak self] in
            self?.showPanel(self?.currentPanel == .emoji ? .letters : .emoji)
        }
        emoji.widthAnchor.constraint(equalToConstant: 42).isActive = true
        functionRow.addArrangedSubview(emoji)

        let space = functionKey(language == .arabic ? "مسافة" : "space",
                                fontSize: 14, textColor: KBTheme.muted) { [weak self] in
            self?.insertKey(" ")
        }
        space.restingColor = KBTheme.keyFill
        space.backgroundColor = KBTheme.keyFill
        functionRow.addArrangedSubview(space)

        if language == .arabic {
            let diac = functionKey("ـً", fontSize: 16) { [weak self] in
                self?.showPanel(self?.currentPanel == .diacritics ? .letters : .diacritics)
            }
            diac.widthAnchor.constraint(equalToConstant: 42).isActive = true
            functionRow.addArrangedSubview(diac)
        }

        let ret = functionKey("إدخال", fontSize: 14) { [weak self] in
            self?.insertKey("\n")
        }
        ret.widthAnchor.constraint(equalToConstant: 62).isActive = true
        functionRow.addArrangedSubview(ret)
    }

    // MARK: Typing

    func displayChar(_ ch: String) -> String {
        if language == .english, shiftState > 0 {
            return ch.uppercased()
        }
        return ch
    }

    func insertKey(_ raw: String) {
        let text = (language == .english && shiftState > 0 && raw.count == 1 && raw != " ")
            ? raw.uppercased() : raw
        if translateMode {
            if text == "\n" {
                flashStatus("المحرك يشتغل بالمرحلة الجاية")
                return
            }
            translateBuffer += text
            updateTranslateStrip()
            return
        }
        textDocumentProxy.insertText(text)
        if shiftState == 1 {
            shiftState = 0
            buildLettersPanel()
            lettersStack.isHidden = currentPanel != .letters
        }
    }

    func tapShift() {
        // Tap = next letter capital; second tap = caps lock; third = off.
        shiftState = (shiftState + 1) % 3
        buildLettersPanel()
        lettersStack.isHidden = currentPanel != .letters
    }

    func toggleLanguage() {
        language = language == .arabic ? .english : .arabic
        shiftState = 0
        symbolsPage2 = false
        buildLettersPanel()
        buildNumbersPanel()
        buildFunctionRow()
        if let langBtn = normalStrip.arrangedSubviews.first(where: { $0.tag == 77 }) as? UIButton {
            langBtn.setTitle(language == .arabic ? "EN" : "ع", for: .normal)
        }
        showPanel(currentPanel == .numbers ? .numbers : .letters)
    }

    // MARK: Backspace — tap / hold / drag-delete («المسح»)

    @objc func deleteTouchDown() {
        deleteDragCount = 0
        deleteDragActive = false
        deleteDidRepeat = false
        deleteTimer?.invalidate()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) {
            [weak self] _ in
            guard let self else { return }
            self.deleteDidRepeat = true
            self.performDelete()
            self.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.055, repeats: true) {
                [weak self] _ in self?.performDelete()
            }
        }
    }

    @objc func deleteTouchUp() {
        deleteTimer?.invalidate()
        deleteTimer = nil
        if deleteDragActive {
            deleteDragActive = false
            flashStatus("انحذف \(deleteDragCount)")
            deleteDragCount = 0
            return
        }
        // A plain tap (the hold-repeat never started) deletes one char.
        if !deleteDidRepeat { performDelete() }
        deleteDidRepeat = false
    }

    @objc func deletePan(_ gesture: UIPanGestureRecognizer) {
        let dx = gesture.translation(in: gesture.view).x
        switch gesture.state {
        case .began:
            deleteTimer?.invalidate()
            deleteTimer = nil
            deleteDragActive = true
            deleteDragCount = 0
        case .changed:
            // Drag LEFT: selection grows backwards from the cursor,
            // one character per ~16 pt; each crossed character is
            // deleted immediately, so release = selection gone.
            guard dx < 0 else { return }
            let target = Int((-dx) / 16)
            while deleteDragCount < target {
                performDelete()
                deleteDragCount += 1
            }
            if deleteDragCount > 0 {
                statusLabel.text = "مسح: \(deleteDragCount)"
            }
        case .ended, .cancelled:
            if deleteDragActive {
                flashStatus("انحذف \(deleteDragCount)")
            }
            deleteDragActive = false
            deleteDragCount = 0
        default:
            break
        }
    }

    func performDelete() {
        if translateMode {
            if !translateBuffer.isEmpty {
                translateBuffer.removeLast()
                updateTranslateStrip()
            }
            return
        }
        textDocumentProxy.deleteBackward()
    }

    // MARK: Translate shell (Stage A UI; engine is Stage B)

    @objc func cycleTranslateLanguage() {
        translateTargetIndex = (translateTargetIndex + 1) % translateLanguages.count
        UserDefaults(suiteName: ClipStore.appGroupID)?
            .set(translateTargetIndex, forKey: "kb.translateTargetIndex")
        updateTranslateStrip()
    }

    func enterTranslateMode() {
        if let saved = UserDefaults(suiteName: ClipStore.appGroupID)?
            .object(forKey: "kb.translateTargetIndex") as? Int {
            translateTargetIndex = saved % translateLanguages.count
        }
        translateMode = true
        translateBuffer = ""
        normalStrip.isHidden = true
        translateStrip.isHidden = false
        updateTranslateStrip()
        showPanel(.letters)
        flashStatus("ترجمة وأنت تكتب — المحرك بالمرحلة الجاية")
    }

    @objc func exitTranslateMode() {
        translateMode = false
        normalStrip.isHidden = false
        translateStrip.isHidden = true
        // Nothing is lost: the Arabic draft lands in the host field.
        if !translateBuffer.isEmpty {
            textDocumentProxy.insertText(translateBuffer)
            translateBuffer = ""
        }
    }

    func updateTranslateStrip() {
        translatePill?.setTitle("← \(translateLanguages[translateTargetIndex].name)", for: .normal)
        if translateBuffer.isEmpty {
            translateInputLabel.text = "اكتب رسالتك هنا..."
            translateInputLabel.textColor = KBTheme.muted
        } else {
            translateInputLabel.text = translateBuffer
            translateInputLabel.textColor = KBTheme.cold
        }
    }

    // MARK: Status flash

    var statusClearWork: DispatchWorkItem?
    func flashStatus(_ text: String) {
        statusLabel?.text = text
        statusClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.statusLabel?.text = nil }
        statusClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
