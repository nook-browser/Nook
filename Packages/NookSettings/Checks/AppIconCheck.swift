// Licensed under GPL-3.0. See LICENSE.
//
//  AppIconCheck.swift
//  Nook
//
//  Every app icon choice has its drawing and its rendered image, and none is left over:
//
//    swiftc Packages/NookSettings/Sources/NookSettings/AppIcon.swift \
//           Packages/NookSettings/Checks/AppIconCheck.swift -o /tmp/app-icon-check && /tmp/app-icon-check
//

import Foundation

@main
struct AppIconCheck {
    static func main() throws {
        func names(_ folder: String, _ ext: String) throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder)
                .filter { $0.hasSuffix(ext) }.map { String($0.dropLast(ext.count)) })
        }
        let images = Set(AppIcon.allCases.compactMap(\.resourceName))
        let rendered = try names("Nook/AppIcons", ".png"), drawn = try names("scripts/app-icons", ".svg")
        precondition(rendered == images)
        precondition(drawn == Set(images.map { String($0.dropFirst("AppIcon-".count)) }))
        precondition(AppIcon.classic.resourceName == nil)
        precondition(AppIcon.windowSeat.displayName == "Window Seat")
        print("AppIconCheck passed: \(images.count) icons")
    }
}
