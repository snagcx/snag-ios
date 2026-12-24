# Release checklist

1. `swift test` and `swift test --parallel`: all pass.
2. `swift test --sanitize=thread` and `--sanitize=address`: no reports.
3. `swift build -Xswiftc -strict-concurrency=complete`: no warnings.
4. `xcodebuild -scheme Snag-Package -destination 'generic/platform=iOS Simulator' build` and
   `-destination 'generic/platform=iOS'`: succeed.
5. Example app: `xcodebuild -project Example/SnagExample.xcodeproj -scheme SnagExample -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`.
6. `plutil -lint Sources/Snag/PrivacyInfo.xcprivacy Sources/SnagAds/PrivacyInfo.xcprivacy`.
7. Backend changes the release depends on are deployed first (0.2.2: the `explicit` purchase flag and ownership rule).
8. Bump `Snag.sdkVersion`, the README pin and CHANGELOG.
9. Tag `X.Y.Z`, push, create the GitHub release.
10. Update the docs site and dashboard onboarding pins; release Android, React Native and Flutter in that order if
    they changed.
