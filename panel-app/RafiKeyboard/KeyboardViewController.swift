import UIKit

// MARK: - كيبورد «رافي» — وحدة التحكم الرئيسية (1.4.3)
//
// 1.4.3 REBUILD (Rafi's doctrine: Apple stock 200% first, our
// features on top):
//  • The board (letters / numbers / symbols) is a KeyboardBoardView
//    laid out from Apple's stock iOS 27 metrics — see
//    KeyboardBoard.swift. Same letter ORDER as stock Arabic, exact
//    stock proportions, system-font glyphs.
//  • DARK ALWAYS (Rafi's amendment: «ما اريد ابيض») — the stock dark
//    token set permanently; no appearance switching, ever.
//  • REQUIREMENT #1 — THE BOARD NEVER DIES: the board is built only
//    from compiled-in static data. Storage (ClipStore) is resolved
//    lazily and asynchronously behind `clipStoreReady`; when it is
//    unavailable, ONLY the clipboard panel degrades — typing never
//    depends on it. (Device failure 2026-12-07 17:19: a SideStore
//    reinstall killed the App Group container and the old build let
//    a storage error swallow the whole board.)
//  • FOOTPRINT LAW stands: no custom height constraint on the input
//    view — iOS sizes the extension; features live in in-place panel
//    swaps. NO NUMBER ROW (Rafi's order) — digits behind the 123 key.

class KeyboardViewController: UIInputViewController {

    // MARK: State

    var currentPanel: KBPanel = .letters
    var language: KBLanguage = .arabic
    var shiftState = 0                    // 0 off, 1 one-shot, 2 caps lock (English)
    var lastShiftTapAt: Date?             // double-tap → caps lock
    var shiftFromAutoCaps = false         // state 1 came from auto-capitalisation
    var symbolsPage2 = false              // 123 layer, second page
    var translateMode = false
    var translateBuffer = ""
    var translateTargetIndex = 0
    var undoBuffer: String? { didSet { refreshUndoChip() } }
    /// True when `undoBuffer` came from a drag-erase: its undo is a
    /// plain insert at the cursor, NOT undoDelete()'s erase-field
    /// replay (that one is only correct for cut-all / delete-all).
    var undoFromDrag = false
    /// documentContextBeforeInput snapshot taken when a drag-erase
    /// begins, so the erased suffix can be recovered for the strip's
    /// «تراجع» chip exactly as iKey22 offers it after a drag-delete.
    var dragSnapshot: String?
    var clips: [ClipRecord] = []

    // Storage capability (Requirement #1): resolved lazily + async;
    // the board never waits on it and never reads it to render.
    var clipStoreReady = false
    var clipStoreResolving = false

    // Bottom-row field variants (stock behaviour): the function row
    // adapts to the host field's keyboardType / returnKeyType.
    var lastKeyboardType: UIKeyboardType = .default
    var lastReturnKeyType: UIReturnKeyType = .default
    var spaceKey: KeyButton?
    var spaceTrackpadActive = false

    // Key callout + long-press alternates (stock behaviours).
    var calloutView: UIView?
    var calloutLabel: UILabel?
    var altBar: UIView?
    var altButtons: [UIButton] = []
    var altVariants: [String] = []
    var altSelected = 0

    let impactGenerator = UIImpactFeedbackGenerator(style: .light)

    // Smart paste chip (اللصق الذكي) — strip overlay state.
    var pasteChip: UIButton!
    var pasteChipAvailable = false
    var pasteChipKnown = false
    var lastPasteChangeCount = -1

    let translateLanguages: [(name: String, code: String)] = [
        ("الإنجليزي", "en"), ("الأوردو", "ur"), ("الهندية", "hi"),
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
    var undoChip: UIButton!
    var translatePill: UIButton!
    var translateInputLabel: UILabel!
    var lettersBoard: KeyboardBoardView!
    var numbersBoard: KeyboardBoardView!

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

    // Trackpad remainders (spacebar trackpad + editing panel)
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

    /// Long-press alternates — the stock sets. Arabic (per spec):
    /// ا→آ أ إ ٱ, ي→ى ئ, ه→ة, و→ؤ. Latin: the standard accent sets.
    let arabicVariants: [String: [String]] = [
        "ا": ["آ", "أ", "إ", "ٱ"],
        "ي": ["ى", "ئ"],
        "ه": ["ة"],
        "و": ["ؤ"],
    ]
    let englishVariants: [String: [String]] = [
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę"],
        "y": ["ÿ", "ý"],
        "u": ["ù", "ú", "û", "ü", "ū"],
        "i": ["ì", "í", "î", "ï", "ī", "ı"],
        "o": ["ò", "ó", "ô", "ö", "õ", "ō", "ø"],
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "s": ["ś", "š", "ş", "ß"],
        "l": ["ł"],
        "z": ["ź", "ż", "ž"],
        "c": ["ć", "č", "ç"],
        "n": ["ñ", "ń", "ň"],
        "r": ["\u{0155}", "ř"],
        "d": ["ď"],
        "t": ["ť"],
        "g": ["ğ"],
    ]

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        // DARK ALWAYS: pin the extension to the dark appearance so
        // system-rendered surfaces (menus, the clip table) match the
        // permanently dark board. All colours are the stock dark
        // tokens; nothing follows the host appearance.
        view.overrideUserInterfaceStyle = .dark
        view.backgroundColor = KBTheme.board
        buildRoot()
        buildStrip()
        buildTranslateStrip()
        buildPanels()
        buildFunctionRow()
        showPanel(.letters)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Storage resolves OFF the render path (Requirement #1): the
        // board is already up; when the capability lands, only the
        // clipboard panel's contents change.
        resolveClipStore()
        refreshFieldVariants()
        refreshSmartPasteChip()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // Gated on the pasteboard's changeCount inside — while the
        // pasteboard sits still this costs one integer comparison.
        refreshSmartPasteChip()
        evaluateAutoCaps()
        refreshFieldVariants()
    }

    // MARK: Storage capability (lazy, async, board-independent)

    /// Resolves whether ClipStore can actually read/write right now
    /// (any tier: App Group → sandbox → memory) and, when it can,
    /// runs the capture-at-open and loads the clip list. Safe to call
    /// repeatedly; a no-op while a resolution is in flight.
    func resolveClipStore() {
        guard !clipStoreResolving else { return }
        clipStoreResolving = true
        let access = hasFullAccess
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let usable = access && ClipStore.isUsable
            if usable {
                ClipStore.captureFromPasteboardIfNeeded()
            }
            let list = usable ? ClipStore.allClips() : []
            DispatchQueue.main.async {
                guard let self else { return }
                self.clipStoreResolving = false
                self.clipStoreReady = usable
                self.clips = list
                if self.currentPanel == .clipboard {
                    self.clipTable?.reloadData()
                    self.refreshClipboardMessage()
                }
            }
        }
    }

