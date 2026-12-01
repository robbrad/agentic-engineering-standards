---
inclusion: auto
name: refactoring
description: "Use when refactoring or cleaning up code, reviewing code quality, or when existing structure makes a change hard."
---

# Refactoring

Refactoring changes structure without changing behavior. Done in small steps with the tests passing after each one, it's how code stays easy to change.

## When and how
- Tidy first when the current structure makes the requested change hard: make the structural change, verify it, then make the behavior change.
- Refactor the code you're working in, not code you happen to pass. Mention larger cleanups instead of starting them.
- Before refactoring code that has no tests, add characterization tests that pin down its current behavior, odd parts included.
- Take small, behavior-preserving steps and run the tests after each one. Commit structural changes separately from behavior changes.
- Most refactorings should remove elements or make them clearer. A refactoring that adds layers, interfaces, or configuration is a design change, so treat it as one.
- When a refactoring changes a public interface, update every caller in the same change.

## Code smells and the refactorings that fix them
Refactoring names come from Martin Fowler's catalog (refactoring.com/catalog).

| Smell | Signs | Refactorings |
|---|---|---|
| Mysterious name | You have to read the body to know what it does | Rename Variable, Change Function Declaration |
| Duplicated code | The same logic in three or more places | Extract Function, Slide Statements, Parameterize Function |
| Long function | Commented sections, deep nesting | Extract Function, Decompose Conditional, Replace Nested Conditional with Guard Clauses, Split Phase |
| Long parameter list | More than three parameters, or boolean flag arguments | Introduce Parameter Object, Preserve Whole Object, Remove Flag Argument |
| Primitive obsession | Strings and numbers carrying meaning, such as IDs, money, or status | Replace Primitive with Object (value objects, enums) |
| Data clumps | The same fields always travel together | Introduce Parameter Object, Extract Class |
| Feature envy | A function uses another module's data more than its own | Move Function |
| Repeated switches | The same `if` or `match` on a type in several places | A lookup table (dict or map), Replace Conditional with Polymorphism |
| Shotgun surgery | One change touches many files | Move Function, Combine Functions into Class |
| Divergent change | One module changes for unrelated reasons | Split Phase, Extract Class |
| Speculative generality | Hooks, parameters, or layers that nothing uses | Inline Function, Inline Class, Collapse Hierarchy, Remove Dead Code |
| Middle man | A class that only delegates | Remove Middle Man, Inline Function |
| Message chains | Calls like `a.b().c().d()` | Hide Delegate |
| Global or mutable data | Module state changed from many places | Encapsulate Variable, Separate Query from Modifier |
| Loops | Index bookkeeping to filter or transform a collection | Replace Loop with Pipeline, Split Loop |
| Explanatory comments | A comment describes what a block of code does | Extract Function with a name that says it, Introduce Assertion |
