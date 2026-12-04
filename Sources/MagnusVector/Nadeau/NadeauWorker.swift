import AppKit
import UniformTypeIdentifiers

@MainActor
final class NadeauWorker: ObservableObject {
    @Published private(set) var busy = false
    @Published var status = ""
    @Published var error: String?
    private var task: Task<Void, Never>?

    func perform(_ label: String, _ operation: @escaping @MainActor (URL) async throws -> Void) {
        guard !busy else { return }
        busy = true; error = nil; status = label
        task = Task {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("magdobe-nadeau-\(UUID().uuidString)", isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: folder)
                busy = false; task = nil
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                try await operation(folder)
                if status == label { status = "" }
            } catch is CancellationError { status = "Cancelled." }
            catch { self.error = error.localizedDescription; status = "" }
        }
    }

    func cancel() { task?.cancel() }

    func run(_ mode: String, folder: URL, request: [String: Any], connection: ProviderConnection? = nil) async throws {
        let payload = try JSONSerialization.data(withJSONObject: request)
        try payload.write(to: folder.appendingPathComponent("request.json"), options: .atomic)
        let isPrintExport = request["operation"] as? String == "press_pdf"
        if mode == "checks", try (isPrintExport || ArtworkRuntime.load().usesBundledHelper) {
            let checker = try ProductionCheckWorker().executableURL()
            let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
                               "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "LANG": "en_US.UTF-8", "PYTHONNOUSERSITE": "1"]
            let response = try await ProductionWorkerProcess().run(executable: checker,
                arguments: ["nadeau-checks", "--job", folder.path], environment: environment, timeout: 180)
            struct Status: Decodable { let ok: Bool; let error: String? }
            guard let status = try? JSONDecoder().decode(Status.self, from: response) else {
                throw ProductionCheckWorkerError.invalidResult
            }
            guard status.ok else { throw NadeauError.message(status.error ?? "PressCheck could not complete this operation.") }
            return
        }
        try await ArtworkWorker().run(mode: "nadeau-\(mode)", job: folder, connection: connection) { _ in }
        try Task.checkCancellation()
    }

    func read<T: Decodable>(_ type: T.Type, in folder: URL, file: String = "result.json") throws -> T {
        let data = try Data(contentsOf: folder.appendingPathComponent(file))
        return try JSONDecoder().decode(type, from: data)
    }

    static func openFile(types: [UTType] = [], extensions: Set<String> = []) async throws -> URL {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard await panel.begin() == .OK, let url = panel.url else { throw CancellationError() }
        if !extensions.isEmpty, !extensions.contains(url.pathExtension.lowercased()) {
            throw NadeauError.message("Choose a file with an extension in \(extensions.sorted().joined(separator: ", ")).")
        }
        return url
    }

    static func readFile(_ url: URL, size: Int = 40_000_000) throws -> Data {
        let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard properties.isRegularFile == true, let bytes = properties.fileSize, (1...size).contains(bytes) else {
            throw NadeauError.message("Choose a nonempty file under \(size / 1_000_000) MB.")
        }
        let data = try Data(contentsOf: url)
        guard (1...size).contains(data.count) else { throw NadeauError.source }
        return data
    }

    static func save(_ data: Data, name: String, type: UTType) async throws -> URL {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard await panel.begin() == .OK, let url = panel.url else { throw CancellationError() }
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
        return url
    }

    static func stageReferences(_ references: [NadeauReference], in folder: URL) throws -> [String] {
        try references.enumerated().map { index, reference in
            let path = folder.appendingPathComponent("reference-\(index).png")
            try reference.png.write(to: path)
            return path.path
        }
    }
}

struct NadeauPlanResult: Decodable {
    let designs: [NadeauPlan]
    let response: String
}

struct NadeauCheckResult: Decodable {
    struct Finding: Decodable, Hashable {
        let severity: String
        let message: String
    }
    struct Code: Decodable, Hashable {
        let page: Int
        let format: String
        let text: String
        let matches_expected: Bool?
    }
    struct Page: Decodable {
        let page: Int
        let trim_width_mm: Double
        let trim_height_mm: Double
        let bleed_mm: [Double]
        let color_spaces: [String]
    }

    let findings: [Finding]
    let codes: [Code]?
    let pages: [Page]?
}
