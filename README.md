# Lanlet independent build

The source edition contains the reference Host, clients, CLI and packaging tools. Its default library is empty. Runtime artwork consists of neutral rectangles. An original MIT example is in `examples/counter/`. The package, Host service and discovery specifications are in `skills/lanlet-skill/references/`.

## Build the CLI and an application package

Install a native Dart SDK (the core lockfile was restored with Dart 3.14). From the extracted root, run the following on Linux/macOS:

```sh
(cd core && dart pub get --enforce-lockfile)
./lanlet pack examples/counter counter.lanlet
./lanlet check counter.lanlet
```

On Windows use `dart core/bin/lanlet.dart` in place of `./lanlet`. To build a standalone CLI, run `dart compile exe bin/lanlet.dart -o lanlet` in `core/` (use `lanlet.exe` on Windows).

## Android

See [independent Android build](mobile/README.md). This tree requires an independently owned application ID and signing key. Keep your local passwords and keystore outside the checkout.

## Windows and Linux

From the project root on the corresponding x64 platform, run one of:

```sh
python3 tools/build-portable.py --platform linux --version 0.4.7 --no-packs --output build/independent.tar.gz
```

```powershell
py -3 tools/build-portable.py --platform windows --version 0.4.7 --no-packs --output build/independent.exe
```

The Windows builder uses a native Windows x64 Dart SDK and the system .NET Framework 4.x C# compiler. Pass `--dart PATH` if the native SDK executable is outside PATH. On Linux use Python 3.9+ and Linux x64 Dart. Add `--offline` to use a previously populated dependency cache. To ship authorized packs, replace `--no-packs` with repeated `--pack path/to/file.lanlet` and optionally `--first-launch pack.id`. Windows signature and publisher identity must be supplied separately by the builder. The launchers retain Lanlet's product, profile, single-instance and autostart identifiers. Use a separate test OS account for side-by-side trials. A co-installable fork needs its own identifiers, data locations and registration names on both desktop platforms.

## Back up or uninstall

This published source snapshot builds the earlier desktop layout. For Windows or Linux installations built from it, turn off sign-in startup, stop the Host, and save the data folder before removing program files. Its default location is `%LOCALAPPDATA%\Lanlet` on Windows or `~/.lanlet` on Linux. A standalone Windows CLI defaults to `%USERPROFILE%\.lanlet`. If you set `--data` or `LANLET_DATA`, use that directory. On Android, save app-specific files and then uninstall through Android app information. [Desktop removal and migration](desktop/README.md#back-up-migrate-or-uninstall) · [Android removal](mobile/README.md#uninstall-on-android) · [中文说明](https://lanlet.org/docs/#uninstall)

## Verify

```sh
(cd core && dart pub get --enforce-lockfile && dart analyze && dart test --concurrency=1)
(cd mobile && flutter pub get --enforce-lockfile && flutter analyze --no-pub && flutter test --no-pub --concurrency=1)
node --test tests/desktop-startup-ui.mjs
```

Use an isolated network namespace or a clean environment where the test ports are free. Run the Node.js UI regression separately using the third command above. Build dependencies need network access on an empty cache. Existing lockfiles identify the Dart dependencies. Flutter 3.50 / Dart 3.14 and JDK 21 were used for the Android toolchain.

## Rights and distribution inputs

The root MIT LICENSE applies to original Lanlet code, specifications, tools, the example and generated placeholders. Flutter-derived project templates retain their BSD notice in `docs/Flutter-LICENSE.txt`. Dependency and ML Kit notices are in `docs/THIRD-PARTY-NOTICES.txt`. Android brings in Google ML Kit Barcode Scanning 17.3.0 and bundled models under Google's terms. The Flutter and dependency notices also accompany compiled APKs. Review the scanner privacy page and store disclosures for your build and distribution channel.

To build a Pig Wash edition, obtain a redistributable completed game package and its notices directly from the game owner. Check its declared ID, version and SHA-256, then provide that file with `--pack`. Games, logos, fonts, media and official signing credentials each require their own rights. The source snapshot supplies none of those official inputs. Its synthetic test packages live only under test directories. Their legacy IDs exercise upgrade behavior. Their content is a one-paragraph fixture. `tools/prepare-assets.py` documents and regenerates those fixtures and the neutral graphics; the frozen copies can be used directly. Regeneration used Pillow 12.3.0. Replace these graphics with your own artwork when appropriate.

The ZIP central-directory reader in `core/lib/src/zip_reader.dart` is adapted from `offline-game-hub/packages/gpk/lib/gpk.dart` at `ac6c6afd765b3f6c20e766d411436340d157d94a`. The original reader and this adaptation use the MIT License, Copyright (c) 2026 Lanlet contributors. This grant includes the reader compiled into the 0.4.7 Linux and Windows CLI binaries. The distribution notice preserves its provenance, copyright and license text. See [component notices](docs/THIRD-PARTY-NOTICES.txt).
