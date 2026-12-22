import Foundation

/// Applies the patches Indigo sends on its WebSocket feeds.
///
/// Indigo builds patches with the Python `dictdiffer` module. Each entry is
/// `[operation, path, payload]`:
///   - `["change", "states.onOffState", [old, new]]`
///   - `["add",    "states",            [[key, value], ...]]`
///   - `["remove", "states",            [[key, value], ...]]`
/// The path is a dotted string, an empty string for the root, or an array
/// (used when a key contains a dot or addresses a list index).
public enum DictDiffer {
    public struct PatchError: Error {}

    public enum PathKey: Equatable {
        case key(String)
        case index(Int)
    }

    public static func apply(_ patch: JSONValue, to root: inout JSONValue) throws {
        guard case .array(let entries) = patch else { throw PatchError() }
        for entry in entries {
            guard case .array(let parts) = entry, parts.count == 3, let op = parts[0].string else {
                throw PatchError()
            }
            let path = try parsePath(parts[1])
            switch op {
            case "change":
                guard case .array(let pair) = parts[2], pair.count == 2 else { throw PatchError() }
                try set(pair[1], at: path[...], in: &root, inserting: false)

            case "add":
                guard case .array(let items) = parts[2] else { throw PatchError() }
                for item in items {
                    guard case .array(let kv) = item, kv.count == 2 else { throw PatchError() }
                    let key = try pathKey(kv[0])
                    try set(kv[1], at: (path + [key])[...], in: &root, inserting: true)
                }

            case "remove":
                guard case .array(let items) = parts[2] else { throw PatchError() }
                var keys: [PathKey] = []
                for item in items {
                    guard case .array(let kv) = item, !kv.isEmpty else { throw PatchError() }
                    keys.append(try pathKey(kv[0]))
                }
                // Remove list items from the highest index down so earlier removals don't shift later ones.
                keys.sort { a, b in
                    if case .index(let i) = a, case .index(let j) = b { return i > j }
                    return false
                }
                for k in keys {
                    try remove(at: (path + [k])[...], in: &root)
                }

            default:
                throw PatchError()
            }
        }
    }

    // MARK: - Paths

    private static func parsePath(_ value: JSONValue) throws -> [PathKey] {
        switch value {
        case .string(let s):
            return s.isEmpty ? [] : s.split(separator: ".", omittingEmptySubsequences: false).map { .key(String($0)) }
        case .array(let parts):
            return try parts.map(pathKey)
        case .null:
            return []
        default:
            throw PatchError()
        }
    }

    private static func pathKey(_ value: JSONValue) throws -> PathKey {
        switch value {
        case .string(let s): return .key(s)
        case .number(let d):
            guard d.isFinite, abs(d) < 1e9 else { throw PatchError() }
            return .index(Int(d))
        default: throw PatchError()
        }
    }

    private static func index(_ key: PathKey) -> Int? {
        switch key {
        case .index(let i): return i
        case .key(let s): return Int(s)
        }
    }

    private static func name(_ key: PathKey) -> String {
        switch key {
        case .key(let s): return s
        case .index(let i): return String(i)
        }
    }

    // MARK: - Mutation

    private static func set(_ value: JSONValue, at path: ArraySlice<PathKey>, in node: inout JSONValue, inserting: Bool) throws {
        guard let first = path.first else {
            node = value
            return
        }
        let rest = path.dropFirst()
        switch node {
        case .object(var dict):
            let k = name(first)
            if rest.isEmpty {
                dict[k] = value
            } else {
                var child = dict[k] ?? .object([:])
                try set(value, at: rest, in: &child, inserting: inserting)
                dict[k] = child
            }
            node = .object(dict)

        case .array(var list):
            guard let i = index(first), i >= 0 else { throw PatchError() }
            if rest.isEmpty {
                if inserting {
                    guard i <= list.count else { throw PatchError() }
                    list.insert(value, at: i)
                } else {
                    guard i < list.count else { throw PatchError() }
                    list[i] = value
                }
            } else {
                guard i < list.count else { throw PatchError() }
                var child = list[i]
                try set(value, at: rest, in: &child, inserting: inserting)
                list[i] = child
            }
            node = .array(list)

        case .null where !rest.isEmpty || index(first) == nil:
            // A previously-null field that is gaining structure.
            var fresh = JSONValue.object([:])
            try set(value, at: path, in: &fresh, inserting: inserting)
            node = fresh

        default:
            throw PatchError()
        }
    }

    private static func remove(at path: ArraySlice<PathKey>, in node: inout JSONValue) throws {
        guard let first = path.first else { throw PatchError() }
        let rest = path.dropFirst()
        switch node {
        case .object(var dict):
            let k = name(first)
            if rest.isEmpty {
                dict[k] = nil
            } else {
                guard var child = dict[k] else { return }
                try remove(at: rest, in: &child)
                dict[k] = child
            }
            node = .object(dict)

        case .array(var list):
            guard let i = index(first), i >= 0, i < list.count else { throw PatchError() }
            if rest.isEmpty {
                list.remove(at: i)
            } else {
                var child = list[i]
                try remove(at: rest, in: &child)
                list[i] = child
            }
            node = .array(list)

        default:
            throw PatchError()
        }
    }
}