    // MARK: Root construction

    private func buildRoot() {
        rootStack.axis = .vertical
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // Strip slot (suggestion-bar footprint), then the swappable
        // panel area (the board: 3 rows at stock metrics), then the
        // function row. Deliberately NO height constraint on the
        // input view itself — iOS sizes the extension.
        normalStrip.heightAnchor.constraint(equalToConstant: 36).isActive = true
        translateStrip.heightAnchor.constraint(equalToConstant: 36).isActive = true
        panelContainer.heightAnchor.constraint(equalToConstant: KBLayout.boardHeight).isActive = true
        functionRow.heightAnchor.constraint(equalToConstant: KBLayout.rowHeight).isActive = true
        for strip in [normalStrip, translateStrip, functionRow] {
            strip.isLayoutMarginsRelativeArrangement = true
            strip.layoutMargins = UIEdgeInsets(top: 0, left: KBLayout.sideInset,
                                               bottom: 0, right: KBLayout.sideInset)
        }
        rootStack.addArrangedSubview(normalStrip)
        rootStack.addArrangedSubview(translateStrip)
        rootStack.addArrangedSubview(panelContainer)
        rootStack.addArrangedSubview(functionRow)
        translateStrip.isHidden = true
    }

    private func buildStrip() {
        // Suggestion strip at stock metrics: plain-text slots (18pt)
        // separated by 1×24 dividers, the «تراجع» undo chip when the
        // undo buffer holds something, and the blue services button
        // at the strip's right end (our feature layer, kept). The
        // centre slot is the status line — flashes and the drag-erase
        // counter. (No prediction engine yet — staged, not faked.)
        normalStrip.axis = .horizontal
        normalStrip.spacing = 6
        normalStrip.alignment = .center

        func suggestionSlot() -> UILabel {
            let l = UILabel()
            l.textColor = KBTheme.ink
            l.font = .systemFont(ofSize: 18)
            l.textAlignment = .center
            return l
        }
        func divider() -> UIView {
            let v = UIView()
            v.backgroundColor = KBTheme.divider
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return v
        }

        let slotA = suggestionSlot()
        statusLabel = suggestionSlot()
        statusLabel.font = .systemFont(ofSize: 15)
        let slotB = suggestionSlot()

        undoChip = UIButton(type: .system)
        undoChip.setTitle("تراجع ↩", for: .normal)
        undoChip.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        undoChip.setTitleColor(KBTheme.ink, for: .normal)
        undoChip.isHidden = true
        undoChip.addTarget(self, action: #selector(undoChipTapped), for: .touchUpInside)

        let services = KeyButton(type: .system)
        services.setImage(UIImage(systemName: "square.grid.2x2.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 16)),
                          for: .normal)
        services.tintColor = .white
        services.restingColor = KBTheme.blue
        services.backgroundColor = KBTheme.blue
        services.highlightColor = KBTheme.blueHi
        services.layer.cornerRadius = 10
        services.widthAnchor.constraint(equalToConstant: 38).isActive = true
        services.heightAnchor.constraint(equalToConstant: 34).isActive = true
        services.addAction(UIAction { [weak self] _ in self?.showPanel(.services) },
                           for: .touchUpInside)

        normalStrip.addArrangedSubview(slotA)
        normalStrip.addArrangedSubview(divider())
        normalStrip.addArrangedSubview(statusLabel)
        normalStrip.addArrangedSubview(divider())
        normalStrip.addArrangedSubview(slotB)
        normalStrip.addArrangedSubview(undoChip)
        normalStrip.addArrangedSubview(services)
        slotA.widthAnchor.constraint(equalTo: statusLabel.widthAnchor).isActive = true
        slotB.widthAnchor.constraint(equalTo: statusLabel.widthAnchor).isActive = true

        // Smart-paste chip («اللصق الذكي»): floats over the centre
        // slot. Deliberately NOT an arranged subview — showing or
        // hiding it never moves a single arranged view, so the strip
        // layout never thrashes. The status label keeps priority:
        // any flash, and the drag-erase counter, cover the chip.
        let chip = UIButton(type: .system)
        var chipConfig = UIButton.Configuration.plain()
        chipConfig.imagePadding = 5
        chipConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10,
                                                           bottom: 4, trailing: 10)
        chipConfig.titleTextAttributesTransformer =
            UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = .systemFont(ofSize: 14, weight: .medium)
                out.foregroundColor = KBTheme.ink
                return out
            }
        chip.configuration = chipConfig
        chip.tintColor = KBTheme.ink
        chip.backgroundColor = KBTheme.keySolid
        chip.layer.cornerRadius = 10
        chip.isHidden = true
        chip.addTarget(self, action: #selector(smartPasteTapped), for: .touchUpInside)
        chip.translatesAutoresizingMaskIntoConstraints = false
        normalStrip.addSubview(chip)
        NSLayoutConstraint.activate([
            chip.centerXAnchor.constraint(equalTo: statusLabel.centerXAnchor),
            chip.centerYAnchor.constraint(equalTo: normalStrip.centerYAnchor),
            chip.heightAnchor.constraint(equalToConstant: 30),
        ])
        pasteChip = chip
    }

    /// The strip's «تراجع» chip mirrors the undo buffer.
    func refreshUndoChip() {
        undoChip?.isHidden = (undoBuffer ?? "").isEmpty
    }

    @objc func undoChipTapped() {
        guard let buffer = undoBuffer, !buffer.isEmpty else { return }
        if undoFromDrag {
            // Drag-erase undo: the cursor still sits where the drag
            // deleted, so a plain insert restores the text in place.
            textDocumentProxy.insertText(buffer)
            undoBuffer = nil
            undoFromDrag = false
            flashStatus("رجع النص ✅")
        } else {
            undoDelete()
        }
    }

    private func buildTranslateStrip() {
        translateStrip.axis = .horizontal
        translateStrip.spacing = 8
        translateStrip.alignment = .center

        // Translate strip: chips on the dark board — language pill
        // «← الإنجليزي ⌄», the draft line, and a ✕ chip at the end.
        translatePill = UIButton(type: .system)
        translatePill.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        translatePill.setTitleColor(KBTheme.ink, for: .normal)
        translatePill.backgroundColor = KBTheme.keyFill
        translatePill.layer.cornerRadius = 10
        translatePill.contentEdgeInsets = UIEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        translatePill.addTarget(self, action: #selector(cycleTranslateLanguage), for: .touchUpInside)

        translateInputLabel = UILabel()
        translateInputLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        translateInputLabel.textColor = KBTheme.ink
        translateInputLabel.font = .systemFont(ofSize: 15)
        translateInputLabel.textAlignment = .right
        translateInputLabel.lineBreakMode = .byTruncatingHead

        let close = UIButton(type: .system)
        close.setTitle("✕", for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        close.setTitleColor(KBTheme.ink, for: .normal)
        close.backgroundColor = KBTheme.keyFill
        close.layer.cornerRadius = 10
        close.widthAnchor.constraint(equalToConstant: 36).isActive = true
        close.heightAnchor.constraint(equalToConstant: 30).isActive = true
        close.addTarget(self, action: #selector(exitTranslateMode), for: .touchUpInside)

        translateStrip.addArrangedSubview(translateInputLabel)
        translateStrip.addArrangedSubview(translatePill)
        translateStrip.addArrangedSubview(close)
        updateTranslateStrip()
    }

    // MARK: Key factories (panels: diacritics row + shared chrome)

    func letterKey(_ title: String) -> KeyButton {
        let b = KeyButton(type: .system)
        b.kbValue = title
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 25)
        b.setTitleColor(KBTheme.ink, for: .normal)
        b.restingColor = KBTheme.keyFill
        b.backgroundColor = KBTheme.keyFill
        styleKey(b)
        b.addTarget(self, action: #selector(panelKeyDown(_:)), for: .touchDown)
        b.addTarget(self, action: #selector(panelKeyUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        b.addAction(UIAction { [weak self] _ in self?.insertKey(title) }, for: .touchUpInside)
        return b
    }

    func functionKey(_ title: String, fontSize: CGFloat = 15,
                     textColor: UIColor = KBTheme.ink,
                     fill: UIColor = KBTheme.funcFill,
                     action: @escaping () -> Void) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .medium)
        b.setTitleColor(textColor, for: .normal)
        b.restingColor = fill
        b.backgroundColor = fill
        styleKey(b)
        b.addTarget(self, action: #selector(feedbackOnly), for: .touchDown)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    @objc func feedbackOnly() { keyFeedback() }

    @objc func panelKeyDown(_ sender: KeyButton) {
        keyFeedback()
        showCallout(for: sender)
    }

    @objc func panelKeyUp() { hideCallout() }

    /// Stock key chrome (8.5pt radius + cheap shadow) — see KeyButton.
    func styleKey(_ b: KeyButton) {
        b.applyKeyChrome()
    }

    // MARK: Feedback — stock click + light haptic on key-DOWN

    func keyFeedback() {
        UIDevice.current.playInputClick()
        impactGenerator.impactOccurred()
    }

    // MARK: Boards (letters / numbers) — static data only

    func buildLettersPanel() {
        lettersBoard?.removeFromSuperview()
        let board = KeyboardBoardView()
        if language == .arabic {
            var specs: [[KBKeySpec]] = arabicRows.enumerated().map { (index, row) in
                row.map { KBKeySpec(title: $0, variants: arabicVariants[$0] ?? []) }
            }
            // Row 3: letters + the wide dark backspace (48 class).
            specs[2].append(KBKeySpec(title: "", kind: .backspace, fixedWidth: 48))
            board.configure(rows: specs, rowExtraSide: [0, 0, 0])
        } else {
            var specs: [[KBKeySpec]] = englishRows.enumerated().map { (_, row) in
                row.map { KBKeySpec(title: $0, variants: englishVariants[$0] ?? []) }
            }
            // Row 3: shift (48) + letters + backspace (48); row 2 is
            // inset by half a key on each side (stock: +20 side pad).
            specs[2].insert(KBKeySpec(title: "", kind: .shift, fixedWidth: 48), at: 0)
            specs[2].append(KBKeySpec(title: "", kind: .backspace, fixedWidth: 48))
            board.configure(rows: specs, rowExtraSide: [0, 20, 0])
        }
        wireBoard(board)
        attachBoard(board)
        board.isHidden = currentPanel != .letters
        lettersBoard = board
    }

    func buildNumbersPanel() {
        numbersBoard?.removeFromSuperview()
        let board = KeyboardBoardView()
        let rows = symbolsPage2 ? symbolRows : digitRows
        var specs: [[KBKeySpec]] = rows.enumerated().map { (index, row) in
            row.map { ch -> KBKeySpec in
                // Stock glyph classes: digits 25, punctuation 27.
                let isDigit = ch.count == 1 && ch.first?.isNumber == true
                return KBKeySpec(title: ch, fontSize: isDigit ? 25 : 27)
            }
        }
        // Row 3: the #+= / 123 side toggle (48 class) + backspace (48).
        specs[2].insert(KBKeySpec(title: symbolsPage2 ? "123" : "#+=",
                                  kind: symbolsPage2 ? .numbersToggle : .symbolsToggle,
                                  fixedWidth: 48, fontSize: 14), at: 0)
        specs[2].append(KBKeySpec(title: "", kind: .backspace, fixedWidth: 48))
        board.configure(rows: specs, rowExtraSide: [0, 0, 0])
        wireBoard(board)
        attachBoard(board)
        board.isHidden = currentPanel != .numbers
        numbersBoard = board
    }

    /// Connects a freshly built board to the controller: inserts,
    /// feedback + callout hooks, shift, page toggles, the backspace
    /// hold/drag machinery, and long-press alternates on every char
    /// key that carries variants.
    private func wireBoard(_ board: KeyboardBoardView) {
        board.onInsert = { [weak self] raw in self?.insertKey(raw) }
        board.onKeyDown = { [weak self] key in
            guard let self else { return }
            self.keyFeedback()
            self.showCallout(for: key)
        }
        board.onKeyUp = { [weak self] _ in self?.hideCallout() }
        board.onShift = { [weak self] in self?.tapShift() }
        board.onSymbolsToggle = { [weak self] in
            guard let self else { return }
            self.symbolsPage2 = true
            self.buildNumbersPanel()
        }
        board.onNumbersToggle = { [weak self] in
            guard let self else { return }
            self.symbolsPage2 = false
            self.buildNumbersPanel()
        }
        if let del = board.backspaceButton {
            del.addTarget(self, action: #selector(deleteTouchDown), for: .touchDown)
            del.addTarget(self, action: #selector(deleteTouchUp),
                          for: [.touchUpInside, .touchUpOutside, .touchCancel])
            let pan = UIPanGestureRecognizer(target: self, action: #selector(deletePan(_:)))
            pan.delegate = self
            del.addGestureRecognizer(pan)
        }
        for button in board.charButtons() where !button.kbVariants.isEmpty {
            let lp = UILongPressGestureRecognizer(target: self,
                                                  action: #selector(handleAlternates(_:)))
            lp.minimumPressDuration = 0.35
            lp.delegate = self
            button.addGestureRecognizer(lp)
        }
    }

    private func attachBoard(_ board: KeyboardBoardView) {
        board.translatesAutoresizingMaskIntoConstraints = false
        panelContainer.addSubview(board)
        NSLayoutConstraint.activate([
            board.topAnchor.constraint(equalTo: panelContainer.topAnchor),
            board.bottomAnchor.constraint(equalTo: panelContainer.bottomAnchor),
            board.leadingAnchor.constraint(equalTo: panelContainer.leadingAnchor),
            board.trailingAnchor.constraint(equalTo: panelContainer.trailingAnchor),
        ])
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

    // MARK: Function row (always visible, stock shape + field variants)

    func buildFunctionRow() {
        functionRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        functionRow.axis = .horizontal
        functionRow.spacing = KBLayout.gap
        functionRow.alignment = .fill

        // Fixed widths are spec'd at the 402 canvas; scale to the
        // device width (428 on the 12 Pro Max). Space takes the rest.
        let canvas = UIScreen.main.bounds.width
        let scale = canvas / 402
        func w(_ base: CGFloat) -> CGFloat { (base * scale).rounded() }

        if needsInputModeSwitchKey {
            let globe = KeyButton(type: .system)
            globe.setImage(UIImage(systemName: "globe",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)),
                           for: .normal)
            globe.tintColor = KBTheme.ink
            globe.restingColor = KBTheme.funcFill
            globe.backgroundColor = KBTheme.funcFill
            styleKey(globe)
            globe.addTarget(self, action: #selector(feedbackOnly), for: .touchDown)
            globe.addAction(UIAction { [weak self] _ in self?.advanceToNextInputMode() },
                            for: .touchUpInside)
            globe.widthAnchor.constraint(equalToConstant: w(48)).isActive = true
            functionRow.addArrangedSubview(globe)
        }

        let inNumbers = currentPanel == .numbers
        let layerKey = functionKey(inNumbers ? "ABC" : "123", fontSize: 18) { [weak self] in
            self?.showPanel(inNumbers ? .letters : .numbers)
        }
        layerKey.widthAnchor.constraint(equalToConstant: w(56)).isActive = true
        functionRow.addArrangedSubview(layerKey)

        // Combined emoji / language key (our feature layer): smiley
        // glyph with the target-language caption («EN») tucked under
        // it, inside one key. The smiley opens the emoji panel; the
        // caption switches the AR ⇄ EN layout.
        let emojiKey = UIView()
        emojiKey.backgroundColor = KBTheme.funcFill
        emojiKey.layer.cornerRadius = KBLayout.keyRadius
        emojiKey.layer.shadowColor = UIColor.black.cgColor
        emojiKey.layer.shadowOffset = CGSize(width: 0, height: 1)
        emojiKey.layer.shadowRadius = 1.5
        emojiKey.layer.shadowOpacity = 0.35
        let face = UIButton(type: .system)
        face.setImage(UIImage(systemName: "face.smiling",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 21)),
                      for: .normal)
        face.tintColor = KBTheme.ink
        face.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.showPanel(self.currentPanel == .emoji ? .letters : .emoji)
        }, for: .touchUpInside)
        let caption = UIButton(type: .system)
        caption.setTitle(language == .arabic ? "EN" : "ع", for: .normal)
        caption.titleLabel?.font = .systemFont(ofSize: 9, weight: .medium)
        caption.setTitleColor(KBTheme.ink, for: .normal)
        caption.addAction(UIAction { [weak self] _ in self?.toggleLanguage() },
                          for: .touchUpInside)
        for v in [face, caption] {
            v.translatesAutoresizingMaskIntoConstraints = false
            emojiKey.addSubview(v)
        }
        NSLayoutConstraint.activate([
            face.topAnchor.constraint(equalTo: emojiKey.topAnchor, constant: 2),
            face.leadingAnchor.constraint(equalTo: emojiKey.leadingAnchor),
            face.trailingAnchor.constraint(equalTo: emojiKey.trailingAnchor),
            face.bottomAnchor.constraint(equalTo: caption.topAnchor),
            caption.leadingAnchor.constraint(equalTo: emojiKey.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: emojiKey.trailingAnchor),
            caption.bottomAnchor.constraint(equalTo: emojiKey.bottomAnchor, constant: -1),
            caption.heightAnchor.constraint(equalToConstant: 14),
        ])
        emojiKey.widthAnchor.constraint(equalToConstant: w(48)).isActive = true
        functionRow.addArrangedSubview(emojiKey)

        // Field-variant keys (stock behaviour): email fields gain @
        // and . flanking the spacebar; URL / web-search fields gain
        // . and /.
        if lastKeyboardType == .emailAddress {
            let at = functionKey("@", fontSize: 18) { [weak self] in self?.insertKey("@") }
            at.widthAnchor.constraint(equalToConstant: w(44)).isActive = true
            functionRow.addArrangedSubview(at)
        } else if lastKeyboardType == .URL || lastKeyboardType == .webSearch {
            let dot = functionKey(".", fontSize: 18) { [weak self] in self?.insertKey(".") }
            dot.widthAnchor.constraint(equalToConstant: w(44)).isActive = true
            functionRow.addArrangedSubview(dot)
        }

        // Spacebar: plain, like stock (no word, no layout hint).
        // Hold + drag = the stock trackpad (cursor movement).
        let space = functionKey("", fontSize: 14) { [weak self] in
            self?.insertKey(" ")
        }
        space.restingColor = KBTheme.keyFill
        space.backgroundColor = KBTheme.keyFill
        let spaceTrack = UILongPressGestureRecognizer(target: self,
                                                      action: #selector(spaceTrackpad(_:)))
        spaceTrack.minimumPressDuration = 0.25
        spaceTrack.delegate = self
        space.addGestureRecognizer(spaceTrack)
        // The long-press only ACTIVATES trackpad mode; the drag
        // translation lives on this pan recognizer (a long-press
        // recognizer has no translation API). The two recognize
        // simultaneously (the delegate returns true), and the pan's
        // deltas are consumed only while trackpad mode is active.
        let spacePan = UIPanGestureRecognizer(target: self,
                                              action: #selector(spaceTrackpadPan(_:)))
        spacePan.delegate = self
        space.addGestureRecognizer(spacePan)
        spaceKey = space
        functionRow.addArrangedSubview(space)

        if lastKeyboardType == .emailAddress {
            let dot = functionKey(".", fontSize: 18) { [weak self] in self?.insertKey(".") }
            dot.widthAnchor.constraint(equalToConstant: w(44)).isActive = true
            functionRow.addArrangedSubview(dot)
        } else if lastKeyboardType == .URL || lastKeyboardType == .webSearch {
            let slash = functionKey("/", fontSize: 18) { [weak self] in self?.insertKey("/") }
            slash.widthAnchor.constraint(equalToConstant: w(44)).isActive = true
            functionRow.addArrangedSubview(slash)
        }

        if language == .arabic {
            // Fathatan over a dotted circle — the diacritics key.
            let diac = functionKey("\u{25CC}\u{064B}", fontSize: 16) { [weak self] in
                self?.showPanel(self?.currentPanel == .diacritics ? .letters : .diacritics)
            }
            diac.widthAnchor.constraint(equalToConstant: w(48)).isActive = true
            functionRow.addArrangedSubview(diac)
        }

        // Return key: label + prominence follow the field's
        // returnKeyType (stock behaviour); the plain state is the
        // return glyph on a function fill.
        let (returnLabel, prominent) = returnKeyPresentation()
        let ret = KeyButton(type: .system)
        if let returnLabel {
            ret.setTitle(returnLabel, for: .normal)
            ret.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
            ret.setTitleColor(.white, for: .normal)
        } else {
            ret.setImage(UIImage(systemName: "return",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 19)),
                         for: .normal)
            ret.tintColor = KBTheme.ink
        }
        let retFill = prominent ? KBTheme.blue : KBTheme.funcFill
        ret.restingColor = retFill
        ret.backgroundColor = retFill
        ret.highlightColor = prominent ? KBTheme.blueHi : KBTheme.keyHi
        styleKey(ret)
        ret.addTarget(self, action: #selector(feedbackOnly), for: .touchDown)
        ret.addAction(UIAction { [weak self] _ in self?.insertKey("\n") }, for: .touchUpInside)
        ret.widthAnchor.constraint(equalToConstant: w(76)).isActive = true
        functionRow.addArrangedSubview(ret)
    }

    /// (label, isProminent) for the current returnKeyType — Arabic
    /// action words, exactly as the stock Arabic keyboard shows them.
    func returnKeyPresentation() -> (String?, Bool) {
        switch lastReturnKeyType {
        case .send: return ("إرسال", true)
        case .search: return ("بحث", true)
        case .go: return ("ذهاب", true)
        case .join: return ("انضمام", true)
        case .done: return ("تم", false)
        case .next: return ("التالي", false)
        case .continue: return ("متابعة", false)
        default: return (nil, false)
        }
    }

    /// Rebuilds the function row when the host field's keyboardType
    /// or returnKeyType changes (checked on appear + every text
    /// change; a rebuild happens only on an actual change).
    func refreshFieldVariants() {
        let kt = textDocumentProxy.keyboardType ?? .default
        let rt = textDocumentProxy.returnKeyType ?? .default
        guard kt != lastKeyboardType || rt != lastReturnKeyType else { return }
        lastKeyboardType = kt
        lastReturnKeyType = rt
        buildFunctionRow()
    }

    // MARK: Spacebar trackpad (stock: hold the spacebar, drag = cursor)
    //
    // Two recognizers, two jobs. The long-press ACTIVATES trackpad
    // mode at 0.25s — its recognition cancels the spacebar's pending
    // touch, so a trackpad hold never inserts a space — and the pan
    // supplies the drag translation (UILongPressGestureRecognizer
    // has no translation/setTranslation; calling them on it is what
    // broke the 1.4.3 archive). Pan deltas are zeroed on every
    // change whether or not the mode is active, so nothing jumps
    // when the mode engages mid-drag; they move the cursor only
    // while the mode is active.

    @objc func spaceTrackpad(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            spaceTrackpadActive = true
            trackpadRemainderX = 0
            trackpadRemainderY = 0
            hideCallout()
            impactGenerator.impactOccurred()
        case .ended, .cancelled, .failed:
            spaceTrackpadActive = false
        default:
            break
        }
    }

    @objc func spaceTrackpadPan(_ gesture: UIPanGestureRecognizer) {
        guard let space = spaceKey else { return }
        switch gesture.state {
        case .changed:
            let t = gesture.translation(in: space)
            gesture.setTranslation(.zero, in: space)
            guard spaceTrackpadActive else { return }
            trackpadRemainderX += t.x
            trackpadRemainderY += t.y
            // Horizontal steps move by characters; vertical steps by
            // ~a line (15 chars — the proxy exposes no line geometry).
            while trackpadRemainderX >= 12 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
                trackpadRemainderX -= 12
            }
            while trackpadRemainderX <= -12 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
                trackpadRemainderX += 12
            }
            while trackpadRemainderY >= 28 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: 15)
                trackpadRemainderY -= 28
            }
            while trackpadRemainderY <= -28 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -15)
                trackpadRemainderY += 28
            }
        case .ended, .cancelled, .failed:
            spaceTrackpadActive = false
        default:
            break
        }
    }

    // MARK: Typing

    /// The case transform: English letters uppercase while shift is
    /// on (one-shot or lock); everything else passes through.
    func transformed(_ raw: String) -> String {
        if language == .english, shiftState > 0, raw.count == 1, raw != " " {
            return raw.uppercased()
        }
        return raw
    }

    func insertKey(_ raw: String) {
        if translateMode {
            if raw == "\n" {
                flashStatus("المحرك يشتغل بالمرحلة الجاية")
                return
            }
            // Double-space → ". " applies to the draft buffer too.
            if raw == " ", translateBuffer.hasSuffix(" ") {
                let head = translateBuffer.dropLast()
                if let last = head.last, last.isLetter || last.isNumber {
                    translateBuffer = String(head) + ". "
                    updateTranslateStrip()
                    return
                }
            }
            translateBuffer += transformed(raw)
            updateTranslateStrip()
            consumeOneShotShift(raw)
            return
        }
        // Double-space → ". " (stock): a second space right after
        // "<word> " replaces that space with ". ".
        if raw == " ", applyDoubleSpaceRule() { return }
        textDocumentProxy.insertText(transformed(raw))
        consumeOneShotShift(raw)
    }

    /// One-shot shift is consumed by the first letter typed with it;
    /// caps lock (state 2) is never consumed.
    private func consumeOneShotShift(_ raw: String) {
        guard shiftState == 1, raw.count == 1, raw.first?.isLetter == true else { return }
        shiftState = 0
        shiftFromAutoCaps = false
        lettersBoard?.applyShiftState(0, uppercase: false)
    }

    private func applyDoubleSpaceRule() -> Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(" ") else { return false }
        let head = before.dropLast()
        guard let last = head.last, last.isLetter || last.isNumber else { return false }
        textDocumentProxy.deleteBackward()
        textDocumentProxy.insertText(". ")
        return true
    }

