# RouterX

RouterX is an Android router-administration companion app built with Flutter and Dart.

## Current starter features

- Modern dark dashboard
- Editable router admin address
- Router administration entry point placeholder
- Quick-tool cards for connected devices, Wi-Fi settings, speed test, and network security
- Clear notice that router controls depend on model and manufacturer support

## Build with GitHub Actions

Every push to `main`, or a manual run from the Actions tab, triggers the Android build workflow.

1. Open the **Actions** tab.
2. Select **Build RouterX APK**.
3. Choose **Run workflow** if needed.
4. Open the completed workflow run.
5. Download the `RouterX-android-apk` artifact.

The APK is an unsigned release build suitable for testing. Play Store distribution requires a properly signed Android App Bundle.

## Important compatibility note

RouterX cannot guarantee identical controls for every router. Device lists, Wi-Fi changes, client blocking, bandwidth controls, and reboot depend on the router's supported local admin interface, API, firmware, and network permissions. Only manage routers you own or are authorized to administer.


Project source migrated to this repository.
