@_exported import MacCompat

// Only what the shared state of the setup window needs: it says that it changed, and Hover's own views are drawn again.

public protocol ObservableObject: AnyObject {}

/// Tells its object's watchers after each change.
@propertyWrapper public struct Published<Value> {
    private var value: Value
    public init(wrappedValue: Value) { value = wrappedValue }
    @available(*, unavailable, message: "only in a class") public var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }
    public static subscript<Holder: ObservableObject>(
        _enclosingInstance holder: Holder, wrapped _: ReferenceWritableKeyPath<Holder, Value>, storage path: ReferenceWritableKeyPath<Holder, Self>
    ) -> Value {
        get { holder[keyPath: path].value }
        set {
            holder[keyPath: path].value = newValue
            Watchers.changed(holder)
        }
    }
}

public enum Watchers {
    nonisolated(unsafe) private static var all: [ObjectIdentifier: () -> Void] = [:]
    /// One for each object, on the main thread as the changes are.
    @MainActor public static func watch(_ object: ObservableObject, _ body: @escaping () -> Void) { all[ObjectIdentifier(object)] = body }
    static func changed(_ object: ObservableObject) { all[ObjectIdentifier(object)]?() }
}

public struct Animation: Sendable {
    public static func timingCurve(_ a: Double, _ b: Double, _ c: Double, _ d: Double, duration: Double) -> Animation { Animation() }
}
@discardableResult public func withAnimation<Result>(_ animation: Animation?, _ body: () throws -> Result) rethrows -> Result { try body() }
