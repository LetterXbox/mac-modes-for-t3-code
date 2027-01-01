# Publishing updates

Every stable GitHub release must include `appcast.xml` alongside its final notarized, stapled ZIP. Sparkle reads the latest release asset, so a missing feed breaks checks for existing installations. Publish both assets together from a draft.

Use a strictly increasing build number. Sign the final ZIP with Sparkle’s `sign_update` and the dedicated Mac Modes key. Use its exact signature and byte length in the enclosure. Include the bundle identifier in the channel, the numeric build in `sparkle:version`, the display version in `sparkle:shortVersionString`, and the versioned HTTPS download URL. Sign the completed XML with the same tool. Verify both signatures against the public key embedded in the installed release. After publishing, compare both downloads with the signed files.

Keep the private key in the signing keychain. Losing it can require users to reinstall manually. Forks must replace the feed URL, public key and bundle identifier before distributing builds.
