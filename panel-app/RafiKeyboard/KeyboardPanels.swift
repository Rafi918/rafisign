import UIKit

// MARK: - لوحات الكيبورد (تبديل بنفس البصمة، بدون تغيير الحجم أبداً)
//
// Every feature lives in an in-place panel swap inside the letters
// area: الخدمات (services grid — the panel-swap home), الحافظة
// (clipboard), التحرير (editing: copy/cut/delete-all/undo/trackpad),
// الإيموجي, الحركات. The function row never moves.

extension KeyboardViewController {

    // MARK: Panel switching

    func buildPanels() {
        buildLettersPanel()
        buildNumbersPanel()
        buildEmojiPanel()
        buildClipboardPanel()
        buildServicesPanel()
        buildEditingPanel()
        buildDiacriticsPanel()
    }

    func showPanel(_ panel: KBPanel) {
        currentPanel = panel
        hideCallout()
        closeAltBar()
        lettersBoard?.isHidden = panel != .letters
        numbersBoard?.isHidden = panel != .numbers
        emojiView?.isHidden = panel != .emoji
        clipboardView?.isHidden = panel != .clipboard
        servicesView?.isHidden = panel != .services
        editingView?.isHidden = panel != .editing
        diacriticsView?.isHidden = panel != .diacritics
        buildFunctionRow()
        if panel == .clipboard {
            // Storage is a capability, never a board dependency: if
            // it has not resolved yet, resolve it now (async) — the
            // panel shows its own empty state meanwhile.
            if clipStoreReady {
                clips = ClipStore.allClips()
            } else {
                resolveClipStore()
            }
            clipTable?.reloadData()
            refreshClipboardMessage()
        }
    }

