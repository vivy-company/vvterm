# Changelog

## 3.3.6

### Fixed

- Eternal Terminal sessions resume more reliably after a resize or an unexpected quit. Returning to VVTerm keeps healthy connections open.
- Startup commands run once in each new standalone Eternal Terminal shell. Resuming the same shell does not repeat the command.
- Session details show Eternal Terminal even when the session is disconnected.
- Improved stability when typing after selecting text on iPhone and iPad.
- Fixed an issue that could prevent the keyboard from reappearing on iPhone and iPad.

## 3.3.5

### Changed

- Files shows folder contents without waiting for a free space check. Selecting items in large folders is faster on Mac.
- The SSH key exchange warning now appears once per server connection, even when you open more terminals.

### Fixed

- Fixed a scroll jump on Mac that could interrupt a double-click when the Details panel opened.
- Fixed an issue where Files could misread a file URL during drag and drop on iPhone and iPad.
- Fixed an issue where an interrupted server save could block further edits and deletions.
- Fixed Replace with Cloud Data when a server change is stuck. VVTerm checks the full iCloud copy and backs up local server and workspace data before replacing it.

## 3.3.4

### Added

- Added direct Rex connections and a session browser to resume existing terminals. Rex can also keep terminal sessions running over SSH.
- Added a Server Shortcuts widget on iPhone and iPad to open Terminal, Files, or Stats for a saved server.
- Added a configurable System Monitor widget for Pro users to track CPU, memory, network speeds, server status, and uptime.
- Added an app icon picker with five free icons and 13 more with Pro. Draft is the new default. Classic is still available.

### Changed

- Redesigned the Mac sidebar with tabs grouped by server. Drag tabs to reorder them, hide or rearrange server buttons, and tile terminal panes.
- Updated the terminal engine to Ghostty 1.4.0.
- Added support for encrypted OpenSSH private keys and made automatic SSH connections prefer hybrid key exchange when available.
- Removed usage analytics and ad tracking.

### Fixed

- Fixed a crash when starting a Whisper model download.
- Kept SSH sessions open when hardware or Docker stats requests time out.
- Fixed terminal sizing when connecting over SSH, resizing a pane, or switching between shared Rex terminals.
- Kept Mac file dialogs in the window that opened them and prevented transfers from using an outdated connection.
- Hid server addresses in SSH key exchange warnings when privacy mode is on.

## 3.3.3

### Fixed

- Restored native sidebar sizing for the iPhone Duo half-open layout.
- Fixed Stats cards being forced into narrow columns near the fold.

## 3.3.2

### Fixed

- Fixed file uploads not starting after selecting files in the iOS Files tab.

## 3.3.1

### Fixed

- Fixed Photos freezing when opened from the iOS terminal accessory bar or Chat Mode.
- Kept chat drafts and restored keyboard input after closing Photos.

## 3.3.0

### Changed

- Improved iPhone Duo navigation and layouts, with a wider sidebar and Stats cards arranged on each side of the fold.
- Updated iOS sheets with native dismiss and confirmation controls.
- Simplified workspace selection and server environment filters on iOS.
- Grouped iOS file actions in the More menu.
- Centered the view selector in the horizontal iOS toolbar.
- Improved SSH key setup buttons and shortened session actions to show the session tool name.
- Images upload automatically when pasted by default. Existing image paste settings are preserved.
- Updated iOS terminal scrolling to use native scrolling.

### Fixed

- Adjusted connection notices to fit and center within the available content area.
- Removed duplicate safe-area spacing from floating terminal controls on iOS.
- Improved Eternal Terminal recovery after backgrounding and restoration of existing sessions.
- Fixed iOS hardware keyboard attachment and terminal pane focus.
- Restored iOS keyboard input after closing attachment pickers.
- Fixed fast attachment uploads in Normal Mode after closing iOS pickers.
- Kept the iOS microphone accessory stable when switching tabs.
- Fixed iOS server navigation bars and keyboard background layout.
