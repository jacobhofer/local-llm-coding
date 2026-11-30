# Conventions for AI-assisted edits

Rules derived from what this codebase already does and from build failures
observed in practice. This project sets `TreatWarningsAsErrors`,
`EnforceCodeStyleInBuild`, and `AnalysisLevel: latest-recommended`, so an
analyzer *suggestion* fails the build outright. Code that is fine elsewhere is
not fine here.

## Build gates

- **Warnings are errors.** Anything the compiler or an analyzer emits stops the
  build. There is no "clean it up later".
- `CS1591` / `CS1573` (missing XML docs) are suppressed. Everything else counts.
- In `tests/`, `CA1707` (underscores in member names) is suppressed — test names
  are written `Method_does_the_thing`, and that is deliberate.

## Analyzer rules that have actually bitten

- **CA1859 — use the concrete type.** If a private or local helper only ever
  receives one concrete type, declare that type, not the interface. Programming
  to the interface is the right instinct generally and **fails the build here**
  when the analyzer can prove only one implementation is passed.

  ```csharp
  // fails: CA1859, only ever called with SeededRoller
  private static int[] RollMany(IRoller roller, int n) { ... }

  // passes
  private static int[] RollMany(SeededRoller roller, int n) { ... }
  ```

  Declaring a *local variable* as the interface is fine and is done in the
  existing tests (`IRoller roller = new SequenceRoller(...)`). The rule is about
  parameters and return types whose concrete type is provable.

## Imports

- Reference a first-party type and its `using` must be present. The projects are
  `FabulaUltima.Domain`, `.Rules`, `.Content`, `.Persistence`, `.Api`.
  **Primitives such as `DieSize`, `Attr`, and `Check` live in
  `FabulaUltima.Domain`, not `FabulaUltima.Rules`** — this is the single most
  common mistake made against this repo.
- `ImplicitUsings` is enabled: do **not** add `using System;`,
  `using System.Linq;`, or `using System.Collections.Generic;`. They are already
  there and adding them is noise.
- Look at a sibling file in the same folder and match its import block.

## Style

- Test classes are `public sealed class`. Non-test types are `sealed` unless
  designed for inheritance.
- Test methods read as sentences: `Critical_success_needs_matching_dice_of_six_or_higher`.
- Prefer `[Theory]` with `[InlineData]` over several near-identical `[Fact]`s.
- Public types and members get XML docs explaining *why* they exist, not what
  they are. Say what a thing is for and how it differs from its neighbours.
- Comments explain reasoning, not mechanics. `// add 1 because Next is exclusive`
  is noise; `// cryptographic because an unseeded shared PRNG across parallel
  sessions is a fairness bug` is the house voice.

## Verification

Run `dotnet build` before claiming a change is done. A change that compiles but
reddens the suite is worse than no change — `dotnet test` is the real bar
(999+ tests, all green).