    // MARK: Shift state machine (stock)

    /// Tap = one-shot caps; a second tap within 0.35s = caps lock;
    /// a tap on lock = off.
    func tapShift() {
        let now = Date()
        if shiftState == 2 {
            shiftState = 0
        } else if shiftState == 1, let last = lastShiftTapAt,
                  now.timeIntervalSince(last) < 0.35 {
            shiftState = 2
        } else {
            shiftState = 1
        }
        lastShiftTapAt = now
        shiftFromAutoCaps = false
        lettersBoard?.applyShiftState(shiftState, uppercase: shiftState > 0)
    }

    /// Auto-capitalisation (stock): at a sentence start — empty
    /// field, after a newline, or after ". "/"! "/"؟ " — the next
    /// letter is capital. An auto-caps one-shot that the context no
    /// longer justifies is quietly withdrawn; a manual one is not.
    func evaluateAutoCaps() {
        guard language == .english, shiftState != 2 else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let shouldCap = before.isEmpty
            || before.hasSuffix("\n")
            || before.range(of: "[.!?؟][ ]+$", options: .regularExpression) != nil
        if shouldCap, shiftState == 0 {
            shiftState = 1
            shiftFromAutoCaps = true
            lettersBoard?.applyShiftState(1, uppercase: true)
        } else if !shouldCap, shiftState == 1, shiftFromAutoCaps {
            shiftState = 0
            shiftFromAutoCaps = false
            lettersBoard?.applyShiftState(0, uppercase: false)
        }
    }

