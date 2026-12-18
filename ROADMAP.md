# ToonReader Roadmap

Last updated: 2026-12-16

## Working / confirmed
- [x] Embedded Toongod browsing without routinely leaving the app for Safari.
- [x] Block known ad networks and remove the identified Toongod top/bottom ad containers.
- [x] Keep popup/new-window handling inside the embedded browser.
- [x] Locally persist the Reading List through normal app restarts.
- [x] Update one saved series entry when moving to another chapter in that series.
- [x] Track reading progress and restore an approximate scroll position when reopening a saved chapter.

## Current update
- [ ] Hide ToonReader address/navigation controls while scrolling down.
- [ ] Reveal controls while scrolling up.
- [ ] Tap non-interactive reading space or comic images to toggle controls.
- [ ] Keep a slim reading-progress indicator visible in immersive mode.
- [ ] Verify controls reappear at the top of a chapter and do not interfere with links.

## Next improvements
- [ ] Add previous-chapter and next-chapter navigation.
- [ ] Consider optional automatic next-chapter loading, with a user setting.
- [ ] Add a keep-screen-awake option while reading.
- [ ] Add reader preferences (for example, default immersive mode and display behavior).
- [ ] Repair and test the image collection / offline chapter download bridge.
- [ ] Persist and reload Offline Library metadata across app restarts.
- [ ] Improve offline chapter management (delete, rename, and storage visibility).
- [ ] Remove the temporary Page Inspector after ad behavior is considered stable.
- [ ] Improve loading, navigation, and error feedback.

## Regression checks after each update
- [ ] App builds successfully in GitHub Actions.
- [ ] Toongod opens and stays inside ToonReader.
- [ ] Top and bottom ad slots remain removed; no blank reserved ad blocks return.
- [ ] Reading List survives closing and reopening the app.
- [ ] Moving to the next chapter updates the existing series entry.
- [ ] Saved reading progress still restores correctly.
- [ ] Immersive controls hide/reveal/toggle reliably without blocking page links.