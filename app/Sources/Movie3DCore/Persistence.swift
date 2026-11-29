import Foundation

public struct PersistedState: Codable {
    public var settings: AppSettings
    public var jobs: [Job]
    public var presets: [Preset]

    public init(settings: AppSettings = AppSettings(),
                jobs: [Job] = [],
                presets: [Preset] = Preset.builtins) {
        self.settings = settings
        self.jobs = jobs
        self.presets = presets
    }
}

public final class StateStore {
    public let supportDir: URL
    public let logsDir: URL
    public let tmpDir: URL
    public let stateURL: URL

    public init(supportDir: URL? = nil) {
        let base = supportDir ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Movie3D Studio", isDirectory: true)
        self.supportDir = base
        self.logsDir = base.appendingPathComponent("logs", isDirectory: true)
        self.tmpDir = base.appendingPathComponent("tmp", isDirectory: true)
        self.stateURL = base.appendingPathComponent("state.json")
        for dir in [base, logsDir, tmpDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public func logURL(jobID: UUID) -> URL {
        logsDir.appendingPathComponent(jobID.uuidString + ".log")
    }

    public func jobJSONURL(jobID: UUID) -> URL {
        tmpDir.appendingPathComponent("job-" + jobID.uuidString + ".json")
    }

    public func load() -> PersistedState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else {
            return PersistedState()
        }
        do {
            let data = try Data(contentsOf: stateURL)
            var state = try JSONDecoder().decode(PersistedState.self, from: data)
            state.presets = Self.mergeBuiltins(state.presets)
            if !state.presets.contains(where: { $0.id == state.settings.defaultPresetID }) {
                state.settings.defaultPresetID = "standard"
            }
            return state
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = stateURL.deletingLastPathComponent()
                .appendingPathComponent("state.corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: stateURL, to: backup)
            NSLog("Movie3D: state decode failed, backed up to \(backup.path): \(error)")
            return PersistedState()
        }
    }

    public func save(_ state: PersistedState) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            let tmp = stateURL.appendingPathExtension("tmp")
            try data.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(stateURL, withItemAt: tmp)
        } catch {
            NSLog("Movie3D: failed to save state: \(error)")
        }
    }

    public func pruneLogs(keep: Int = 60) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for file in sorted.dropFirst(keep) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func mergeBuiltins(_ presets: [Preset]) -> [Preset] {
        var result: [Preset] = []
        let builtinIDs = Set(Preset.builtins.map(\.id))
        for builtin in Preset.builtins {
            if let existing = presets.first(where: { $0.id == builtin.id && $0.builtin }) {
                // keep user-edited builtin? builtins are code-owned; replace options
                var p = installedCopy(builtin)
                p.name = existing.name
                result.append(p)
            } else {
                result.append(builtin)
            }
        }
        result += presets.filter { !$0.builtin && !builtinIDs.contains($0.id) }
        return result
    }

    private static func installedCopy(_ preset: Preset) -> Preset {
        // value copy so callers cannot mutate the static list
        Preset(id: preset.id, name: preset.name, builtin: true, options: preset.options)
    }
}
