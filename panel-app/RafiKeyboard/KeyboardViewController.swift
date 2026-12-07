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
// iKey22 light skin (1.4.1, Rafi's order — a faithful copy of the
// iKey22 interface from his videos): light gray board #E9E9ED,
// white keys with black glyphs, lavender accent #8B7FD4, blue
// services button #2E7CF6. Fixed light palette — the keyboard
// keeps this design in every host appearance (its default theme).

enum KBTheme {
    static let bg = UIColor(red: 0.914, green: 0.914, blue: 0.929, alpha: 1)       // #E9E9ED board
    static let keyFill = UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)        // white keys
    static let funcFill = UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1)       // white panel cards
    static let keyHi = UIColor(red: 0.851, green: 0.851, blue: 0.871, alpha: 1)    // #D9D9DE pressed fill (no-circle keys)
    static let lavender = UIColor(red: 0.545, green: 0.498, blue: 0.831, alpha: 1) // #8B7FD4 accent / press circle
    static let lavenderSoft = UIColor(red: 0.882, green: 0.867, blue: 0.957, alpha: 1) // #E1DEF4 active-state fill
    static let blue = UIColor(red: 0.180, green: 0.486, blue: 0.965, alpha: 1)     // #2E7CF6 services button
    static let blueHi = UIColor(red: 0.145, green: 0.404, blue: 0.878, alpha: 1)   // pressed services button
    static let ink = UIColor(red: 0.075, green: 0.075, blue: 0.090, alpha: 1)      // near-black glyphs / text
    static let muted = UIColor(red: 0.443, green: 0.443, blue: 0.467, alpha: 1)    // secondary text
    static let divider = UIColor(red: 0.780, green: 0.780, blue: 0.800, alpha: 1)  // #C7C7CC strip dividers
    static let danger = UIColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1)     // #FF3B30 destructive text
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
    /// iKey22 press feedback: a soft lavender circle behind the glyph
    /// (the pressed ا / ر in Rafi's videos). Keys that read better as a
    /// full fill (backspace, the blue services button) opt out and use
    /// `highlightColor` as a plain pressed fill instead.
    var circleHighlight = true
    var highlightColor: UIColor = KBTheme.keyHi
    private let circleLayer = CAShapeLayer()

    override var isHighlighted: Bool {
        didSet {
            if circleHighlight {
                // Instant, like stock: the circle tracks the finger
                // on touch-DOWN with no implicit layer animation.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                circleLayer.opacity = isHighlighted ? 1 : 0
                CATransaction.commit()
            } else {
                backgroundColor = isHighlighted ? highlightColor : restingColor
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if circleLayer.superlayer == nil {
            circleLayer.fillColor = KBTheme.lavender.cgColor
            circleLayer.opacity = 0
            layer.insertSublayer(circleLayer, at: 0)
        }
        let d = max(min(bounds.width, bounds.height) - 4, 0)
        let rect = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2,
                          width: d, height: d)
        circleLayer.path = UIBezierPath(ovalIn: rect).cgPath
        // Cheap shadows (smoothness law): an explicit shadow path
        // keeps the board's 30+ key shadows off the offscreen-blur
        // path, so panel swaps and scrolls stay at stock frame rate.
        if bounds.width > 0, bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds,
                                            cornerRadius: layer.cornerRadius).cgPath
        }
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
        // The iKey22 light design is the keyboard's one default theme:
        // pin the whole extension to light so no element follows the
        // host app's dark mode.
        view.overrideUserInterfaceStyle = .light
        view.backgroundColor = KBTheme.bg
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
        refreshSmartPasteChip()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // Gated on the pasteboard's changeCount inside — while the
        // pasteboard sits still this costs one integer comparison.
        refreshSmartPasteChip()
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
        // iKey22 suggestion strip: plain-text slots separated by thin
        // vertical dividers on the light board, the «تراجع» undo chip
        // when the undo buffer holds something, and the blue services
        // button at the strip's right end. (Stage A has no prediction
        // engine, so the side slots stay empty exactly like a stock
        // suggestion bar with nothing to suggest; the centre slot is
        // the status line — flashes and the drag-erase counter.)
        // Clipboard / editing / hide now live one tap deeper, in the
        // services grid behind the blue button — same as iKey22.
        normalStrip.axis = .horizontal
        normalStrip.spacing = 6
        normalStrip.alignment = .center

        func suggestionSlot() -> UILabel {
            let l = UILabel()
            l.textColor = KBTheme.ink
            l.font = .systemFont(ofSize: 15)
            l.textAlignment = .center
            return l
        }
        func divider() -> UIView {
            let v = UIView()
            v.backgroundColor = KBTheme.divider
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 22).isActive = true
            return v
        }

        let slotA = suggestionSlot()
        statusLabel = suggestionSlot()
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
        services.circleHighlight = false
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
        // slot exactly where iKey22 puts its paste chip. Deliberately
        // NOT an arranged subview — showing or hiding it never moves
        // a single arranged view, so the strip layout never thrashes.
        // The status label keeps priority: any flash, and the
        // drag-erase counter, cover the chip (updatePasteChipVisibility).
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
        chip.backgroundColor = KBTheme.keyFill
        chip.layer.cornerRadius = 10
        chip.layer.borderWidth = 0.5
        chip.layer.borderColor = KBTheme.divider.cgColor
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

    /// The strip's «تراجع» chip mirrors the undo buffer (iKey22 shows
    /// it above the letters after a drag-delete).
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

        // iKey22 translate strip (88E9_008): white chips on the light
        // board — language pill «← الإنجليزي ⌄», the draft line, and a
        // white ✕ chip at the strip's right end.
        translatePill = UIButton(type: .system)
        translatePill.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        translatePill.setTitleColor(KBTheme.ink, for: .normal)
        translatePill.backgroundColor = KBTheme.keyFill
        translatePill.layer.cornerRadius = 10
        translatePill.layer.borderWidth = 0.5
        translatePill.layer.borderColor = KBTheme.divider.cgColor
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
        close.layer.borderWidth = 0.5
        close.layer.borderColor = KBTheme.divider.cgColor
        close.widthAnchor.constraint(equalToConstant: 36).isActive = true
        close.heightAnchor.constraint(equalToConstant: 30).isActive = true
        close.addTarget(self, action: #selector(exitTranslateMode), for: .touchUpInside)

        translateStrip.addArrangedSubview(translateInputLabel)
        translateStrip.addArrangedSubview(translatePill)
        translateStrip.addArrangedSubview(close)
        updateTranslateStrip()
    }

    // MARK: Key factories

    func letterKey(_ title: String) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 23)
        b.setTitleColor(KBTheme.ink, for: .normal)
        b.restingColor = KBTheme.keyFill
        b.backgroundColor = KBTheme.keyFill
        styleKey(b)
        b.addAction(UIAction { [weak self] _ in self?.insertKey(title) }, for: .touchUpInside)
        return b
    }

    func functionKey(_ title: String, fontSize: CGFloat = 15,
                     textColor: UIColor = KBTheme.ink,
                     action: @escaping () -> Void) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .medium)
        b.setTitleColor(textColor, for: .normal)
        b.restingColor = KBTheme.funcFill
        b.backgroundColor = KBTheme.funcFill
        styleKey(b)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    /// iKey22 key chrome: white fill, ~11pt radius, one soft shadow.
    func styleKey(_ b: UIView) {
        b.layer.cornerRadius = 11
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOffset = CGSize(width: 0, height: 1)
        b.layer.shadowRadius = 1.5
        b.layer.shadowOpacity = 0.18
    }

    func makeBackspaceKey() -> KeyButton {
        let b = KeyButton(type: .system)
        b.setImage(UIImage(systemName: "delete.left",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)),
                   for: .normal)
        b.tintColor = KBTheme.ink
        b.restingColor = KBTheme.keyFill
        b.backgroundColor = KBTheme.keyFill
        b.circleHighlight = false   // pressed / dragging = soft gray fill, as in the videos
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
                                            textColor: KBTheme.ink) {
                        [weak self] in self?.tapShift()
                    }
                    if shiftState > 0 {
                        shift.restingColor = KBTheme.lavenderSoft
                        shift.backgroundColor = KBTheme.lavenderSoft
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
            let globe = KeyButton(type: .system)
            globe.setImage(UIImage(systemName: "globe",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)),
                           for: .normal)
            globe.tintColor = KBTheme.ink
            globe.restingColor = KBTheme.keyFill
            globe.backgroundColor = KBTheme.keyFill
            styleKey(globe)
            globe.addAction(UIAction { [weak self] _ in self?.advanceToNextInputMode() },
                            for: .touchUpInside)
            globe.widthAnchor.constraint(equalToConstant: 42).isActive = true
            functionRow.addArrangedSubview(globe)
        }

        let inNumbers = currentPanel == .numbers
        let layerKey = functionKey(inNumbers ? "ABC" : "123", fontSize: 17) { [weak self] in
            self?.showPanel(inNumbers ? .letters : .numbers)
        }
        layerKey.widthAnchor.constraint(equalToConstant: 52).isActive = true
        functionRow.addArrangedSubview(layerKey)

        // iKey22's combined emoji / language key: smiley glyph with the
        // target-language caption («EN») tucked under it, inside one
        // white key. The smiley keeps its Stage A behaviour (emoji
        // panel); the caption keeps the old strip pill's behaviour
        // (AR ⇄ EN layout switch).
        let emojiKey = UIView()
        emojiKey.backgroundColor = KBTheme.keyFill
        styleKey(emojiKey)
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
        emojiKey.widthAnchor.constraint(equalToConstant: 46).isActive = true
        functionRow.addArrangedSubview(emojiKey)

        // iKey22 spacebar: plain white, no word on it — just a small
        // «ع» at its trailing-bottom corner marking the Arabic layout.
        let space = functionKey("", fontSize: 14) { [weak self] in
            self?.insertKey(" ")
        }
        space.restingColor = KBTheme.keyFill
        space.backgroundColor = KBTheme.keyFill
        if language == .arabic {
            let hint = UILabel()
            hint.text = "ع"
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = KBTheme.muted
            hint.translatesAutoresizingMaskIntoConstraints = false
            space.addSubview(hint)
            NSLayoutConstraint.activate([
                hint.bottomAnchor.constraint(equalTo: space.bottomAnchor, constant: -3),
                hint.leadingAnchor.constraint(equalTo: space.leadingAnchor, constant: 8),
            ])
        }
        functionRow.addArrangedSubview(space)

        if language == .arabic {
            // Fathatan over a dotted circle, exactly the videos' glyph.
            let diac = functionKey("\u{25CC}\u{064B}", fontSize: 16) { [weak self] in
                self?.showPanel(self?.currentPanel == .diacritics ? .letters : .diacritics)
            }
            diac.widthAnchor.constraint(equalToConstant: 42).isActive = true
            functionRow.addArrangedSubview(diac)
        }

        // The return GLYPH (⏎), black on white — not the word «إدخال».
        let ret = functionKey("⏎", fontSize: 20) { [weak self] in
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
            refreshLetterTitles()
            lettersStack.isHidden = currentPanel != .letters
        }
    }

    func tapShift() {
        // Tap = next letter capital; second tap = caps lock; third = off.
        shiftState = (shiftState + 1) % 3
        refreshLetterTitles()
        lettersStack.isHidden = currentPanel != .letters
    }

    /// Shift changes used to rebuild the whole letters panel on every
    /// capital letter — dozens of fresh buttons per keystroke, a
    /// visible hitch against the stock keyboard's instant case flip.
    /// The key actions carry the RAW letter (insertKey applies the
    /// case itself), so a shift change only needs the TITLES flipped
    /// in place, plus the shift key's own glyph and active fill.
    /// Letter glyphs stay plain system font, exactly like stock.
    func refreshLetterTitles() {
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if let button = sub as? KeyButton,
                   let title = button.title(for: .normal) {
                    if title == "⇧" || title == "⇪" {
                        button.setTitle(shiftState == 0 ? "⇧" : "⇪", for: .normal)
                        let fill = shiftState > 0 ? KBTheme.lavenderSoft : KBTheme.funcFill
                        button.restingColor = fill
                        button.backgroundColor = fill
                    } else if title.count == 1, let ch = title.first,
                              ch.isASCII, ch.isLetter {
                        button.setTitle(displayChar(String(ch).lowercased()), for: .normal)
                    }
                }
                walk(sub)
            }
        }
        if let stack = lettersStack { walk(stack) }
    }

    func toggleLanguage() {
        language = language == .arabic ? .english : .arabic
        shiftState = 0
        symbolsPage2 = false
        buildLettersPanel()
        buildNumbersPanel()
        buildFunctionRow()   // rebuilds the emoji key's language caption too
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
            // (the strip's «تراجع» chip — iKey22's post-delete undo).
            // Host-field mode only: in translate mode the deletes edit
            // the local buffer, which carries no undo semantics.
            dragSnapshot = translateMode ? nil
                : (textDocumentProxy.documentContextBeforeInput ?? "")
            // The dragged delete key turns soft gray, as in the videos.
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
                key.restingColor = KBTheme.keyFill
                key.backgroundColor = KBTheme.keyFill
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
