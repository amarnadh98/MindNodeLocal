# ADR-0041: The structural commands — persisted balance, stable sorts, offset reset and pin-side scoping

Date: 2026-12-05
Status: Accepted

## Context

SPEC F-EDT-11 and §6.1 name four structural actions that had no
`MapCommand` and no menu item (audit §3.3 item 14 / backlog item 4):
Balance Map (⌥⌘B), Sort Children (⌃⌥⌘A and its task-state/tag variants),
Reset Position (⌃⌘R) and Pin Side. §9 describes the balanced layout as a
greedy left/right partition of root children "by subtree extent,
preserving order, while respecting pinned sides", but the layout runs
that partition on every build: it is transient, so the user cannot
inspect or adjust the result. `setSide` already existed for pinning;
`setOffset` existed but had no resetter. The spec does not say how
Balance should persist its partition, what the sort keys compare, or
which nodes a side pin applies to.

## Decision

1. **Balance persists the partition as side pins.** `balanceRoots`
   replays §9's greedy partition per root (pinned children keep their
   side; each free child in document order joins the lighter side) and
   writes the result through `setSide`. The exact inverse is a grouped
   snapshot of every root child's pre-state side. The menu action targets
   every root in the document (`MapCommand.balanceMap(in:)`) and returns
   no command when every child is already pinned, so a no-op never
   registers an empty undo step.
2. **Subtree extent is leaf rows in MapCore.** `MapCore` cannot measure
   text, so it cannot reproduce `MapLayout.predictedHeight`. The pure
   proxy is the number of leaf descendants (a leaf is 1 row): the tidy
   tree's stacked height is proportional to it, it is deterministic, and
   it keeps the command inside the AppKit-free package that the property
   fuzz exercises. The residual difference from the measured partition is
   accepted — Balance is a one-shot arrangement the user can then pin and
   tweak, not a pixel-exact mirror of the automatic layout.
3. **Sort Children is a reorder primitive plus a pure key function.**
   `sortChildren(parent:order:)` only reorders (and rejects an `order`
   that is not a permutation of the current children). `ChildSortKey`
   decides the order with a stable sort: alphabetical folds case and
   diacritics (POSIX locale, so tests are deterministic); task state
   ranks open tasks, then non-tasks, then done tasks; tag compares the
   first assigned tag's name and puts untagged nodes last. Equal keys
   keep document order. The action sorts the children of every selected
   node and groups them into one undo step.
4. **Reset Position clears offsets only.** `resetOffsets` sets
   `Node.offset = nil` for the selection; the inverse snapshots each
   node's stored offset. No other property is touched.
5. **Side pins apply to root children only.** `MapCommand.isRootChild`
   (a node whose parent is a root) is the sole target of both `pinSide`
   and the validation, matching `addRoot`'s normalization and §9. The
   Pin Side radios are Left / Right / Automatic (`nil`), with the
   checkmark on the selection's shared side.

All four actions are one `MapStore` command per invocation (a group over
a multi-selection), so §14.1's undo requirement holds. They validate
through the existing single `validateMenuItem` chain, are denied on
read-only documents, and appear in the Help cheat sheet automatically
because that sheet walks the live menu.

## Consequences

- Balance is now stable and inspectable: after ⌥⌘B every root child has
  a side, and Pin Side ▸ Automatic returns one to the automatic
  partition. Pinned children are never moved by a later Balance.
- Incremental layout marks a balanced root and its children dirty (the
  partition is a root-level input); sort dirties the parent; reset
  offsets needs no relayout because offsets apply after placement.
- `MapCore` gains `ChildSortKey`, the four builders, and the three
  commands, all covered by the seeded property-test fuzz (apply∘inverse
  identity, redo, sequences and invariants), plus hosted tests proving
  each menu action is exactly one undo step.
