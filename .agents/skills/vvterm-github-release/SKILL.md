---
name: vvterm-github-release
description: Draft VVTerm GitHub release notes or publish a version tag and GitHub Release with a grouped changelog. App Store and TestFlight preparation alone does not publish to GitHub.
---

# VVTerm GitHub release

1. Reuse the marketing version and exact source commit from release preparation. Verify the version at that commit and confirm the commit is on GitHub. Resolve any ambiguity before tagging. Use `vX.Y.Z` unless the user specifies a tag.
2. Check the version entry in `CHANGELOG.md` against the diff since the previous release. For the first GitHub release, use the previous shipped build’s source commit. If the range is unknown, use only verified notes for this version.
3. Write one short bullet per user-visible outcome. Combine related work across commits. Use only relevant headings such as **Added**, **Changed**, **Fixed** and **Removed**. Highlight breaking changes and required actions first. Omit internal IDs, commit lists and reverted work.
4. For preparation only, return the notes. When asked to publish on GitHub, check for an existing tag and release. Reuse matching work. Stop on conflicts. Never move a published tag.
5. Create the missing annotated tag at the verified commit and push only that tag. Verify the remote tag resolves to the commit. Publish the missing release with `gh release create "$tag" --verify-tag --title "VVTerm $version" --notes-file -`, passing the notes on stdin.
6. Read back the published notes and tag. Report the release URL and commit. After an interrupted publish, check GitHub before retrying.
