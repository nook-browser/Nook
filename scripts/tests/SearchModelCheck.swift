// Licensed under GPL-3.0. See LICENSE.
//
//  SearchModelCheck.swift
//  Nook
//
//  Which model Look It Up uses, and what an upgraded AI config keeps. The Keychain and Apple
//  Intelligence are stand-ins, so no real key is read.
//
//    S=Packages/NookSettings/Sources/NookSettings; O=${TMPDIR:-/tmp}/search-model-lib; mkdir -p $O
//    swiftc -parse-as-library -emit-module -emit-library -module-name NookSettings $S/AIModels.swift $S/MCPServerConfig.swift \
//           -emit-module-path $O/NookSettings.swiftmodule -Xlinker -install_name -Xlinker $O/libNookSettings.dylib -o $O/libNookSettings.dylib && \
//    swiftc -I $O -L $O -lNookSettings Nook/Managers/AIManager/AIConfigService.swift \
//           scripts/tests/SearchModelCheck.swift -o /tmp/search-model && /tmp/search-model
//

import Foundation
import NookSettings

enum SharedSupportFolder { static let name = "nook-search-model-check" }

@MainActor
enum AppleIntelligenceProvider {
    static let providerId = "apple-intelligence"
    static let modelId = "apple-on-device"
    static var isAvailable = false
}

final class AIKeychainStorage: @unchecked Sendable {
    static let shared = AIKeychainStorage()
    var keys: [String: String] = [:]
    var reads: [String] = []
    @discardableResult func saveAPIKey(_ key: String, for id: String) -> Bool { keys[id] = key; return true }
    @discardableResult func deleteAPIKey(for id: String) -> Bool { keys[id] = nil; return true }
}

extension AIProviderConfig {
    var apiKey: String {
        AIKeychainStorage.shared.reads.append(id)
        return AIKeychainStorage.shared.keys[id] ?? ""
    }
    init(displayName: String, providerType: AIProviderType, apiKey: String, baseURL: String?) {
        self.init(id: UUID().uuidString, displayName: displayName, providerType: providerType, baseURL: baseURL)
    }
}

@main
@MainActor
struct SearchModelCheck {
    static let suite = "nook-search-model-check-" + UUID().uuidString
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    static let url = folder.appendingPathComponent("ai_config.json")
    static let defaults = UserDefaults(suiteName: suite)!

    static func service(_ config: AIConfiguration? = nil) -> AIConfigService {
        if let config {
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try! JSONEncoder().encode(config).write(to: url)
        }
        return AIConfigService(configURL: url, defaults: defaults)
    }

    static func main() {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        migration()
        selection()
        print("search model checks passed")
    }

    /// A model chosen before models were listed is added once and stays the search model.
    static func migration() {
        defaults.set("ollama", forKey: "settings.aiProvider")
        defaults.set("legacy-model", forKey: "settings.ollamaModel")
        let legacy = AIConfiguration.ModelSelection(providerId: "ollama", modelId: "legacy-model")
        var old = service().config
        precondition(old.searchModel == legacy)
        old.models.removeAll { $0.providerId == "ollama" }
        precondition(service(old).config.searchModel == legacy)
        precondition(service().models.filter { $0.providerId == "ollama" }.count == 1)
    }

    static func selection() {
        let cloud = ["chat", "other", "search"].map { AIProviderConfig(id: $0, displayName: $0, providerType: .openRouter) }
        let models = ["chat", "search"].map { AIModelConfig(id: "same-id", displayName: $0, providerId: $0) }
            + [AIModelConfig(id: "other-model", displayName: "Other", providerId: "other")]
        AIKeychainStorage.shared.keys = ["chat": "k", "other": "k", "search": "k"]
        let base = AIConfiguration(providers: cloud, models: models, activeProviderId: "chat", activeModelId: "same-id")

        // Search follows chat until a separate model is chosen, and never falls back to chat's.
        let ai = service(base)
        precondition(ai.searchSelection?.provider.id == "chat")
        ai.useSeparateSearchModel = true
        precondition(ai.searchSelection == nil)
        ai.searchModelOverride = .init(providerId: "search", modelId: "same-id")
        AIKeychainStorage.shared.reads = []
        precondition(ai.searchSelection?.provider.id == "search")
        precondition(AIKeychainStorage.shared.reads == ["search"], "only the chosen provider's key is read")
        precondition(ai.activeModel?.providerId == "chat", "chat keeps its own model")
        precondition(service().searchSelection?.provider.id == "search", "the choice is saved")

        AIKeychainStorage.shared.keys["search"] = nil
        precondition(ai.searchSelection == nil, "no key, no search model")
        AIKeychainStorage.shared.keys["search"] = "k"
        ai.removeModel("same-id", providerId: "search")
        precondition(ai.searchSelection == nil, "a removed model is not used")
        precondition(ai.activeModel?.providerId == "chat", "removing it leaves chat's model of the same id")

        // The old Use button could leave one provider active with another's model.
        var mixed = base
        mixed.activeModelId = "other-model"
        let upgraded = service(mixed)
        precondition(upgraded.models.filter { $0.id == "other-model" }.map(\.providerId) == ["other"], "no invented entry")
        precondition(upgraded.searchSelection == nil)
        upgraded.setActiveModel("other-model", providerId: "other")
        precondition(upgraded.searchSelection?.provider.id == "other", "Use now switches the provider too")
    }
}
