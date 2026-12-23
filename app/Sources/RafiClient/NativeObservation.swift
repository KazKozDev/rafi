import AppKit
import ApplicationServices

/// Owned by the session on the main run loop. Notifications only invalidate
/// observations. They never imply that the requested operation succeeded.
final class NativeObservation {
    private var observer: AXObserver?
    private(set) var pid: pid_t?
    private var pending = false
    private var generation = 0
    var changed: (() -> Void)?

    deinit { detach() }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        pending = false
        generation += 1
    }

    func bind(_ next: pid_t?) {
        guard next != pid else { return }
        detach()
        pid = next
        guard let next else { return }
        var result: AXObserver?
        guard AXObserverCreate(next, { _, _, _, context in
            guard let context else { return }
            Unmanaged<NativeObservation>.fromOpaque(context).takeUnretainedValue().invalidate()
        }, &result) == .success, let result else { return }
        observer = result
        // Register off the UI thread. The source is attached only if this
        // session still owns it, so late registrations cannot call back.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let root = AXUIElementCreateApplication(next)
            AXUIElementSetMessagingTimeout(root, 0.15)
            for name in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                         kAXWindowCreatedNotification, kAXUIElementDestroyedNotification,
                         kAXSheetCreatedNotification, kAXValueChangedNotification] {
                AXObserverAddNotification(result, root, name as CFString, Unmanaged.passUnretained(self).toOpaque())
            }
            DispatchQueue.main.async {
                guard self.observer === result else { return }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(result), .commonModes)
            }
        }
    }

    func invalidate() {
        guard !pending else { return }
        pending = true
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(65)) { [weak self] in
            guard let self, self.generation == token else { return }
            self.pending = false
            self.changed?()
        }
    }
}

enum MenuHints {
    // No arbitrary titles, submenus, recent files or history.
    private static let titles: Set<String> = [
        "New", "New Document", "Open", "Save", "Save As", "Close", "Export", "Undo", "Redo",
        "Cut", "Copy", "Paste", "Select All", "Find", "Zoom In", "Zoom Out", "Actual Size",
        "Создать", "Открыть", "Сохранить", "Сохранить как", "Закрыть", "Отменить",
        "Повторить", "Вырезать", "Копировать", "Вставить", "Выделить все", "Найти",
    ]

    static func hint(title: String, key: String, modifiers: Int, enabled: Bool) -> String? {
        let name = title.trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        guard enabled, titles.contains(name), (0...7).contains(modifiers),
              key.utf8.count == 1, "abcdefghijklmnopqrstuvwxyz0123456789-=".contains(key.lowercased()) else { return nil }
        var chord = ["cmd"]
        if modifiers & 1 != 0 { chord.append("shift") }
        if modifiers & 2 != 0 { chord.append("alt") }
        if modifiers & 4 != 0 { chord.append("ctrl") }
        return name + "=" + (chord + [key.lowercased()]).joined(separator: "+")
    }

    static func read(pid: pid_t) -> [String] {
        let root = AXNode.application(pid: pid)
        guard let bar = root.node(kAXMenuBarAttribute) else { return [] }
        var hints = [String]()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        for group in bar.children.prefix(12) where ["File", "Edit", "View", "Файл", "Правка", "Вид", "Редактирование"].contains(group.title) {
            guard let menu = group.children.first, menu.role == "AXMenu" else { continue }
            for item in menu.children.prefix(48) {
                guard ProcessInfo.processInfo.systemUptime < deadline, hints.count < 16 else { return hints }
                guard let key = item.string(kAXMenuItemCmdCharAttribute), !key.isEmpty,
                      let flags = item.attr(kAXMenuItemCmdModifiersAttribute) as? NSNumber,
                      let hint = hint(title: item.title, key: key, modifiers: flags.intValue,
                                      enabled: item.attr(kAXEnabledAttribute) as? Bool == true) else { continue }
                hints.append(hint)
            }
        }
        return hints
    }
}
