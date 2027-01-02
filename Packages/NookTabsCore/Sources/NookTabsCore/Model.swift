// Licensed under GPL-3.0. See LICENSE.
import Foundation

/// A space: one login context (its own website data store), one favorites grid, one pinned
/// section and one tabs section. There is no separate profile record.
public struct SpaceRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var icon: String
    public var accentHex: String
    public var order: OrderKey
    public var modifiedAt: Date
    public var deletedAt: Date?
    /// The website data store this space uses when it shares another space's logins; nil means
    /// its own, keyed by `id`. May name a deleted space, whose store lives on for the others.
    public var dataStoreID: UUID?
    /// The name of the profile (data store) this space is in; see `TabTree.profiles`.
    public var profileName: String?
    /// The chrome theme from Edit Theme Color; nil draws the plain `accentHex` gradient.
    /// An older build drops it on save and the space falls back to that gradient.
    public var theme: SpaceTheme?

    public init(id: UUID = UUID(), name: String, icon: String, accentHex: String, order: OrderKey, modifiedAt: Date = Date(), deletedAt: Date? = nil, dataStoreID: UUID? = nil, profileName: String? = nil, theme: SpaceTheme? = nil) {
        self.theme = theme
        self.id = id
        self.dataStoreID = dataStoreID
        self.profileName = profileName
        self.name = name
        self.icon = icon
        self.accentHex = accentHex
        self.order = order
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
    }
}

/// Where an item sits. Sections (favorites, pinned, tabs) are parent values with no record.
public enum Parent: Codable, Hashable, Sendable {
    case favorites(spaceID: UUID)
    case pinned(spaceID: UUID)
    case tabs(spaceID: UUID)
    case folder(itemID: UUID)

    public var isSection: Bool {
        if case .folder = self { return false }
        return true
    }

    /// The space a section belongs to; nil for a folder.
    public var spaceID: UUID? {
        switch self {
        case .favorites(let id), .pinned(let id), .tabs(let id): return id
        case .folder: return nil
        }
    }
}

public enum ItemKind: Codable, Hashable, Sendable {
    /// `url` is the home URL in the synced scope and the last committed URL in the device scope.
    case tab(url: URL, pageTitle: String)
    case folder
}

/// What fills a live folder. A struct, so a source a newer build adds still decodes here.
public struct LiveSource: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The person's open pull requests on github.com.
    public static let githubPulls = LiveSource(rawValue: "githubPulls")
    /// Open issues assigned to the person on github.com.
    public static let githubIssues = LiveSource(rawValue: "githubIssues")
    /// Unread github.com notification threads.
    public static let githubNotifications = LiveSource(rawValue: "githubNotifications")
    /// The person's incomplete Asana tasks.
    public static let asanaTasks = LiveSource(rawValue: "asanaTasks")

    /// An RSS or Atom feed, stored as "feed:<absolute url>".
    public static func feed(_ url: URL) -> LiveSource { LiveSource(rawValue: "feed:" + url.absoluteString) }

    public var feedURL: URL? {
        guard rawValue.hasPrefix("feed:"), let url = URL(string: String(rawValue.dropFirst(5))),
              url.scheme == "http" || url.scheme == "https", url.host != nil else { return nil }
        return url
    }
}

public struct Item: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var parent: Parent
    public var order: OrderKey
    public var kind: ItemKind
    public var customTitle: String?
    public var modifiedAt: Date
    public var deletedAt: Date?
    /// Set on a folder whose tabs follow a source (`reconcileLive`).
    public var live: LiveSource?
    /// Device-only provenance for a temporary move made by repair, not the user.
    public struct RepairPlacement: Codable, Hashable, Sendable {
        let parent: Parent
        let order: OrderKey
    }
    public internal(set) var repairPlacement: RepairPlacement?

    public init(id: UUID = UUID(), parent: Parent, order: OrderKey, kind: ItemKind, customTitle: String? = nil, modifiedAt: Date = Date(), deletedAt: Date? = nil, live: LiveSource? = nil) {
        self.id = id
        self.parent = parent
        self.order = order
        self.kind = kind
        self.customTitle = customTitle
        self.live = live
        self.modifiedAt = modifiedAt
        self.deletedAt = deletedAt
    }

    public var isFolder: Bool {
        if case .folder = kind { return true }
        return false
    }

    public var url: URL? {
        if case .tab(let url, _) = kind { return url }
        return nil
    }

    public var pageTitle: String? {
        if case .tab(_, let title) = kind { return title }
        return nil
    }

    /// Custom title when set, else the page title (tabs) or empty (folders).
    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return pageTitle ?? ""
    }
}

/// Synced items travel with the space's data; device items stay on this Mac.
public enum Scope: Hashable, Sendable {
    case synced
    case device
}

/// The two sidebar sections of a space.
public enum SidebarSection: String, Codable, Hashable, Sendable {
    case pinned
    case tabs

    public func parent(in spaceID: UUID) -> Parent {
        switch self {
        case .pinned: return .pinned(spaceID: spaceID)
        case .tabs: return .tabs(spaceID: spaceID)
        }
    }
}

public struct Row: Hashable, Sendable, Identifiable {
    public let item: Item
    /// Number of folders and parent tabs the item sits inside.
    public let depth: Int
    public let section: SidebarSection
    /// A tab with children, which the sidebar draws with a disclosure chevron.
    public let hasChildren: Bool
    public var id: UUID { item.id }
}

public enum TreeError: Error, Equatable, Sendable {
    case missingItem
    case missingParent
    case missingSpace
    case cycle
    case tooDeep
    case folderInFavorites
    /// A tab's children are tabs.
    case folderInTab
    /// Only a tab in the Tabs section holds children.
    case childOutsideTabs
    case notATab
    case lastSpace
}
