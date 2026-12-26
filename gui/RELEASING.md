# Releasing the Mac gui

## Notarization credentials

`release.sh` notarizes with the keychain profile `star` (unless `APPLE_API_KEY_PATH` is set, as on CI).
To set the profile up on a new Mac:

1. Sign in to appleid.apple.com.
2. In the Sign-In and Security section, select App-Specific Passwords.
3. Select Generate an app-specific password (or the Add button) and follow the steps on screen.
4. Store it in the keychain, with your own Apple ID in place of `<apple-id>`. The command asks for the
   password:

       xcrun notarytool store-credentials star --apple-id <apple-id> --team-id G3L75S65V9

Never put the password, or the account it belongs to, in the repository.
