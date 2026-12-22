import Foundation

/// Undo and redo for one edit of one layer (the shared plan, or one person's items).
///
/// A step holds only the items of the one plan it changed, as they were before and after, never a whole layout:
/// plan settings changed in between, areas and items this build can't read, and the other plans are never put
/// back with it. It is taken back only while those items are still exactly as the step left them.
/// `LayoutStore` keeps it, and forgets it whenever someone else's copy comes into it (`LayoutStore.undo`).
public struct PlanHistory: Equatable {
    enum Change: Equatable {
        /// Nil: the layer had no list for this plan.
        case items(before: [Placement]?, after: [Placement]?)
        /// A shared item hidden, or shown again, for the person whose items are being edited.
        case hidden(UUID, was: Bool)
    }

    struct Step: Equatable {
        let area: UUID
        var change: Change
        /// What was typed in or slid: the next change of the same thing joins this step.
        var run: String? = nil
    }

    private(set) var done: [Step] = []
    private(set) var undone: [Step] = []
    /// The last step may still be joined.
    private var running = false

    var isEmpty: Bool { done.isEmpty && undone.isEmpty }

    mutating func record(_ change: Change, in area: UUID) {
        guard case .items(let before, let after) = change else {
            add(Step(area: area, change: change))
            return
        }
        guard before ?? [] != after ?? [] else { return }
        let run = Self.run(before ?? [], after ?? [])
        if let run, running, let last = done.last, last.area == area, last.run == run, case .items(let first, _) = last.change {
            done.removeLast()
            // Typed back to how it was: nothing to undo, and the run goes on.
            let step = Step(area: area, change: .items(before: first, after: after), run: run)
            if first ?? [] == after ?? [] { running = false } else { done.append(step) }
            return
        }
        add(Step(area: area, change: change, run: run))
    }

    private mutating func add(_ step: Step) {
        done.append(step)
        undone.removeAll { $0.area == step.area }
        running = step.run != nil
    }

    /// The next change is a step of its own, whatever it is (a sheet closed).
    mutating func endRun() { running = false }

    /// The step Undo (or Redo) takes next on a plan.
    func next(_ redo: Bool, in area: UUID) -> Step? {
        (redo ? undone : done).last { $0.area == area }
    }

    /// Moves that step from one list to the other.
    mutating func moveNext(redo: Bool, in area: UUID) {
        running = false
        if redo, let index = undone.lastIndex(where: { $0.area == area }) {
            done.append(undone.remove(at: index))
        } else if !redo, let index = done.lastIndex(where: { $0.area == area }) {
            undone.append(done.remove(at: index))
        }
    }

    /// Forgets a plan's steps: its items aren't as they were left.
    mutating func forget(_ area: UUID) {
        done.removeAll { $0.area == area }
        undone.removeAll { $0.area == area }
        running = false
    }

    // MARK: Runs

    /// What was being typed or slid when one item changed in nothing else: its label, or one field of one of
    /// its state images. Nil for everything that is a step by itself (a drag, a menu, a switch).
    static func run(_ before: [Placement], _ after: [Placement]) -> String? {
        guard before.count == after.count else { return nil }
        let changed = before.indices.filter { before[$0] != after[$0] }
        guard changed.count == 1, let index = changed.first, before[index].id == after[index].id else { return nil }
        let old = before[index], new = after[index]
        var same = old
        same.label = new.label
        if same == new { return "\(new.id)/label" }
        same = old
        same.stateImages = new.stateImages
        guard same == new, let a = old.stateImages, let b = new.stateImages else { return nil }
        return run(a, b).map { "\(new.id)/\($0)" }
    }

    private static func run(_ old: StateImageSet, _ new: StateImageSet) -> String? {
        if old.rules == new.rules, var look = old.otherwise, let other = new.otherwise {
            look.opacity = other.opacity
            return look == other ? "otherwise/opacity" : nil
        }
        guard old.otherwise == new.otherwise, old.rules.count == new.rules.count else { return nil }
        let changed = old.rules.indices.filter { old.rules[$0] != new.rules[$0] }
        guard changed.count == 1, let index = changed.first, old.rules[index].id == new.rules[index].id else { return nil }
        let rule = new.rules[index]
        func only(_ field: WritableKeyPath<StateImageRule, some Equatable>) -> Bool {
            var same = old.rules[index]
            same[keyPath: field] = rule[keyPath: field]
            return same == rule
        }
        let fields: [(String, Bool)] = [("text", only(\.text)), ("from", only(\.from)), ("to", only(\.to)),
                                        ("name", only(\.name)), ("opacity", only(\.look.opacity))]
        return fields.first { $0.1 }.map { "\(rule.id)/\($0.0)" }
    }
}
