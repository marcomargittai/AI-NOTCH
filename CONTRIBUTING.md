# Contributing to AI NOTCH

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Report a bug or a crash

- **Crash:** after a crash, AI NOTCH restarts itself and offers a **Report** button. It opens a pre-filled issue here with the crash details. Add what you were doing, if you know.
- **Bug:** open an issue with the **Bug report** template: what you did, what you expected, what happened, and your Mac model and macOS version. A screenshot or screen recording helps a lot.

## Suggest an idea

Open an issue with the **Feature idea** template. Describe the moment you'd use it, not just the feature.

## Make a change

1. Fork the repository and create a branch.
2. Build and run your copy:
   ```bash
   ./install.sh
   ```
   Requirements: macOS 14+, Apple silicon, Xcode command line tools (`xcode-select --install`).
3. For logs while you work:
   ```bash
   AI_NOTCH_DEBUG=1 ~/Applications/"AI NOTCH.app"/Contents/MacOS/AINotch
   ```
4. Open a pull request: what it changes, why, and how you checked it (screenshots for anything visual).

## Ground rules

- **Smooth beats clever.** Opening and closing the notch must stay smooth: nothing heavy may run during its animation.
- **Privacy.** The app makes no network requests of its own and never stores prompts' tool inputs or outputs. Keep it that way.
- **Small, focused changes** are easiest to review.

By contributing you agree that your contributions are licensed under the MIT license.
