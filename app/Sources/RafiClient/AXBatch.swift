import ApplicationServices

/// Several attributes of one element in one request to the app. Asked one by
/// one, each costs a round trip, and a window has hundreds of elements.
extension AXNode {
    func values(_ names: [String]) -> [String: CFTypeRef] {
        var raw: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw)
        if status == .cannotComplete || status == .invalidUIElement { return [:] }  // busy or gone
        guard status == .success, let found = raw as? [CFTypeRef], found.count == names.count else {
            return names.reduce(into: [:]) { $0[$1] = attr($1) }
        }
        return zip(names, found).reduce(into: [:]) { if !Self.isMissing($1.1) { $0[$1.0] = $1.1 } }
    }

    /// An attribute the element does not have comes back as an error value.
    private static func isMissing(_ value: CFTypeRef) -> Bool {
        CFGetTypeID(value) == CFNullGetTypeID()
            || CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }

    static func text(_ value: CFTypeRef?) -> String {
        (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
    }

    static func rect(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: origin, size: extent)
    }

    /// What the walk needs of every element. Never a value: the element may
    /// turn out to be a password field.
    struct Outline {
        let role, subrole, title, label: String
        let frame: CGRect?
        let children: [AXNode]
    }

    var outline: Outline {
        let v = values([kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                        kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
        return Outline(role: Self.text(v[kAXRoleAttribute]), subrole: Self.text(v[kAXSubroleAttribute]),
                       title: Self.text(v[kAXTitleAttribute]), label: Self.text(v[kAXDescriptionAttribute]),
                       frame: Self.rect(position: v[kAXPositionAttribute], size: v[kAXSizeAttribute]),
                       children: (v[kAXChildrenAttribute] as? [AXUIElement] ?? []).map(AXNode.init))
    }

    /// The rest of what a listed element shows. Only for one that is known
    /// not to be a password field.
    struct Details { let id, placeholder, help, value: String }

    var details: Details {
        let v = values([kAXIdentifierAttribute, "AXPlaceholderValue", kAXHelpAttribute, kAXValueAttribute])
        return Details(id: Self.text(v[kAXIdentifierAttribute]), placeholder: Self.text(v["AXPlaceholderValue"]),
                       help: Self.text(v[kAXHelpAttribute]), value: Self.text(v[kAXValueAttribute]))
    }
}
