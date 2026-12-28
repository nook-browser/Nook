// Licensed under GPL-3.0. See LICENSE.
// Run against a Debug build: python3 scripts/tests/PaletteSearchSourceCheck.py <derived-data>

import Foundation
import NookSettings
@testable import Nook

private struct Provider: AIProviderProtocol {
    let reply: String

    func sendMessage(messages: [AIMessage], model: String, config: AIGenerationConfig,
                     tools: [AIToolDefinition], onStream: @escaping @Sendable (String) -> Void) async throws -> AIResponse {
        precondition(model == "fixture" && tools.isEmpty && !config.webSearchEnabled)
        precondition(messages.map(\.role) == [.system, .user])
        precondition(messages.last?.content == "that PR about staging approvals")
        return AIResponse(content: reply)
    }
}

@main
struct PaletteRefinementCheck {
    private static func checkSearchModel() throws {
        let chat = AIProviderConfig(id: "chat", displayName: "Chat", providerType: .ollama)
        let search = AIProviderConfig(id: "search", displayName: "Search", providerType: .ollama)
        let models = [chat, search].map { AIModelConfig(id: "same-id", displayName: $0.displayName, providerId: $0.id) }
        let old = AIConfiguration(providers: [chat, search], models: models, activeProviderId: chat.id, activeModelId: "same-id")
        var config = try JSONDecoder().decode(AIConfiguration.self, from: JSONEncoder().encode(old))
        precondition(config.searchModel?.providerId == chat.id)
        config.activeProviderId = "no-model-provider"
        precondition(config.searchModel == nil, "Search must not reuse a model ID from another provider")
        config.activeProviderId = chat.id
        config.useSeparateSearchModel = true
        precondition(config.searchModel == nil)
        config.searchModelOverride = .init(providerId: search.id, modelId: "same-id")
        config = try JSONDecoder().decode(AIConfiguration.self, from: JSONEncoder().encode(config))
        precondition(config.searchModel?.providerId == search.id && config.activeProviderId == chat.id)
        config.models.removeLast()
        precondition(config.searchModel == nil)
        config.useSeparateSearchModel = false
        precondition(config.searchModel?.providerId == chat.id)
        print("Search model selection checks passed")
    }

    @MainActor
    private static func checkLegacyModelMigration() throws {
        let id = "nook-palette-check-" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let configURL = folder.appendingPathComponent("ai_config.json")
        let defaults = UserDefaults(suiteName: id)!
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }

        defaults.set("ollama", forKey: "settings.aiProvider")
        defaults.set("legacy-model", forKey: "settings.ollamaModel")
        let selection = AIConfiguration.ModelSelection(providerId: "ollama", modelId: "legacy-model")
        let migrated = AIConfigService(configURL: configURL, defaults: defaults)
        precondition(migrated.config.searchModel == selection, "A legacy model must remain available for lookup")

        // Also simulate upgrading an already-migrated config with no model entry.
        var oldConfig = migrated.config
        oldConfig.models.removeAll { $0.providerId == "ollama" }
        try JSONEncoder().encode(oldConfig).write(to: configURL)
        let upgraded = AIConfigService(configURL: configURL, defaults: defaults)
        precondition(upgraded.config.searchModel == selection, "Previously migrated configs must recover their model")
        precondition(AIConfigService(configURL: configURL, defaults: defaults).models.filter { $0.providerId == "ollama" }.count == 1,
                     "The recovered model must persist without duplication")
        print("Legacy search model migration checks passed")
    }

    static func main() async throws {
        try checkSearchModel()
        try await MainActor.run { try checkLegacyModelMigration() }
        precondition(PaletteCalculator.result(for: "2+2=") == "4")
        precondition(PaletteCalculator.result(for: "2 + 3 × (4 − 1)") == "11")
        precondition(PaletteCalculator.result(for: "-12 / 3 / 2=") == "-2")
        precondition(PaletteCalculator.result(for: "1/0=") == nil)
        precondition(PaletteCalculator.result(for: "2+2==") == nil)
        precondition(PaletteCalculator.result(for: "staging approvals") == nil)
        precondition(PaletteCalculator.result(for: "12345") == nil)
        // Review follow-up: dates and phone numbers stay searchable without an explicit "=".
        precondition(PaletteCalculator.result(for: "2026-12-28") == nil)
        precondition(PaletteCalculator.result(for: "1-800-555-1234") == nil)
        precondition(PaletteCalculator.result(for: "2026-12-28=") == "1986")
        precondition(PaletteCalculator.result(for: "2-3") == "-1")
        // Review follow-up: rounded integer results are rejected instead of copied.
        precondition(PaletteCalculator.result(for: "999999999*999999999=") == nil)
        precondition(PaletteCalculator.result(for: "9007199254740991+0=") == nil)
        precondition(PaletteCalculator.result(for: "9007199254740993-9007199254740992=") == nil)
        precondition(PaletteCalculator.result(for: "1000000*1000000=") == "1000000000000")
        // Review follow-up: fractional results the 15-significant-digit format would round.
        precondition(PaletteCalculator.result(for: "0.12345678901234567+0=") == nil)
        precondition(PaletteCalculator.result(for: "123456789012.123456+0=") == nil)
        // The decimal separator follows the machine locale ("0,3" under da_DK); normalizing
        // keeps this regression honest on any locale.
        precondition((PaletteCalculator.result(for: "0.1+0.2=") ?? "").replacingOccurrences(of: ",", with: ".") == "0.3")
        print("Palette calculator checks passed")

        let query = "that PR about staging approvals"
        func model(_ reply: String) -> ProviderLookupModel {
            ProviderLookupModel(provider: Provider(reply: reply), model: "fixture",
                                config: AIGenerationConfig(webSearchEnabled: true))
        }
        let terms = try await model(#"{"terms":"  staging   approvals  "}"#).browsingSearchTerms(for: query)
        precondition(terms == "staging approvals")
        let empty = try await model(#"{"terms":" "}"#).browsingSearchTerms(for: query)
        precondition(empty.isEmpty)
        let long = try await model(#"{"terms":"one two three four five six seven eight nine"}"#).browsingSearchTerms(for: query)
        precondition(long == "one two three four five six seven eight")
        do {
            _ = try await model("not JSON").browsingSearchTerms(for: query)
            preconditionFailure("Malformed provider output must not become a search query")
        } catch { }
        print("Palette refinement checks passed")
    }
}
