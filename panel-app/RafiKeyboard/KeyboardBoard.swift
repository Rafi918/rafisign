import UIKit

// MARK: - لوحة «رافي» 1.4.3 — طبقة التخطيط والمظهر (إعادة بناء الأصل)
//
// The 1.4.3 rebuild: the letters/numbers board is now a self-contained
// view laid out from Apple's stock iOS 27 metrics (research-verified),
// rendered ONLY from compiled-in static data.
//
// REQUIREMENT #1 (the board never dies): nothing in this file — and
// nothing on the board's build/render path anywhere — touches the
// file system, the App Group container, the Keychain, or any other
// failable resource. Storage lives behind a lazily-resolved
// capability in the controller; panels degrade, the board types.
//
// APPEARANCE (Rafi's amendment, 2026-12-07 17:23: «ما اريد ابيض»):
// the board is DARK ALWAYS — the stock dark token set, permanently,
// in every host app and every field. No light board, no switching.

// MARK: Panels / languages

enum KBPanel {
    case letters, numbers, emoji, clipboard, services, editing, diacritics
}

enum KBLanguage {
    case arabic, english
}

// MARK: Theme — stock iOS 27 DARK tokens (permanent)

enum KBTheme {
    /// Near-black board.
    static let board = UIColor(red: 0.106, green: 0.106, blue: 0.118, alpha: 1)
    /// Letter keys: #EDEDED at 17% over the board (visually dark grey).
    static let keyFill = UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.17)
    /// Function keys (shift / delete / 123 / return): a step darker.
    static let funcFill = UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.10)
    /// Pressed fill — applied instantly on touch-down, stock-like.
    static let keyHi = UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.32)
    /// Active shift / caps lock: stock inverts the key (light key,
    /// dark glyph) in the dark appearance.
    static let shiftActiveFill = UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.88)
    /// Opaque composite matching keyFill over board — for surfaces
    /// that cannot composite (callout bubble, alternate bar).
    static let keySolid = UIColor(red: 0.278, green: 0.278, blue: 0.290, alpha: 1)
    static let ink = UIColor.white
    static let inkOnLight = UIColor.black
    static let muted = UIColor(white: 1, alpha: 0.55)
    static let divider = UIColor(white: 1, alpha: 0.22)
    /// Prominent return (send states): stock dark prominent blue.
    static let blue = UIColor(red: 0, green: 0.569, blue: 1, alpha: 1)      // #0091FF
    static let blueHi = UIColor(red: 0, green: 0.47, blue: 0.84, alpha: 1)
    static let danger = UIColor(red: 1, green: 0.271, blue: 0.227, alpha: 1) // #FF453A
    /// Card / table surface inside panels.
    static let panelFill = UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 0.08)
}

// MARK: Layout metrics — Apple stock (canvas 402pt; formulas scale)

enum KBLayout {
    static let rowHeight: CGFloat = 43
    static let keyRadius: CGFloat = 8.5          // ≈20% of row height
    static let gap: CGFloat = 6                  // inter-key gap, fixed at any width
    static let rowGap: CGFloat = 13.5            // inter-row gap (13.3–13.7)
    static let sideInset: CGFloat = 6.5          // board edge inset
    /// Board height for 3 rows: 3×43 + 2×13.5 = 156.
    static let boardHeight: CGFloat = 3 * rowHeight + 2 * rowGap

    /// The one sizing rule, from the research: at canvas width W a row
    /// of n equal keys with fixed side inset gives
    /// keyW = (W − 2·sideInset − (n−1)·gap) / n.
    static func keyWidth(canvasWidth W: CGFloat, count n: Int,
                         extraSide: CGFloat = 0) -> CGFloat {
        guard n > 0 else { return 0 }
        return (W - 2 * (sideInset + extraSide) - CGFloat(n - 1) * gap) / CGFloat(n)
    }
}

// MARK: KeyButton

