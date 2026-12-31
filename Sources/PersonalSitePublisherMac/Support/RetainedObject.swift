import SwiftUI

/// Keep the model for the lifetime of its view identity. Only feature views
/// subscribe to model updates, so a reader action doesn't redraw the window.
@MainActor
@propertyWrapper
struct RetainedObject<Model: ObservableObject>: DynamicProperty {
  private final class Storage: ObservableObject {
    let model: Model
    init(_ model: Model) { self.model = model }
  }

  @StateObject private var storage: Storage

  init(wrappedValue makeModel: @autoclosure @escaping @MainActor () -> Model) {
    _storage = StateObject(wrappedValue: Storage(makeModel()))
  }

  var wrappedValue: Model { storage.model }
}
