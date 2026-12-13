# Unit and integration tests

- Mirror the production owner under App, Core or Features. Keep helpers beside their users unless multiple features share them.
- Put external service tests under Integration by boundary. Make prerequisites and skips explicit.
- Split by behavior. Preserve isolation, serialization, resets, environment gates and test IDs during moves. Compare the test inventory before and after large moves. Keep framework and behavior changes separate.
