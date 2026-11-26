import Foundation

/// Persisted local-only semantic embedding settings for the Knowledge Library.
/// Restricts network providers to loopback endpoints and local file paths only.
public struct KnowledgeLocalEmbeddingConfiguration: Codable, Equatable, Sendable {
  public static let userDefaultsKey = "knowledgeLocalEmbeddingConfigurationV1"

  public var loopbackEnabled: Bool
  public var loopbackBaseURL: String
  public var loopbackModelName: String
  public var loopbackDimension: Int
  public var loopbackQueryInstruction: String
  public var coreMLEnabled: Bool
  public var coreMLModelPath: String
  public var coreMLDimension: Int
  public var coreMLQueryInstruction: String

  public init(
    loopbackEnabled: Bool = false,
    loopbackBaseURL: String = "http://127.0.0.1:11434/v1",
    loopbackModelName: String = "bge-m3",
    loopbackDimension: Int = 1024,
    loopbackQueryInstruction: String = "",
    coreMLEnabled: Bool = false,
    coreMLModelPath: String = "",
    coreMLDimension: Int = 384,
    coreMLQueryInstruction: String = ""
  ) {
    self.loopbackEnabled = loopbackEnabled
    self.loopbackBaseURL = loopbackBaseURL
    self.loopbackModelName = loopbackModelName
    self.loopbackDimension = max(1, loopbackDimension)
    self.loopbackQueryInstruction = loopbackQueryInstruction
    self.coreMLEnabled = coreMLEnabled
    self.coreMLModelPath = coreMLModelPath
    self.coreMLDimension = max(1, coreMLDimension)
    self.coreMLQueryInstruction = coreMLQueryInstruction
  }

  public static func load(from defaults: UserDefaults = .standard) -> Self {
    guard let data = defaults.data(forKey: userDefaultsKey) else { return Self() }
    do {
      return try JSONDecoder().decode(Self.self, from: data)
    } catch {
      return Self()
    }
  }

  public func save(to defaults: UserDefaults = .standard) {
    do {
      let data = try JSONEncoder().encode(self)
      defaults.set(data, forKey: Self.userDefaultsKey)
    } catch {}
  }

  package func makeProviders(
    loopbackTransport: any LocalLoopbackEmbeddingTransport =
      URLSessionLocalLoopbackEmbeddingTransport()
  ) -> [any KnowledgeSemanticEmbeddingProvider] {
    var providers: [any KnowledgeSemanticEmbeddingProvider] = []
    if loopbackEnabled,
      let loopback = LocalLoopbackEmbeddingProvider(
        baseURLString: loopbackBaseURL,
        modelName: loopbackModelName,
        dimension: loopbackDimension,
        queryInstruction: loopbackQueryInstruction,
        transport: loopbackTransport
      )
    {
      providers.append(loopback)
    }
    if coreMLEnabled {
      let trimmedPath = coreMLModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedPath.isEmpty {
        let modelURL = URL(fileURLWithPath: trimmedPath, isDirectory: true)
        let coreML = CoreMLTextEmbeddingProvider(
          modelDirectoryURL: modelURL,
          dimension: coreMLDimension,
          queryInstruction: coreMLQueryInstruction
        )
        providers.append(coreML)
      }
    }
    return providers
  }

  public var activeSummary: String {
    var parts: [String] = []
    if loopbackEnabled,
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: loopbackBaseURL) != nil,
      !loopbackModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      parts.append("Loopback (\(loopbackModelName))")
    }
    if coreMLEnabled, !coreMLModelPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      parts.append("CoreML (\(URL(fileURLWithPath: coreMLModelPath).lastPathComponent))")
    }
    return parts.isEmpty ? "Built-in Local" : parts.joined(separator: " + ")
  }
}
