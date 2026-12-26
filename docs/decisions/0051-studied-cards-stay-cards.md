# ADR-0051: A studied card stays a card

**Status:** Accepted. **Date:** 2026-12-24.

## Context

F-STD-1 makes auto cards only inside a branch marked Study. Study Document
and Study Branch (F-STD-4) treat their scope as a deck for that one session,
so they graded and scheduled cards that Study Due, the dashboard and the
mastery overlay then never saw again.

## Decision

Outside a deck, an auto card counts as one of the document's cards once it
has a stored schedule. Unstudied nodes outside decks still are not cards, and
"Not a Card" still removes a node everywhere.

## Consequences

Maps studied before this change get their scheduled cards back. No file
format change.