    private func panelStack() -> UIStackView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 0, left: KBLayout.sideInset,
                                           bottom: 0, right: KBLayout.sideInset)
        return stack
    }

    // MARK: Emoji panel

    private func buildEmojiPanel() {
        let emojis = ["😀", "😁", "😂", "🤣", "😊", "😍", "😘", "😎",
                      "🤔", "😅", "😭", "😱", "🥹", "😴", "🤯", "🥳",
                      "👍", "👎", "👏", "🙏", "💪", "🔥", "❤️", "💔",
                      "✨", "⭐", "🎉", "🎂", "⚽", "🏆", "🚗", "✈️",
                      "📱", "💻", "📚", "✏️", "📌", "📍", "⏰", "💡",
                      "✅", "❌", "❓", "❗", "💯", "🆗", "🙂", "😉",
                      "🌹", "🌙", "☀️", "🌧️", "🍕", "🍔", "☕", "🍰",
                      "🇮🇶", "🤲", "😇", "🥰", "😋", "🤝", "👀", "🫡"]
        let scroll = UIScrollView()
        scroll.backgroundColor = KBTheme.board
        let stack = panelStack()
        stack.spacing = 2
        for start in stride(from: 0, to: emojis.count, by: 8) {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            for emoji in emojis[start..<min(start + 8, emojis.count)] {
                let b = UIButton(type: .system)
                b.setTitle(emoji, for: .normal)
                b.titleLabel?.font = .systemFont(ofSize: 24)
                b.heightAnchor.constraint(equalToConstant: 42).isActive = true
                b.addAction(UIAction { [weak self] _ in self?.insertKey(emoji) },
                            for: .touchUpInside)
                row.addArrangedSubview(b)
            }
            stack.addArrangedSubview(row)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
        attachView(scroll, to: panelContainer)
        emojiView = scroll
    }

    // MARK: Diacritics panel (الحركات)

    private func buildDiacriticsPanel() {
        let stack = panelStack()
        stack.distribution = .fillEqually
        stack.addArrangedSubview(UIView())
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 5
        row.distribution = .fillEqually
        for mark in diacritics {
            row.addArrangedSubview(letterKey(mark))
        }
        stack.addArrangedSubview(row)
        stack.addArrangedSubview(UIView())
        attach(stack, to: panelContainer)
        diacriticsView = stack
    }

    // MARK: Services grid («الخدمات» — بيت تبديل اللوحات)

    private func buildServicesPanel() {
        let stack = panelStack()
        stack.distribution = .fillEqually
        // Monochrome SF Symbols in ink — never colour emoji (the
        // "childish" verdict named the emoji tiles explicitly).
        let row1 = serviceRow([
            ("sparkles", "مساعد الكتابة", { [weak self] in self?.flashStatus("تجي بالمرحلة الجاية") }),
            ("doc.on.clipboard", "الحافظة", { [weak self] in self?.showPanel(.clipboard) }),
            ("face.smiling", "الستيكرات", { [weak self] in self?.flashStatus("تجي بالمرحلة الجاية") }),
        ])
        let row2 = serviceRow([
            ("character.bubble", "ترجمة وأنت تكتب", { [weak self] in self?.enterTranslateMode() }),
            ("scissors", "التحرير", { [weak self] in self?.showPanel(.editing) }),
            ("gearshape", "إعدادات الكيبورد", { [weak self] in self?.flashStatus("افتح تطبيق «رافي» للإعدادات") }),
        ])
        let row3 = serviceRow([
            ("keyboard", "رجوع للوحة", { [weak self] in self?.showPanel(.letters) }),
            ("keyboard.chevron.compact.down", "إخفاء الكيبورد", { [weak self] in self?.dismissKeyboard() }),
        ])
        stack.addArrangedSubview(row1)
        stack.addArrangedSubview(row2)
        stack.addArrangedSubview(row3)
        attach(stack, to: panelContainer)
        servicesView = stack
    }

    private func serviceRow(_ tiles: [(String, String, () -> Void)]) -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually
        for (symbol, label, action) in tiles {
            let b = KeyButton(type: .system)
            b.restingColor = KBTheme.funcFill
            b.backgroundColor = KBTheme.funcFill
            styleKey(b)
            let icon = UIImageView(image: UIImage(systemName: symbol,
                                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 21)))
            icon.tintColor = KBTheme.ink
            icon.contentMode = .scaleAspectFit
            icon.isUserInteractionEnabled = false
            let text = UILabel()
            text.text = label
            text.font = .systemFont(ofSize: 13, weight: .medium)
            text.textColor = KBTheme.ink
            text.textAlignment = .center
            text.isUserInteractionEnabled = false
            for v in [icon, text] {
                v.translatesAutoresizingMaskIntoConstraints = false
                b.addSubview(v)
            }
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                icon.bottomAnchor.constraint(equalTo: text.topAnchor, constant: -4),
                icon.heightAnchor.constraint(equalToConstant: 24),
                text.centerXAnchor.constraint(equalTo: b.centerXAnchor),
                text.centerYAnchor.constraint(equalTo: b.centerYAnchor, constant: 12),
                text.leadingAnchor.constraint(equalTo: b.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -2),
            ])
            b.addTarget(self, action: #selector(feedbackOnly), for: .touchDown)
            b.addAction(UIAction { _ in action() }, for: .touchUpInside)
            row.addArrangedSubview(b)
        }
        return row
    }

    // MARK: Clipboard panel (الحافظة)

    private func buildClipboardPanel() {
        let container = UIView()
        let table = UITableView(frame: .zero, style: .plain)
        table.backgroundColor = KBTheme.board
        table.separatorColor = KBTheme.divider
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "clip")
        table.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: container.topAnchor),
            table.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        let message = UILabel()
        message.tag = 55
        message.textColor = KBTheme.muted
        message.font = .systemFont(ofSize: 14)
        message.textAlignment = .center
        message.numberOfLines = 3
        message.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(message)
        NSLayoutConstraint.activate([
            message.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            message.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
        ])
        attachView(container, to: panelContainer)
        clipboardView = container
        clipTable = table
    }

    func refreshClipboardMessage() {
        guard let container = clipboardView,
              let message = container.viewWithTag(55) as? UILabel else { return }
        if !hasFullAccess {
            message.text = "فعّل «الوصول الكامل» للكيبورد من إعدادات الآيفون حتى تشتغل الحافظة"
            message.isHidden = false
            clipTable?.isHidden = true
        } else if !clipStoreReady {
            // The PANEL owns this empty state (Requirement #1): the
            // board behind it keeps typing regardless, and no error
            // string ever replaces the board.
            message.text = "الحافظة مو متاحة هسه"
            message.isHidden = false
            clipTable?.isHidden = true
        } else if clips.isEmpty {
            message.text = "ما عندك مقاطع بعد — انسخ أي نص وافتح الكيبورد، ينحفظ هنا"
            message.isHidden = false
            clipTable?.isHidden = true
        } else {
            message.isHidden = true
            clipTable?.isHidden = false
        }
    }

    // MARK: Editing panel (التحرير)

    private func buildEditingPanel() {
        let stack = panelStack()
        stack.distribution = .fillEqually

        let actions = UIStackView()
        actions.axis = .horizontal
        actions.spacing = 6
        actions.distribution = .fillEqually
        actions.addArrangedSubview(editButton("نسخ الكل") { [weak self] in self?.copyAll() })
        actions.addArrangedSubview(editButton("قص الكل") { [weak self] in self?.cutAll() })
        actions.addArrangedSubview(editButton("حذف الكل", coral: true) { [weak self] in self?.deleteAll() })
        actions.addArrangedSubview(editButton("تراجع عن الحذف") { [weak self] in self?.undoDelete() })
        stack.addArrangedSubview(actions)

        let pad = UIView()
        pad.backgroundColor = KBTheme.funcFill
        pad.layer.cornerRadius = KBLayout.keyRadius
        let padLabel = UILabel()
        padLabel.text = "لوحة لمس — حرّك المؤشر من هنا"
        padLabel.textColor = KBTheme.muted
        padLabel.font = .systemFont(ofSize: 13)
        padLabel.textAlignment = .center
        padLabel.translatesAutoresizingMaskIntoConstraints = false
        pad.addSubview(padLabel)
        NSLayoutConstraint.activate([
            padLabel.centerXAnchor.constraint(equalTo: pad.centerXAnchor),
            padLabel.centerYAnchor.constraint(equalTo: pad.centerYAnchor),
        ])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(trackpadPan(_:)))
        pad.addGestureRecognizer(pan)
        stack.addArrangedSubview(pad)

        let cursor = UIStackView()
        cursor.axis = .horizontal
        cursor.spacing = 6
        cursor.distribution = .fillEqually
        cursor.addArrangedSubview(editButton("البداية") { [weak self] in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: -100_000)
        })
        cursor.addArrangedSubview(editButton("◀") { [weak self] in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
        })
        cursor.addArrangedSubview(editButton("▶") { [weak self] in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
        })
        cursor.addArrangedSubview(editButton("النهاية") { [weak self] in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: 100_000)
        })
        stack.addArrangedSubview(cursor)

        attach(stack, to: panelContainer)
        editingView = stack
    }

    private func editButton(_ title: String, coral: Bool = false,
                            action: @escaping () -> Void) -> KeyButton {
        let b = KeyButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        b.setTitleColor(coral ? KBTheme.danger : KBTheme.ink, for: .normal)
        b.restingColor = KBTheme.funcFill
        b.backgroundColor = KBTheme.funcFill
        styleKey(b)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return b
    }

    // MARK: Editing operations (textDocumentProxy only — no network)

    func fieldParts() -> (before: String, selected: String, after: String) {
        let proxy = textDocumentProxy
        return (proxy.documentContextBeforeInput ?? "",
                proxy.selectedText ?? "",
                proxy.documentContextAfterInput ?? "")
    }

    func copyAll() {
        let parts = fieldParts()
        let all = parts.before + parts.selected + parts.after
        guard !all.isEmpty else { flashStatus("الحقل فارغ"); return }
        guard hasFullAccess else { flashStatus("تحتاج الوصول الكامل للنسخ"); return }
        UIPasteboard.general.string = all
        if clipStoreReady { ClipStore.addText(all) }
        flashStatus("انسخ الكل ✅")
    }

    func cutAll() {
        let parts = fieldParts()
        let all = parts.before + parts.selected + parts.after
        guard !all.isEmpty else { flashStatus("الحقل فارغ"); return }
        guard hasFullAccess else { flashStatus("تحتاج الوصول الكامل للقص"); return }
        UIPasteboard.general.string = all
        if clipStoreReady { ClipStore.addText(all) }
        undoFromDrag = false
        undoBuffer = all
        eraseField(parts: parts)
        flashStatus("انقص الكل ✅")
    }

    func deleteAll() {
        let parts = fieldParts()
        let all = parts.before + parts.selected + parts.after
        guard !all.isEmpty else { flashStatus("الحقل فارغ"); return }
        undoFromDrag = false
        undoBuffer = all
        eraseField(parts: parts)
        flashStatus("انحذف الكل — التراجع موجود")
    }

    func undoDelete() {
        guard let buffer = undoBuffer, !buffer.isEmpty else {
            flashStatus("ما أكو شي للتراجع")
            return
        }
        let parts = fieldParts()
        eraseField(parts: parts)
        textDocumentProxy.insertText(buffer)
        undoBuffer = nil
        undoFromDrag = false
        flashStatus("رجع النص ✅")
    }

    /// Deletes the whole field through the proxy: jump to the end,
    /// then delete backwards across everything before the cursor.
    private func eraseField(parts: (before: String, selected: String, after: String)) {
        let total = parts.before.count + parts.selected.count + parts.after.count
        guard total > 0 else { return }
        if !parts.after.isEmpty {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: parts.after.count)
        }
        for _ in 0..<total {
            textDocumentProxy.deleteBackward()
        }
    }

    // Trackpad: horizontal steps move the cursor by characters;
    // vertical steps jump by ~a line (15 characters — the proxy
    // exposes no line geometry, so this is an honest approximation).
    // (Remainder state lives on the controller — extensions cannot
    // hold stored properties.)
    @objc func trackpadPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            trackpadRemainderX = 0
            trackpadRemainderY = 0
        case .changed:
            let t = gesture.translation(in: gesture.view)
            gesture.setTranslation(.zero, in: gesture.view)
            trackpadRemainderX += t.x
            trackpadRemainderY += t.y
            // LTR physical movement maps to forward/backward in the
            // document regardless of paragraph direction.
            while trackpadRemainderX >= 14 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: 1)
                trackpadRemainderX -= 14
            }
            while trackpadRemainderX <= -14 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -1)
                trackpadRemainderX += 14
            }
            while trackpadRemainderY >= 30 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: 15)
                trackpadRemainderY -= 30
            }
            while trackpadRemainderY <= -30 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: -15)
                trackpadRemainderY += 30
            }
        default:
            break
        }
    }

    // MARK: Helpers

    func attachView(_ child: UIView, to container: UIView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: container.topAnchor),
            child.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}

