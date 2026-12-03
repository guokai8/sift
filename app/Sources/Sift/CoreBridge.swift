import Foundation
import SiftCCore

/// The Swift side of the Rust core.
///
/// The core is reached through one entry point that takes a JSON command
/// and returns a JSON answer. The pointer the core returns belongs to the
/// core and is only valid until the next call, so it is copied into a
/// Swift `String` and freed straight away.
/// The core is an actor and not a class on the main actor.
///
/// The answers of the core are read from the disk, and a query on a
/// result set of a whole drive takes seconds. The work is done on a
/// thread of its own, and the window keeps answering the mouse while
/// the answer is on its way.
actor Core {
    /// The handle of the core, opened against the app's store.
    private var engine: OpaquePointer?

    /// Why the core could not be opened, when it could not be opened.
    private var openFailure: String?

    /// Why the core could not be opened, when it could not be opened.
    func openFailureReason() -> String? {
        openFailure
    }

    /// The path of the store.
    ///
    /// The store holds the results of the last scan and the log of what
    /// was done to the user's files.
    static let storePath: URL = {
        // A test runs the app against a store of its own, so that the
        // tests do not write into the store of the app and do not
        // write into each other's store.
        if let override = ProcessInfo.processInfo.environment["SIFT_STORE"] {
            return URL(fileURLWithPath: override)
        }

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base
            .appendingPathComponent("Sift", isDirectory: true)
            .appendingPathComponent("sift.db", isDirectory: false)
    }()

    /// Opens the core.
    ///
    /// The core is opened once, when the app starts. If it cannot be
    /// opened, the app says so rather than pretending to work.
    ///
    /// The reason the core could not be opened is kept, so that the
    /// error the user sees says what is wrong and not only that
    /// something is.
    func open() -> Bool {
        guard engine == nil else { return true }

        try? FileManager.default.createDirectory(
            at: Core.storePath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let opened = ds_engine_open(Core.storePath.path)
        guard let opened else {
            openFailure = Core.openReason()
            return false
        }
        engine = opened
        openFailure = nil
        return true
    }

    /// Why the core could not be opened.
    ///
    /// The reason comes from the core itself: the entry point that
    /// opens the core can only say that it failed, and the reason is
    /// kept on the other side of the boundary.
    nonisolated static func openReason() -> String {
        guard let pointer = ds_last_error() else {
            return "The store could not be opened."
        }
        defer { ds_string_free(pointer) }
        return String(cString: pointer)
    }

    /// The version of the core.
    var version: String {
        guard let pointer = ds_version() else { return "unknown" }
        defer { ds_string_free(pointer) }
        return String(cString: pointer)
    }

    /// Sends a command to the core and returns the answer.
    ///
    /// The answer is parsed as JSON. A command that fails comes back as
    /// an object with an `error` key, which is raised as a
    /// `CoreError` so that the caller does not have to check for it.
    ///
    /// The answer comes back as the bytes of the JSON, and not as the
    /// objects that are in it. The objects are not a thing that can be
    /// sent from one thread to another, and the bytes are.
    func call(_ command: [String: Any]) throws -> Data {
        // The core is opened on the first call and not by the model.
        // The model opens it in a task of its own, and a task that
        // starts a scan before that task has run would find a core
        // that is not open yet.
        if engine == nil {
            _ = open()
        }

        guard let engine else {
            throw CoreError.notOpen(openFailure ?? "The store could not be opened.")
        }

        let payload = try JSONSerialization.data(withJSONObject: Core.sanitize(command) ?? [:])
        let text = String(decoding: payload, as: UTF8.self)

        guard let answer = ds_call(engine, text) else {
            throw CoreError.noAnswer
        }
        defer { ds_string_free(answer) }

        let raw = String(cString: answer)
        let data = Data(raw.utf8)

        // An answer that says what went wrong is an error and not an
        // answer, and the error is told apart here, where the bytes
        // are still at hand.
        if let parsed = try? JSONSerialization.jsonObject(with: data),
           let dictionary = parsed as? [String: Any],
           let message = dictionary["error"] as? String {
            throw CoreError.core(message)
        }

        return data
    }

    /// Removes the values that JSON has no word for.
    ///
    /// A Swift `Optional` that is `nil` is not the same thing as a missing
    /// key, and `JSONSerialization` refuses to write one. The key is
    /// dropped instead, which is what the core expects: a missing key
    /// means "no value", and a `null` would mean something else.
    ///
    /// The check is made with `Mirror`, because a `nil` that is boxed in
    /// an `Any` cannot be told apart from a value by a cast.
    nonisolated static func sanitize(_ value: Any) -> Any? {
        // A `nil` inside an `Any` is an `Optional` with nothing in it.
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else { return nil }
            return sanitize(child.value)
        }

        if value is NSNull {
            return nil
        }

        if let dictionary = value as? [String: Any] {
            var clean: [String: Any] = [:]
            for (key, entry) in dictionary {
                if let entry = sanitize(entry) {
                    clean[key] = entry
                }
            }
            return clean
        }

        if let array = value as? [Any] {
            return array.compactMap { sanitize($0) }
        }

        return value
    }

    /// Sends a command and returns the answer as a dictionary.
    ///
    /// The answer of the core is read where it is needed. The core is
    /// an actor, and the objects that come out of it are not a thing
    /// that can be sent over an actor, so the answer comes back as the
    /// bytes of the JSON and is read by the one that asked for it.
    func callObject(_ command: [String: Any]) throws -> Data {
        try call(command)
    }
}

/// Reads the answer of the core as a dictionary.
func coreObject(_ data: Data) throws -> [String: Any] {
    let parsed = try JSONSerialization.jsonObject(with: data)

    guard let answer = parsed as? [String: Any] else {
        throw CoreError.unexpectedAnswer
    }
    return answer
}

/// Reads the answer of the core as a list of dictionaries.
func coreObjects(_ data: Data) throws -> [[String: Any]] {
    let parsed = try JSONSerialization.jsonObject(with: data)

    guard let answer = parsed as? [[String: Any]] else {
        throw CoreError.unexpectedAnswer
    }
    return answer
}

/// Reads a part of the answer of the core as the bytes of JSON.
///
/// Some answers hold another answer inside them, and the one inside is
/// read as if it had come on its own.
func corePart(_ data: Data, _ key: String) -> Data? {
    guard let dictionary = try? coreObject(data),
          let part = dictionary[key],
          JSONSerialization.isValidJSONObject(part)
    else {
        return nil
    }
    return try? JSONSerialization.data(withJSONObject: part)
}

/// The errors the core can report.
enum CoreError: LocalizedError {
    /// The core was not opened.
    case notOpen(String)

    /// The core did not answer.
    case noAnswer
    /// The answer was not the shape that was expected.
    case unexpectedAnswer
    /// The core reported an error.
    case core(String)

    var errorDescription: String? {
        switch self {
        case .notOpen(let reason):
            return reason
        case .noAnswer:
            return "The core did not answer."
        case .unexpectedAnswer:
            return "The core answered with something unexpected."
        case .core(let message):
            return message
        }
    }
}
