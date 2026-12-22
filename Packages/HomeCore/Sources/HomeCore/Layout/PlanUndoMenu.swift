import Foundation

/// Puts the plan editor's undo and redo in a window's own undo manager, so Edit › Undo and Redo (Command-Z,
/// Shift-Command-Z) work them on the Mac, beside whatever is typed in that window's text fields.
///
/// The store's history (`LayoutStore.undo`) is what counts. The undo manager only ever holds one undo and one
/// redo of the plan's, put there again after each change, so the two can't come apart.
@MainActor
public final class PlanUndoMenu {
    private weak var manager: UndoManager?
    private var canUndo = false, canRedo = false
    private var mayStep: () -> Bool = { true }
    private var step: (_ redo: Bool) -> Void = { _ in }
    private var waiting = false

    public init() {}

    /// `step` takes one step (redo or undo). False from `mayStep` (a text field has the focus) leaves the plan
    /// alone, and the undo goes to what was typed.
    public func show(in manager: UndoManager?, canUndo: Bool, canRedo: Bool, mayStep: @escaping () -> Bool = { true },
                     step: @escaping (_ redo: Bool) -> Void) {
        self.mayStep = mayStep
        self.step = step
        guard manager !== self.manager || canUndo != self.canUndo || canRedo != self.canRedo else { return }
        if manager !== self.manager { self.manager?.removeAllActions(withTarget: self) }
        self.manager = manager
        self.canUndo = canUndo
        self.canRedo = canRedo
        refill()
    }

    /// The edit is over: the plan's undo leaves the menu.
    public func clear() {
        manager?.removeAllActions(withTarget: self)
        manager = nil
        canUndo = false
        canRedo = false
    }

    private func refill() {
        guard let manager else { return }
        // Not in the middle of an undo, or of something else being noted: right after it.
        guard !manager.isUndoing, !manager.isRedoing, manager.groupingLevel == 0 else { return refillSoon() }
        manager.removeAllActions(withTarget: self)
        let byEvent = manager.groupsByEvent
        manager.groupsByEvent = false
        defer { manager.groupsByEvent = byEvent }
        if canUndo { register(redo: false, in: manager) }
        if canRedo {
            // A redo can only be noted while something is being undone.
            manager.beginUndoGrouping()
            manager.registerUndo(withTarget: self) { menu in MainActor.assumeIsolated { menu.note(redo: true) } }
            manager.endUndoGrouping()
            manager.undo()
        }
    }

    private func register(redo: Bool, in manager: UndoManager) {
        manager.beginUndoGrouping()
        note(redo: redo)
        manager.endUndoGrouping()
    }

    private func note(redo: Bool) {
        manager?.registerUndo(withTarget: self) { menu in
            MainActor.assumeIsolated {
                // Something of this object's in the group the manager opens for the way back: an empty one can't
                // be taken out again, and the menu would go on offering it.
                menu.manager?.registerUndo(withTarget: menu) { _ in }
                guard menu.mayStep() else { return menu.passOn(redo) }
                menu.step(redo)
                menu.refillSoon()           // also when it did nothing: the manager has used it up
            }
        }
    }

    /// The plan's step lay over what was typed: taken out, the same command again reaches the text. The next
    /// `show` puts the plan's back.
    private func passOn(_ redo: Bool) {
        canUndo = false
        canRedo = false
        Task { @MainActor [weak self] in
            guard let self, let manager = self.manager else { return }
            manager.removeAllActions(withTarget: self)
            if redo, manager.canRedo { manager.redo() } else if !redo, manager.canUndo { manager.undo() }
        }
    }

    private func refillSoon() {
        guard !waiting else { return }
        waiting = true
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.waiting = false
            self?.refill()
        }
    }
}