// MARK: - Clipboard table

extension KeyboardViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        clips.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "clip", for: indexPath)
        let clip = clips[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = clip.preview
        content.textProperties.color = clip.isSensitive ? KBTheme.danger : KBTheme.ink
        content.textProperties.numberOfLines = 2
        content.textProperties.font = .systemFont(ofSize: 14)
        let df = DateFormatter()
        df.locale = Locale(identifier: "ar")
        df.dateFormat = "h:mm a"
        var meta: [String] = []
        if clip.isPinned { meta.append("مثبت") }
        if clip.kind == "image" { meta.append("صورة") }
        meta.append(clip.isSensitive
            ? "حساس — ينحذف تلقائياً بعد ١٠ دقائق"
            : df.string(from: clip.createdAt))
        content.secondaryText = meta.joined(separator: " • ")
        content.secondaryTextProperties.color = KBTheme.muted
        content.secondaryTextProperties.font = .systemFont(ofSize: 11)
        cell.contentConfiguration = content
        cell.backgroundColor = KBTheme.panelFill
        return cell
    }

    /// Inserts a text clip into the host field — raw, exactly as
    /// stored, or run through the shared cleaning pipeline
    /// («لصق منظّف»: URL de-tracked, phone compacted, code extracted).
    private func insertClip(_ clip: ClipRecord, cleaned: Bool) {
        guard clip.kind == "text" else { return }
        if let text = ClipStore.text(for: clip) {
            textDocumentProxy.insertText(cleaned ? TextCleaner.clean(text).text : text)
            flashStatus(cleaned ? "انلصق منظّف ✅" : "انلصق ✅")
            showPanel(.letters)
        } else {
            flashStatus("تعذّر فك التشفير")
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let clip = clips[indexPath.row]
        if clip.kind == "text" {
            insertClip(clip, cleaned: false)
        } else {
            // Images cannot go through the proxy — hand the image back
            // to the pasteboard for a normal paste in the host field.
            guard hasFullAccess,
                  let data = ClipStore.payload(for: clip),
                  let image = UIImage(data: data) else {
                flashStatus("تعذّر تجهيز الصورة")
                return
            }
            UIPasteboard.general.image = image
            flashStatus("انسخت الصورة — الصقها من الحقل")
        }
    }

    /// Long-press menu on a clip: raw paste stays one tap away
    /// (the row tap itself), and text clips gain «لصق منظّف» — the
    /// same TextCleaner pipeline the smart-paste chip uses.
    func tableView(_ tableView: UITableView,
                   contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        let clip = clips[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) {
            [weak self] _ in
            guard let self else { return nil }
            var actions: [UIAction] = []
            if clip.kind == "text" {
                actions.append(UIAction(title: "لصق",
                                        image: UIImage(systemName: "doc.on.clipboard")) { _ in
                    self.insertClip(clip, cleaned: false)
                })
                actions.append(UIAction(title: "لصق منظّف",
                                        image: UIImage(systemName: "sparkles")) { _ in
                    self.insertClip(clip, cleaned: true)
                })
            }
            actions.append(UIAction(title: clip.isPinned ? "إلغاء التثبيت" : "تثبيت",
                                    image: UIImage(systemName: clip.isPinned ? "pin.slash" : "pin")) { _ in
                ClipStore.setPinned(id: clip.id, pinned: !clip.isPinned)
                self.clips = ClipStore.allClips()
                self.clipTable?.reloadData()
                self.refreshClipboardMessage()
            })
            actions.append(UIAction(title: "حذف",
                                    image: UIImage(systemName: "trash"),
                                    attributes: .destructive) { _ in
                ClipStore.delete(id: clip.id)
                self.clips = ClipStore.allClips()
                self.clipTable?.reloadData()
                self.refreshClipboardMessage()
            })
            return UIMenu(title: "", children: actions)
        }
    }

    func tableView(_ tableView: UITableView,
                          trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        let clip = clips[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "حذف") {
            [weak self] _, _, done in
            ClipStore.delete(id: clip.id)
            self?.clips = ClipStore.allClips()
            self?.clipTable?.reloadData()
            self?.refreshClipboardMessage()
            done(true)
        }
        let pin = UIContextualAction(style: .normal,
                                     title: clip.isPinned ? "إلغاء التثبيت" : "تثبيت") {
            [weak self] _, _, done in
            ClipStore.setPinned(id: clip.id, pinned: !clip.isPinned)
            self?.clips = ClipStore.allClips()
            self?.clipTable?.reloadData()
            done(true)
        }
        pin.backgroundColor = KBTheme.blue
        return UISwipeActionsConfiguration(actions: [delete, pin])
    }
}
