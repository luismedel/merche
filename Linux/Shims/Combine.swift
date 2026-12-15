#if !canImport(Combine)
import Foundation
// The shared state classes only use ObservableObject, @Published and
// objectWillChange.send(). Linux has no Combine, so this provides that subset.
// The Linux interface subscribes with `objectWillChange.observe` and redraws.

/// Notifies observers before an object's published state changes.
final class ObjectWillChangePublisher: @unchecked Sendable {
    private var observers: [UUID: () -> Void] = [:]
    private let lock = NSLock()

    init() {}

    func send() {
        let current = lock.withLock { Array(observers.values) }
        for observer in current { observer() }
    }

    /// Calls `action` before every change. Keep the token to stay subscribed.
    func observe(_ action: @escaping () -> Void) -> ObservationToken {
        let id = UUID()
        lock.withLock { observers[id] = action }
        return ObservationToken { [weak self] in
            guard let self else { return }
            _ = self.lock.withLock { self.observers.removeValue(forKey: id) }
        }
    }
}

/// Ends an `observe` subscription when cancelled or released.
final class ObservationToken {
    private var cancellation: (() -> Void)?
    init(_ cancellation: @escaping () -> Void) { self.cancellation = cancellation }
    func cancel() { cancellation?(); cancellation = nil }
    deinit { cancel() }
}

protocol ObservableObject: AnyObject {
    var objectWillChange: ObjectWillChangePublisher { get }
}

// Swift has no stored properties in protocol extensions, so publishers live in a
// table. The weak owner detects a freed object whose address was reused.
private struct PublisherEntry {
    weak var owner: AnyObject?
    let publisher: ObjectWillChangePublisher
}
nonisolated(unsafe) private var publishers: [ObjectIdentifier: PublisherEntry] = [:]
private let publishersLock = NSLock()

extension ObservableObject {
    var objectWillChange: ObjectWillChangePublisher {
        let key = ObjectIdentifier(self)
        return publishersLock.withLock {
            if let entry = publishers[key], entry.owner === self { return entry.publisher }
            if publishers.count > 64 { publishers = publishers.filter { $0.value.owner != nil } }
            let publisher = ObjectWillChangePublisher()
            publishers[key] = PublisherEntry(owner: self, publisher: publisher)
            return publisher
        }
    }
}

/// Stores a value and notifies the enclosing object's observers before it changes.
@propertyWrapper
struct Published<Value> {
    private var value: Value

    init(wrappedValue: Value) { value = wrappedValue }

    static subscript<Object: ObservableObject>(
        _enclosingInstance object: Object,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<Object, Value>,
        storage storageKeyPath: ReferenceWritableKeyPath<Object, Self>
    ) -> Value {
        get { object[keyPath: storageKeyPath].value }
        set {
            object.objectWillChange.send()
            object[keyPath: storageKeyPath].value = newValue
        }
    }

    @available(*, unavailable, message: "@Published is only available on classes")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }
}
#endif
