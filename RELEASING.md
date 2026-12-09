# Releasing

1. **Version:** bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in
   `project.yml`.
2. **Check:** `make test` and `make selftest` pass. Run the AI evaluations
   (`Evals/README.md`) if prompts or models changed.
3. **Build the DMG:**

   ```sh
   export DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"
   export NOTARY_PROFILE=solderbird-notary   # see step 4
   make release
   ```

   Without the two variables you get an ad-hoc signed DMG for testing.
4. **Publish:** tag the version and attach the DMG to a GitHub release:

   ```sh
   gh release create v0.1.0 build/release/Solderbird-0.1.0.dmg --title "Solderbird 0.1.0" --notes "…"
   ```

   The website's Download button points at the latest release, so it
   follows on its own.

   The notary profile is made once, by a person (it needs an app-specific
   password from appleid.apple.com):
   `xcrun notarytool store-credentials solderbird-notary --apple-id <Apple ID> --team-id <TEAMID>`

The app uses the hardened runtime and no sandbox (it doesn't need one: it only
reads and writes files the user picks and talks to the AI provider with the user's own key).

Still to set up before the first public release:
- Sparkle auto-updates (needs an EdDSA key pair and an appcast feed, which
  needs public release downloads).