final class KeyButton: UIButton {
    /// Raw value this key inserts (letters: the base lowercase char).
    var kbValue: String = ""
    /// Long-press alternate characters (empty = no alternates).
    var kbVariants: [String] = []
    var restingColor: UIColor = KBTheme.keyFill {
        didSet { if !isHighlighted { backgroundColor = restingColor } }
    }
    var highlightColor: UIColor = KBTheme.keyHi

    override var isHighlighted: Bool {
        didSet {
            // Instant press feedback, like stock: the fill tracks the
            // finger on touch-DOWN with no implicit layer animation.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backgroundColor = isHighlighted ? highlightColor : restingColor
            CATransaction.commit()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Cheap shadows (smoothness law): an explicit shadow path
        // keeps the board's 30+ key shadows off the offscreen-blur
        // path, so panel swaps and scrolls stay at stock frame rate.
        if bounds.width > 0, bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds,
                                            cornerRadius: layer.cornerRadius).cgPath
        }
    }

    /// Stock key chrome for the dark board: 8.5pt radius, one soft
    /// shadow under the key.
    func applyKeyChrome() {
        layer.cornerRadius = KBLayout.keyRadius
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 1.5
        layer.shadowOpacity = 0.35
    }
}

// MARK: Key spec (compiled-in static data — the ONLY board input)

enum KBKeyKind {
    case char, shift, backspace, symbolsToggle, numbersToggle
}

struct KBKeySpec {
    var title: String
    var kind: KBKeyKind = .char
    /// Fixed width in points at the 402 canvas (side keys); nil = flex.
    var fixedWidth: CGFloat? = nil
    var fontSize: CGFloat = 25
    var variants: [String] = []
}

// MARK: BoardView — manual frame layout from the stock formulas

final class KeyboardBoardView: UIView {

    // Wiring (set by the controller once, at build time).
    var onInsert: ((String) -> Void)?
    var onKeyDown: ((KeyButton) -> Void)?
    var onKeyUp: ((KeyButton) -> Void)?
    var onShift: (() -> Void)?
    var onSymbolsToggle: (() -> Void)?
    var onNumbersToggle: (() -> Void)?

    private(set) var backspaceButton: KeyButton?
    private(set) var shiftButton: KeyButton?
    /// (button, base title) for every char key — shift flips titles
    /// in place; the board is never rebuilt for a case change.
    private var charKeys: [(KeyButton, String)] = []
    private var rows: [[KBKeySpec]] = []
    private var rowExtraSide: [CGFloat] = []
    private var keyRows: [[KeyButton]] = []

