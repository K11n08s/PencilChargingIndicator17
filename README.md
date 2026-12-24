# PencilChargingIndicator17

An Apple Pencil style charging indicator for jailbroken iPhones on iOS 15 – 17 (rootless).

Plug in your iPhone and a pill slides in below the Dynamic Island or notch. It shows your device name first, then the battery and percentage.

This is an independent rewrite inspired by [shiftcmdk](https://github.com/shiftcmdk)'s 2019 tweak PencilChargingIndicator. It is not affiliated with or endorsed by the original author, and it contains none of the original code or artwork.

## Features

- Optionally hides the built-in iOS charging animation
- Separate switches for the Home Screen, Lock Screen and apps
- Six styles: light, dark and automatic, each solid or blurred
- Custom charging message
- Low battery indicator at 20% and 10%
- Faster animations and interface rotation
- Live preview from Settings

## Compatibility

| | |
| --- | --- |
| iOS | 15.0 – 17.x |
| Jailbreak | Rootless, e.g. Dopamine |
| Architectures | arm64, arm64e |
| Tested on | iPhone 14 Pro Max, iOS 17.2.1 |

The indicator was confirmed on that device with an earlier build. *Hide iOS Charging Animation* and the redrawn battery are new in 1.4.0 and still need confirmation. Other devices and versions are untested. RootHide needs a converted package.

## Installation

1. Download the `.deb` from the Releases page.
2. Install it with Sileo, Zebra or Filza. ElleKit and PreferenceLoader are required.
3. Respring.
4. Open **Settings → Pencil Charging Indicator**.

Remove the original PencilChargingIndicator (`com.shiftcmdk.pencilchargingindicator`) first if it is installed. The two packages conflict.

## Building

### GitHub Actions

Builds are started by hand; pushing changes does not trigger anything.

1. Open **Actions → Build and Release → Run workflow**.
2. Enter a new version, or leave it blank to use the one in `control`.
3. The workflow builds the package and publishes it as a release.

### Theos

```sh
make package FINALPACKAGE=1
```

Use macOS with Xcode for this. Theos on Linux may produce an arm64e slice with the old ABI, which iOS 15 and later do not load.

### Linux, without Theos

You need Python 3, `dpkg-deb`, an [iOS toolchain](https://github.com/L1ghtmann/llvm-project/releases) and an [iPhoneOS SDK](https://github.com/theos/sdks).

```sh
TC=/path/to/toolchain/bin SDK=/path/to/iPhoneOS16.5.sdk scripts/build-linux.sh
```

The package is written to `packages/`. Read the note at the top of `Tweak.m` before changing the code: some Objective-C features are off limits with this build, and the script rejects binaries that use them.

## How it works

Battery changes come from IOKit power source notifications. Private SpringBoard methods are checked at runtime before use, so if one is missing, only the related feature stops working.

| Hook | Purpose |
| --- | --- |
| `SBSystemApertureController`, `SBSystemApertureViewController` | Hide the charging animation in the Dynamic Island |
| `CSCoverSheetViewController` | Hide the large battery on the Lock Screen |
| `SBAlertItemsController` | Replace the low battery alert |

## Troubleshooting

- **The iOS animation still appears:** check that *Hide iOS Charging Animation* is on. If it is, open an issue with your device and iOS version.
- **Respring loop:** reboot, disable tweak injection in your jailbreak app, jailbreak again and remove the package.

## Credits

- [shiftcmdk](https://github.com/shiftcmdk) for the original idea and animation design

## License

[MIT](LICENSE)