    func toggleLanguage() {
        language = language == .arabic ? .english : .arabic
        shiftState = 0
        shiftFromAutoCaps = false
        symbolsPage2 = false
        buildLettersPanel()
        buildNumbersPanel()
        buildFunctionRow()   // rebuilds the emoji key's language caption too
        showPanel(currentPanel == .numbers ? .numbers : .letters)
    }

    // MARK: Key callout (stock: the magnified glyph bubble)

    func showCallout(for key: KeyButton) {
        let glyph = key.title(for: .normal) ?? ""
        guard !glyph.isEmpty, glyph.count <= 2 else { return }
        if calloutView == nil {
            let v = UIView()
            v.backgroundColor = KBTheme.keySolid
            v.layer.cornerRadius = 10
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOffset = CGSize(width: 0, height: 2)
            v.layer.shadowRadius = 6
            v.layer.shadowOpacity = 0.4
            let l = UILabel()
            l.textColor = .white
            l.font = .systemFont(ofSize: 34)
            l.textAlignment = .center
            v.addSubview(l)
            calloutView = v
            calloutLabel = l
        }
        guard let v = calloutView, let l = calloutLabel else { return }
        if v.superview == nil { view.addSubview(v) }
        l.text = glyph
        let kf = key.convert(key.bounds, to: view)
        let w = max(kf.width + 6, 44)
        let h: CGFloat = 88
        var x = kf.midX - w / 2
        x = min(max(x, 2), max(view.bounds.width - w - 2, 2))
        v.frame = CGRect(x: x, y: kf.maxY - h, width: w, height: h)
        l.frame = CGRect(x: 0, y: 2, width: w, height: 52)
        view.bringSubviewToFront(v)
    }

