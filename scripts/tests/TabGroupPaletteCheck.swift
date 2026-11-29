// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Components/Sidebar/SpaceSection/TabGroupPalette.swift scripts/tests/TabGroupPaletteCheck.swift -o /tmp/tgp && /tmp/tgp

@main
struct TabGroupPaletteCheck {
    static func main() {
        let names = ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"]
        let light = names.map { TabGroupPalette.hex($0, dark: false) }
        let dark = names.map { TabGroupPalette.hex($0, dark: true) }
        // Every one of Chrome's nine colors is its own, in each appearance, and differs between them.
        precondition(Set(light).count == names.count, "light colors collide: \(light)")
        precondition(Set(dark).count == names.count, "dark colors collide: \(dark)")
        for (name, (l, d)) in zip(names, zip(light, dark)) {
            precondition(l != d, "\(name) has one value for both appearances")
            precondition(l.count == 7 && l.hasPrefix("#") && d.count == 7 && d.hasPrefix("#"), "\(name): \(l) \(d)")
        }
        precondition(TabGroupPalette.hex("orange", dark: false) == "#FA903E")
        precondition(TabGroupPalette.hex("orange", dark: true) == "#FCAD70")
        // A name Chrome does not have draws as grey.
        for unknown in ["", "magenta", "Orange", "grey "] {
            precondition(TabGroupPalette.hex(unknown, dark: false) == TabGroupPalette.hex("grey", dark: false), unknown)
            precondition(TabGroupPalette.hex(unknown, dark: true) == TabGroupPalette.hex("grey", dark: true), unknown)
        }
        print("TabGroupPaletteCheck passed")
    }
}
