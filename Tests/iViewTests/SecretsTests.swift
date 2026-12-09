import Testing
import Foundation
@testable import iView

extension DataFolderTests {
@MainActor @Suite struct SecretsTests {
    @Test func keysRoundTripTrimmedAndOwnerOnly() throws {
        useFreshDataDir()
        #expect(Secrets.get(.anthropic) == nil)
        Secrets.set(.anthropic, "  sk-test \n")
        Secrets.set(.deepgram, "dg-test")
        #expect(Secrets.get(.anthropic) == "sk-test" && Secrets.get(.deepgram) == "dg-test")
        let mode = try FileManager.default.attributesOfItem(atPath: Secrets.fileURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        Secrets.set(.anthropic, "   ")
        #expect(Secrets.get(.anthropic) == nil && Secrets.get(.deepgram) == "dg-test")
        #expect(!LLMService.hasKey(.anthropic) && LLMService.hasKey(.ollama))
        let names = try FileManager.default.contentsOfDirectory(atPath: Store.root.path)
        #expect(names.filter { $0.hasPrefix(".secrets-") }.isEmpty) // no temp files left behind
    }

    @Test func damagedEntryIsBackedUpAndOtherKeysSurviveAnEdit() throws {
        useFreshDataDir()
        let original = Data(#"{"keys":{"openai":"valid","deepgram":null}}"#.utf8)
        try original.write(to: Secrets.fileURL)
        Secrets.set(.gemini, "new")
        #expect(Secrets.get(.openai) == "valid" && Secrets.get(.gemini) == "new")
        let files = try FileManager.default.contentsOfDirectory(at: Store.root, includingPropertiesForKeys: nil)
        let backup = try #require(files.first { $0.lastPathComponent.hasPrefix("secrets.json.unreadable-") })
        #expect(try Data(contentsOf: backup) == original)
    }

    @Test func seesKeysWrittenByAnotherProcess() throws {
        useFreshDataDir()
        Secrets.set(.openai, "old")
        #expect(Secrets.get(.openai) == "old")
        // Another process (the app vs. the MCP server) rewrites the file.
        let other = SecretsFile(keys: ["openai": "new"], keychainImported: true)
        try Store.encoder.encode(other).write(to: Secrets.fileURL)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: Secrets.fileURL.path)
        #expect(Secrets.get(.openai) == "new")
    }

    @Test func unreadableFileIsMovedAsideNotOverwritten() throws {
        useFreshDataDir()
        try Data("{ not json".utf8).write(to: Secrets.fileURL)
        #expect(Secrets.get(.openai) == nil)
        Secrets.set(.openai, "sk-new")
        #expect(Secrets.get(.openai) == "sk-new")
        let names = try FileManager.default.contentsOfDirectory(atPath: Store.root.path)
        let aside = try #require(names.first { $0.hasPrefix("secrets.json.unreadable-") })
        #expect(try String(contentsOf: Store.root.appendingPathComponent(aside), encoding: .utf8) == "{ not json")
    }

    @Test func removeAllClearsKeysAndMarksTheImportDone() {
        useFreshDataDir()
        Secrets.set(.openai, "sk-x")
        Store.deleteAll()
        Secrets.removeAll()
        #expect(Secrets.get(.openai) == nil)
        #expect(Secrets.read().keychainImported)
    }

    @Test func importNeverTouchesTheKeychainOutsideTheRealDataFolder() {
        useFreshDataDir()
        #expect(!Store.isStandardRoot)
        Secrets.importFromKeychainOnce()
        #expect(!FileManager.default.fileExists(atPath: Secrets.fileURL.path))
    }

    @Test func unreadableSecretsFilePreservesOriginalDataWithoutMovingOnRead() throws {
        useFreshDataDir()
        try Data("{ bad json".utf8).write(to: Secrets.fileURL)
        #expect(Secrets.read().keys.isEmpty)
        #expect(try String(contentsOf: Secrets.fileURL, encoding: .utf8) == "{ bad json")
        let files = try FileManager.default.contentsOfDirectory(atPath: Store.root.path)
        #expect(files.filter { $0.hasPrefix("secrets.json.unreadable-") }.isEmpty)
    }

    @Test func storeRootUsesOwnerOnlyPermissions() throws {
        useFreshDataDir()
        let mode = try FileManager.default.attributesOfItem(atPath: Store.root.path)[.posixPermissions] as? Int
        Store.deleteAll()
        let modeAfterReset = try FileManager.default.attributesOfItem(atPath: Store.root.path)[.posixPermissions] as? Int
        #expect(mode == 0o755 || mode == 0o700)
        #expect(modeAfterReset == 0o700)
    }
}
}

extension CompatibilityTests {
    @Test func secretsFileDecodesTolerantly() throws {
        #expect(try decode(SecretsFile.self, "{}") == SecretsFile())
        let f = try decode(SecretsFile.self, #"{"keys":{"openai":"k","futureProvider":"f"},"keychainImported":"yes","future":1}"#)
        #expect(f.keys == ["openai": "k", "futureProvider": "f"] && !f.keychainImported)
    }
}