    func hideCallout() {
        calloutView?.removeFromSuperview()
    }

    // MARK: Long-press alternates (stock variant strip)

    @objc func handleAlternates(_ gesture: UILongPressGestureRecognizer) {
        guard let key = gesture.view as? KeyButton, !key.kbVariants.isEmpty else { return }
        switch gesture.state {
        case .began:
            hideCallout()
            openAltBar(for: key)
            updateAltSelection(at: gesture.location(in: view))
        case .changed:
            updateAltSelection(at: gesture.location(in: view))
        case .ended:
            if altVariants.indices.contains(altSelected) {
                insertKey(altVariants[altSelected])
            }
            closeAltBar()
        case .cancelled, .failed:
            closeAltBar()
        default:
            break
        }
    }

    private func openAltBar(for key: KeyButton) {
        closeAltBar()
        altVariants = key.kbVariants
        let bar = UIView()
        bar.backgroundColor = KBTheme.keySolid
        bar.layer.cornerRadius = 10
        bar.layer.shadowColor = UIColor.black.cgColor
        bar.layer.shadowOffset = CGSize(width: 0, height: 2)
        bar.layer.shadowRadius = 6
        bar.layer.shadowOpacity = 0.4
        let kf = key.convert(key.bounds, to: view)
        let cellW = max(kf.width + 4, 40)
        let w = min(cellW * CGFloat(altVariants.count), view.bounds.width - 8)
        var x = kf.midX - w / 2
        x = min(max(x, 4), max(view.bounds.width - w - 4, 4))
        let h: CGFloat = 54
        let y = max(kf.minY - h - 6, 2)
        bar.frame = CGRect(x: x, y: y, width: w, height: h)
        altButtons = []
        let eachW = altVariants.isEmpty ? w : w / CGFloat(altVariants.count)
        for (i, variant) in altVariants.enumerated() {
            let b = UIButton(type: .system)
            b.setTitle(variant, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 24)
            b.setTitleColor(.white, for: .normal)
            b.frame = CGRect(x: CGFloat(i) * eachW, y: 4, width: eachW, height: h - 8)
            b.layer.cornerRadius = 7
            b.isUserInteractionEnabled = false
            bar.addSubview(b)
            altButtons.append(b)
        }
        view.addSubview(bar)
        altBar = bar
        altSelected = 0
    }