    /// Builds every key from static specs. No I/O, no optionals that
    /// can fail — this always succeeds, which is the point.
    func configure(rows: [[KBKeySpec]], rowExtraSide: [CGFloat]) {
        self.rows = rows
        self.rowExtraSide = rowExtraSide
        for row in rows {
            var builtRow: [KeyButton] = []
            for spec in row {
                let b = KeyButton(type: .system)
                b.kbValue = spec.title
                b.kbVariants = spec.variants
                b.applyKeyChrome()
                switch spec.kind {
                case .char:
                    b.setTitle(spec.title, for: .normal)
                    b.titleLabel?.font = .systemFont(ofSize: spec.fontSize)
                    b.setTitleColor(KBTheme.ink, for: .normal)
                    b.restingColor = KBTheme.keyFill
                    b.backgroundColor = KBTheme.keyFill
                    b.addTarget(self, action: #selector(charDown(_:)), for: .touchDown)
                    b.addTarget(self, action: #selector(charUp(_:)),
                                for: [.touchUpInside, .touchUpOutside, .touchCancel])
                    b.addAction(UIAction { [weak self] _ in
                        self?.onInsert?(spec.title)
                    }, for: .touchUpInside)
                    charKeys.append((b, spec.title))
                case .shift:
                    b.restingColor = KBTheme.funcFill
                    b.backgroundColor = KBTheme.funcFill
                    b.tintColor = KBTheme.ink
                    setShiftImage(b, state: 0)
                    b.addTarget(self, action: #selector(feedbackDown(_:)), for: .touchDown)
                    b.addAction(UIAction { [weak self] _ in self?.onShift?() },
                                for: .touchUpInside)
                    shiftButton = b
                case .backspace:
                    b.setImage(UIImage(systemName: "delete.left",
                                       withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)),
                               for: .normal)
                    b.tintColor = KBTheme.ink
                    b.restingColor = KBTheme.funcFill
                    b.backgroundColor = KBTheme.funcFill
                    backspaceButton = b
                case .symbolsToggle, .numbersToggle:
                    b.setTitle(spec.title, for: .normal)
                    b.titleLabel?.font = .systemFont(ofSize: spec.fontSize, weight: .medium)
                    b.setTitleColor(KBTheme.ink, for: .normal)
                    b.restingColor = KBTheme.funcFill
                    b.backgroundColor = KBTheme.funcFill
                    b.addTarget(self, action: #selector(feedbackDown(_:)), for: .touchDown)
                    let isSymbols = spec.kind == .symbolsToggle
                    b.addAction(UIAction { [weak self] _ in
                        if isSymbols { self?.onSymbolsToggle?() } else { self?.onNumbersToggle?() }
                    }, for: .touchUpInside)
                }
                addSubview(b)
                builtRow.append(b)
            }
            keyRows.append(builtRow)
        }
        setNeedsLayout()
    }

    /// Every char key on the board (for gesture wiring by the
    /// controller — long-press alternates live there).
    func charButtons() -> [KeyButton] { charKeys.map { $0.0 } }

    @objc private func charDown(_ sender: KeyButton) { onKeyDown?(sender) }
    @objc private func charUp(_ sender: KeyButton) { onKeyUp?(sender) }
    @objc private func feedbackDown(_ sender: KeyButton) { onKeyDown?(sender) }

    private func setShiftImage(_ b: KeyButton, state: Int) {
        let name = state == 2 ? "capslock.fill" : (state == 1 ? "shift.fill" : "shift")
        b.setImage(UIImage(systemName: name,
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)),
                   for: .normal)
    }

    /// Shift state rendered in place (titles + shift key only).
    /// 0 = off, 1 = one-shot, 2 = caps lock. Latin only — Arabic has
    /// no case and no shift key on its board.
    func applyShiftState(_ state: Int, uppercase: Bool) {
        for (button, base) in charKeys {
            button.setTitle(uppercase ? base.uppercased() : base, for: .normal)
        }
        if let shift = shiftButton {
            setShiftImage(shift, state: state)
            if state > 0 {
                shift.restingColor = KBTheme.shiftActiveFill
                shift.backgroundColor = KBTheme.shiftActiveFill
                shift.tintColor = KBTheme.inkOnLight
            } else {
                shift.restingColor = KBTheme.funcFill
                shift.backgroundColor = KBTheme.funcFill
                shift.tintColor = KBTheme.ink
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let W = bounds.width
        guard W > 0 else { return }
        for (r, row) in rows.enumerated() {
            let extra = r < rowExtraSide.count ? rowExtraSide[r] : 0
            let y = CGFloat(r) * (KBLayout.rowHeight + KBLayout.rowGap)
            let avail = W - 2 * (KBLayout.sideInset + extra)
            let fixedTotal = row.compactMap { $0.fixedWidth }.reduce(0, +)
            let flexCount = row.filter { $0.fixedWidth == nil }.count
            let gapsTotal = KBLayout.gap * CGFloat(max(row.count - 1, 0))
            let flexW = flexCount > 0
                ? (avail - fixedTotal - gapsTotal) / CGFloat(flexCount) : 0
            var x = KBLayout.sideInset + extra
            for (i, spec) in row.enumerated() {
                let w = spec.fixedWidth ?? flexW
                keyRows[r][i].frame = CGRect(x: x, y: y, width: w, height: KBLayout.rowHeight)
                x += w + KBLayout.gap
            }
        }
    }
}
