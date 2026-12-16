import AppKit

/// A single wing in global Accessibility coordinates, measured from the
/// upper-left of the primary display. Never infer occupancy from the cursor.
struct MenuBarOverlap: Equatable, Sendable {
    let side: MenuBarSide
    let region: CGRect

    init(side: MenuBarSide, bar: CGRect, primaryTop: CGFloat, cutout: CGFloat, width: CGFloat) {
        self.side = side
        region = CGRect(x: side == .left ? bar.midX - width / 2 : bar.midX + cutout / 2,
                        y: primaryTop - bar.maxY, width: max(0, (width - cutout) / 2), height: bar.height)
    }

    func covers(_ item: CGRect) -> Bool {
        let overlap = region.intersection(item)
        // Ignore fractional rounding, full-bar containers and hidden slots.
        return !overlap.isNull && overlap.width >= 2 && overlap.height >= 4
            && item.height <= region.height + 6 && item.width <= 300
    }

    func occupied(host: pid_t?, front: pid_t?) -> Bool {
        if host == nil, let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
            as? [[String: Any]] {
            for window in windows where window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)) {
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
                if covers(rect) { return true }
            }
        }
        guard AXIsProcessTrusted() else { return false }
        // On macOS 27 system items and third-party buttons share a host
        // window. Read only geometry and roles, never titles or contents.
        for pid in [host, front].compactMap({ $0 }) {
            if Task.isCancelled { return false }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.06)
            if pid == host, let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] {
                for window in windows where containsItem(window, depth: 0) { return true }
            }
            let key = pid == host ? kAXExtrasMenuBarAttribute : kAXMenuBarAttribute
            if let value = attribute(app, key), CFGetTypeID(value) == AXUIElementGetTypeID(),
               containsItem(value as! AXUIElement, depth: 0) { return true }
        }
        return false
    }

    private func containsItem(_ element: AXUIElement, depth: Int) -> Bool {
        guard depth < 7, !Task.isCancelled else { return false }
        if let rect = frame(element), !rect.isEmpty {
            guard region.intersects(rect) else { return false }
            if let role = attribute(element, kAXRoleAttribute) as? String,
               role == kAXMenuBarItemRole || role == kAXButtonRole {
                return covers(rect)
            }
        }
        let children = attribute(element, kAXVisibleChildrenAttribute) as? [AXUIElement]
            ?? attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        return children.contains { containsItem($0, depth: depth + 1) }
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        var rect = CGRect.zero
        if let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID(),
           AXValueGetValue(value as! AXValue, .cgRect, &rect) { return rect }
        guard let position = attribute(element, kAXPositionAttribute),
              let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &rect.size) else { return nil }
        return rect
    }
}
