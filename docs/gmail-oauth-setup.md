# Gmail capture — OAuth setup (v1.3.0)

Email auto-capture (spec §2.3) signs in with Google and reads Gmail with the
read-only scope `gmail.readonly`. It needs a Google Cloud OAuth registration;
without it the app shows "Email sync not configured" and never attempts
sign-in. SMS capture does not depend on any of this.

## Registration (done 9 Dec 2026, account gunahacker7@gmail.com)

- Google Cloud project: **Kanakku** — project ID `handy-outpost-517121-m9`
- Gmail API: enabled
- OAuth consent screen: External, Testing mode, test user
  gunahacker7@gmail.com, scope `gmail.readonly`
- Android OAuth client "Kanakku Android": package `in.kanakku.kanakku`,
  SHA-1 `e33aa565f59d3ec275784dd5425f677a81bde849` (release key)
- Web OAuth client "Kanakku Web": client ID
  `239656056496-1jv5h0k7c5opg20e1gg48a1htkhrk758.apps.googleusercontent.com`
  (a client ID is an identifier, not a secret; it ships inside the app)

## Building with email sync enabled

Pass the Web client ID at build time:

```sh
flutter build apk --release --split-per-abi \
  --dart-define=GMAIL_WEB_CLIENT_ID=239656056496-1jv5h0k7c5opg20e1gg48a1htkhrk758.apps.googleusercontent.com
```

## Build environment note (this VM)

Gradle must use the warm dependency cache: run builds with
`GRADLE_USER_HOME=/home/hatch/.gradle` and `JAVA_HOME=/home/hatch/jdk`.
Without the Gradle home override the daemon starts against an empty cache
and the client reports "A new daemon was started but could not be
connected to" after ~10 minutes.
