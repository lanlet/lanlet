# Independent Android build

Install Flutter 3.50, Dart 3.14, JDK 21 and the Android SDK (platform/build tools 36), accept the SDK licenses and make flutter, dart, keytool and Python 3 available on PATH. Flutter creates local.properties and installs its Gradle wrapper into the temporary Android project. The wrapper properties pin Gradle 9.5.0. No wrapper JAR, SDK path or keystore is shipped.

Use an independently controlled application ID and an existing signing key. Supply the following four variables from your local secret store: LANLET_RELEASE_KEYSTORE (file), LANLET_RELEASE_KEY_ALIAS, LANLET_RELEASE_STORE_PASSWORD and LANLET_RELEASE_KEY_PASSWORD. The builder rejects the official application ID and trial certificate.

From the project root:

```sh
python3 mobile/tool/build_apk.py --application-id org.example.ownapp --build-number 1 --output build/ownapp.apk
```

Replace the example ID with your own. For updates retain the same ID, signing certificate and a higher build number. The default preload manifest is empty. Repeat `--pack path/to/authorized.lanlet` to include permitted files; optionally pass `--first-launch pack.id`. Inspect the adjacent `.apk.json` and verify with Android SDK `apksigner verify --print-certs build/ownapp.apk`. Android WebViews and user libraries stay local to this installation. Settings and the scanner itself link to the bilingual scanner privacy notice.
