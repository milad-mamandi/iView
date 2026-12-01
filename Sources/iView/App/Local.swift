import SwiftUI

/// Drop-in replacement for `@State`.
///
/// In the macOS 27 SDK `@State` is a compiler macro whose plugin ships only with full Xcode,
/// so it fails to build with just the Command Line Tools. This wrapper holds a plain
/// `State` value; SwiftUI finds it through `DynamicProperty` and gives identical behavior.
@propertyWrapper
struct Local<Value>: DynamicProperty {
    private let storage: State<Value>

    init(wrappedValue: Value) { storage = State(initialValue: wrappedValue) }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}
