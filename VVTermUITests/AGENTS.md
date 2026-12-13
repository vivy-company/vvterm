# UI tests

Group by feature. Use FlowUITests+iOS.swift or FlowUITests+macOS.swift for platform cases. Shared launch tests can cover both systems. Keep helpers local unless multiple features use them.

Preserve isolation, serialization, resets, environment gates and test IDs during moves. Compare test inventories after reorganization. Keep framework and behavior changes separate.
