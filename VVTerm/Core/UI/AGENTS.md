# Apple UI

- Prefer native controls. Preserve Mac split navigation and toolbar tabs, and iOS stack navigation, full-screen terminals and sheets.
- Share neutral contracts and state. Put differing layouts, lifecycle and stored platform state in platform views or models. Use `Type+iOS.swift` and `Type+macOS.swift` with file-level guards. Reserve inline guards for small differences. Use platform prefixes only for native adapters and shell bridges.
- Keep glass off terminal content. Use adaptive helpers for controls and preserve older systems.
- Keep blocking states local. Scope shared notices to their surface. Use one persistent top banner and ID-keyed bottom operations for progress or failure. Avoid global notification buses.
- Use native alerts or confirmation dialogs for destructive decisions.
