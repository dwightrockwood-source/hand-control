# Contributing to Hand Control

Thanks for wanting to help make Hand Control better! 🎉

## Reporting bugs or suggesting features

- Open an [issue](https://github.com/dwightrockwood-source/hand-control/issues) and describe what happened.
- Include your macOS version, your Mac model, and steps to reproduce if it's a bug.
- Screenshots help a lot.

## Pull requests

1. Fork the repo and create a branch for your change.
2. Build and test locally:
   ```bash
   ./build.sh
   open "build/Hand Control.app"
   ```
   The build runs the gesture tests in `Tests/` first — please keep them passing and add tests for new gestures.
3. Keep the existing look and feel, and keep changes focused.
4. Please don't commit secrets, signing keys, certificates, or personal settings.
5. Open a pull request with a short description of what changed and why.

## Code style

- Swift 5 + AppKit, targeting macOS 13.
- Prefer simple, readable code and native macOS controls.

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