    private func updateAltSelection(at point: CGPoint) {
        guard let bar = altBar, !altButtons.isEmpty else { return }
        let p = bar.convert(point, from: view)
        var idx = Int(p.x / (bar.bounds.width / CGFloat(altButtons.count)))
        idx = min(max(idx, 0), altButtons.count - 1)
        altSelected = idx
        for (i, b) in altButtons.enumerated() {
            b.backgroundColor = i == idx ? KBTheme.keyHi : .clear
        }
    }

    func closeAltBar() {
        altBar?.removeFromSuperview()
        altBar = nil
        altButtons = []
        altVariants = []
    }

    // MARK: Backspace — tap / hold / drag-delete («المسح»)

    @objc func deleteTouchDown() {
        keyFeedback()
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
            finishDragErase()
            deleteDragCount = 0
            updatePasteChipVisibility()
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
            updatePasteChipVisibility()   // the drag counter owns the strip now
            // Snapshot the text before the cursor so the drag's erased
            // suffix can land in the undo buffer when the drag ends
            // (the strip's «تراجع» chip). Host-field mode only: in
            // translate mode the deletes edit the local buffer, which
            // carries no undo semantics.
            dragSnapshot = translateMode ? nil
                : (textDocumentProxy.documentContextBeforeInput ?? "")
            // The dragged delete key fills highlighted, stock-like.
            if let key = gesture.view as? KeyButton {
                key.restingColor = KBTheme.keyHi
                key.backgroundColor = KBTheme.keyHi
            }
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
                finishDragErase()
            }
            if let key = gesture.view as? KeyButton {
                key.restingColor = KBTheme.funcFill
                key.backgroundColor = KBTheme.funcFill
            }
            deleteDragActive = false
            deleteDragCount = 0
            updatePasteChipVisibility()
        default:
            break
        }
    }

    /// Ends a drag-erase: the erased suffix of the drag-start snapshot
    /// becomes the undo buffer, flagged as drag-origin so the strip
    /// chip re-inserts it at the cursor instead of replaying the whole
    /// field the way delete-all undo does.
    func finishDragErase() {
        guard let snapshot = dragSnapshot else { return }
        dragSnapshot = nil
        guard deleteDragCount > 0 else { return }
        let deleted = String(snapshot.suffix(deleteDragCount))
        guard !deleted.isEmpty else { return }
        undoFromDrag = true
        undoBuffer = deleted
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
        updatePasteChipVisibility()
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
        refreshSmartPasteChip()
    }

    func updateTranslateStrip() {
        translatePill?.setTitle("← \(translateLanguages[translateTargetIndex].name) ⌄", for: .normal)
        if translateBuffer.isEmpty {
            translateInputLabel.text = "اكتب رسالتك هنا..."
            translateInputLabel.textColor = KBTheme.muted
        } else {
            translateInputLabel.text = translateBuffer
            translateInputLabel.textColor = KBTheme.ink
        }
    }

    // MARK: Status flash

    var statusClearWork: DispatchWorkItem?
    func flashStatus(_ text: String) {
        statusLabel?.text = text
        updatePasteChipVisibility()   // a flash covers the paste chip
        statusClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.statusLabel?.text = nil
            self?.updatePasteChipVisibility()
        }
        statusClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    // MARK: Smart paste (اللصق الذكي)

    /// Re-checks the system pasteboard for the strip's paste chip.
    /// Privacy discipline (the feature's law): this NEVER reads
    /// pasteboard content — `hasStrings`, `changeCount` and
    /// `detectPatterns` are metadata only and never raise the iOS
    /// paste banner. Content is read exactly once, inside
    /// smartPasteTapped(), on the user's own tap. The changeCount
    /// gate keeps the per-keystroke re-checks at one integer
    /// comparison while the pasteboard sits still.
    func refreshSmartPasteChip() {
        if translateMode {
            updatePasteChipVisibility()
            return
        }
        guard hasFullAccess else {
            pasteChipAvailable = false
            updatePasteChipVisibility()
            return
        }
        let pb = UIPasteboard.general
        let count = pb.changeCount
        guard pb.hasStrings else {
            pasteChipAvailable = false
            pasteChipKnown = true
            lastPasteChangeCount = count
            updatePasteChipVisibility()
            return
        }
        if count == lastPasteChangeCount, pasteChipKnown {
            updatePasteChipVisibility()
            return
        }
        lastPasteChangeCount = count
        pb.detectPatterns(for: [.probableWebURL, .number]) { [weak self] result in
            DispatchQueue.main.async {
                guard let self,
                      UIPasteboard.general.changeCount == count else { return }
                if case .success(let patterns) = result,
                   patterns.contains(.probableWebURL) {
                    self.setPasteChip(title: "لصق الرابط", symbol: "link")
                } else if case .success(let patterns) = result,
                          patterns.contains(.number) {
                    self.setPasteChip(title: "لصق الرقم", symbol: "phone.fill")
                } else {
                    // Any other text — including a message carrying a
                    // verification code, exactly as the ad labels it.
                    self.setPasteChip(title: "لصق المنسوخ", symbol: "doc.on.clipboard")
                }
                self.pasteChipAvailable = true
                self.pasteChipKnown = true
                self.updatePasteChipVisibility()
            }
        }
    }

    private func setPasteChip(title: String, symbol: String) {
        pasteChip.setTitle(title, for: .normal)
        pasteChip.setImage(UIImage(systemName: symbol,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)),
                           for: .normal)
    }

    /// The chip yields to the drag-erase counter and to status
    /// flashes: it floats only over a quiet, empty centre slot.
    func updatePasteChipVisibility() {
        let quiet = (statusLabel?.text ?? "").isEmpty
            && !deleteDragActive && !translateMode
        pasteChip?.isHidden = !(pasteChipAvailable && quiet)
    }

    @objc func smartPasteTapped() {
        // The one sanctioned content read: the user tapped the chip.
        guard hasFullAccess,
              let raw = UIPasteboard.general.string,
              !raw.isEmpty else { return }
        let result = TextCleaner.clean(raw)
        textDocumentProxy.insertText(result.text)
        switch result.kind {
        case .url:
            flashStatus(result.changed ? "انلصق الرابط نظيف ✅" : "انلصق الرابط ✅")
        case .phone:
            flashStatus("انلصق الرقم ✅")
        case .code:
            flashStatus("انلصق الرمز ✅")
        case .text:
            flashStatus("انلصق ✅")
        }
    }
}

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Stock key clicks: the controller opts the input view into audio
/// feedback; playInputClick() is then called on every key-DOWN.
extension KeyboardViewController: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
