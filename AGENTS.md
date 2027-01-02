# Pelican Reader

## Keep the first-launch tutorial current

Every new feature and every change to existing controls or flows must update the first-launch tutorial alongside the app. Check that the tutorial covers the changed behavior and that its Settings replay still works. Include this coverage in automated tests and the interactive review below.

## Interactive review for every feature change

Before calling a feature change complete, run the relevant automated tests and do a separate, interactive walkthrough of the updated app. Follow the simulator setup in [CONTRIBUTING.md](CONTRIBUTING.md). Use an isolated library with realistic fictional content. Keep personal accounts, private screenshots and device data out of the repository.

- Start where a reader would naturally begin. Decide what to try next from the screen in front of you. Complete the main task, try a related flow, and check how to undo, dismiss or recover. Include relevant empty, long-content, offline or relaunch states.
- Evaluate both usability and aesthetics. Check discoverability, labels, feedback, tap targets, visual hierarchy, spacing, contrast, clipping and transitions. Inspect the interaction with nearby features. Check compact layouts and dark mode when relevant.
- Fix issues you find, then walk through the affected flow again. Passing automated tests or reviewing screenshots from a scripted test alone does not satisfy this check.
- Record what you tried, what felt awkward, changes made, and what remains unverified in the local session journal. Report the interactive result separately from automated coverage. If interaction is blocked, state the blocker and leave this check open.
