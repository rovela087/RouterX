# RouterX

RouterX is an Android companion app for router administration and network diagnostics.

<p align="center">
  <a href="https://github.com/rovela087/RouterX/releases/latest/download/RouterX.apk">
    <img src="https://img.shields.io/badge/Download-APK-black?style=for-the-badge&logo=android&logoColor=white" alt="Download RouterX APK">
  </a>
  <a href="https://github.com/rovela087/RouterX/releases/latest/download/RouterX.zip">
    <img src="https://img.shields.io/badge/Download-ZIP-D4AF37?style=for-the-badge&logo=zip&logoColor=black" alt="Download RouterX ZIP">
  </a>
</p>

**One tap APK download:** [RouterX.apk](https://github.com/rovela087/RouterX/releases/latest/download/RouterX.apk)

## Latest release

The links above always point to the files attached to the latest published GitHub Release. Each successful Android build publishes or refreshes these release assets automatically.

## Build and checks

Every push to `main`, or a manual run from the Actions tab, triggers the Android build workflow.

The workflow runs Flutter dependency installation, static analysis, tests, and a release APK build for ARM64 and ARMv7 Android devices. It then packages `RouterX.apk` and `RouterX.zip` and publishes both to the latest release.

[View GitHub Actions](https://github.com/rovela087/RouterX/actions)

## Compatibility and responsible use

Router administration features depend on the router model, firmware, local admin interface, and network permissions. Only access routers you own or are authorized to administer.

The APK is a release build for testing. Confirm app compatibility on your device before wider distribution.
