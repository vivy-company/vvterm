# VVTerm

## Scope

- Inspect the checkout, current implementation and relevant logs. Reviews and investigations are read-only unless the user requests changes.
- Preserve unrelated work. Fix the cause within scope. Ask only when an unresolved choice changes the result or needs new authority. Report material trade-offs.
- Commit, merge, push, open a PR, install or publish only with explicit user authorization. Verify staged changes and keep commits atomic.
- Read the scoped instructions along each changed path, including the production owner for tests. For Apple UI read [platform rules](VVTerm/Core/UI/AGENTS.md). For remote startup, shell or multiplexer work read [SSH rules](VVTerm/Core/SSH/AGENTS.md).
- Use the [device skill](.agents/skills/vvterm-device-install/SKILL.md) for physical iOS delivery, [ASC](.agents/skills/vvterm-asc-release/SKILL.md) for App Store and TestFlight, and [GitHub releases](.agents/skills/vvterm-github-release/SKILL.md) for tags and release notes. Skills do not grant permission.

## Design

- Use one dependency graph. Assemble live services at app or feature roots. Keep previews and tests isolated from external work unless testing that boundary.
- Keep Core independent of feature models and policies. Map models at infrastructure boundaries. Keep product decisions and workflows out of views.
- Derive state where safe. Represent mutually exclusive states with enums. The owner that starts a task handles replacement, cancellation, stale results and teardown.
- Check arithmetic, bounds and capacities. Preserve supported systems, released data, remote protocols, interactions and visual behavior. Keep ObservableObject for older systems.
- Use existing types and patterns. Split code by ownership. Avoid unrelated renames, migrations and compatibility layers for unreleased designs.

## Validation

- Define expected behavior before editing. For fixes, reproduce with a failing test first when feasible. Add automated regression coverage or explain the obstacle and manual verification.
- Run `./scripts/lint.sh --changed` and the smallest reliable checks for the affected behavior. Build both platforms after UI splits. For documentation, check links and project configuration.
- For keyboard, terminal input, focus, overlays or tab switching, run focused unit tests and user-visible iOS XCUITests. A device check alone is insufficient.
- Use default Xcode Derived Data. Check space before large builds, serialize builds and reuse vendor binaries. Ask before using isolated build storage. See [build setup](README.md#build-from-source).
- Report the result, commands, failures, skipped checks and remaining risks briefly. Repeat checks only after relevant changes, failures or new evidence.

## Project records

- Keep future plans in the VVTerm Linear project. Search first. Create or reuse the issue before large implementations and keep criteria, decisions and status current.
- Keep repository docs focused on current engineering and public contracts. Keep secrets and customer data out of Git and Linear. Resolve account, device and build identifiers at run time. Keep personal information out of instructions and skills.
