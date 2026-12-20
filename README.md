# PhotoCopy for Mac

PhotoCopy imports photos and videos from an iPhone over USB into folders on a Mac or external drive. Choose which months to copy, estimate the space you need, and resume an interrupted transfer using the same destination.

[Русский](docs/README.ru.md) · [Releases](https://github.com/spolesciuc/PhotoCopy/releases)

## Requirements

- macOS 14 or later and an iPhone connected with a data-capable USB cable.
- Enough space on the destination drive. FAT32 cannot hold individual files of 4 GiB or more. Use an exFAT drive or a folder on the Mac for those files.
- The app supports English, Russian, Spanish and Turkish. Use the language menu in the main window.

## Import

1. Open **PhotoCopy**, connect and unlock the iPhone, and tap **Trust** if prompted. Wait for the file list to load.
2. Choose a destination folder. Disable **Include videos** if you want photos and their available Live Photo clips only.
3. Open **Choose months**. Select individual months or an entire year. **Fit to free space** selects whole months, starting with the newest. On FAT32, you can defer oversized files and save them separately.
4. Apply your selection and click **Copy selection**. Files are organized by year and month of capture, such as `2025/08/IMG_1234.HEIC`.
5. To resume after a disconnect or stop, reconnect the iPhone and copy the same selection to the same folder. PhotoCopy checks completed files against the SHA-256 checksums in `.photocopy-v1.jsonl` before skipping them. Keep that file with the archive.

The USB catalog covers files made available by the iPhone. Originals stored only in iCloud and photos in protected albums can be absent. Live Photo components are saved as separate files when available. Albums and edit history are outside the scope of the archive.

## Large files and deletion

**Large files** searches the USB catalog by name, media type and minimum size. Video previews read data over USB. Photo previews use temporary files. **Save a copy** lets you save and verify one item in a separate folder.

Deletion requires a verified copy and a separate confirmation. When USB deletion is supported, PhotoCopy compares the original against the backup again before requesting deletion. The optional **Check Photos on Mac** action searches for a single exact match if USB deletion is unavailable. That action needs access to the Mac photo library. If iCloud Photos is enabled, deletion through Photos syncs to linked devices. [Apple’s guide to deleting photos](https://support.apple.com/en-us/104967).

The copy log stays in the destination folder. It records relative paths, byte counts, checksums and hashed file identifiers.

## Code layout

- \`Sources/PhotoCopy/Devices\` reads the iPhone catalog, handles USB transfers and previews, and checks optional Photos matches.
- \`Sources/PhotoCopy/Import\` manages destination settings, date selection and batch progress.
- \`Sources/PhotoCopy/Inspection\` handles large-file browsing and verification before deletion.
- \`Sources/PhotoCore/Archive\` owns archive paths, the copy log, writes and checksum verification.

## Build

Install the Xcode command-line tools or Xcode with a macOS SDK. The app uses SwiftUI, ImageCaptureCore, AVFoundation, PhotoKit and CryptoKit.

```sh
swift test
./build.sh
```

The script creates an ad hoc signed app and a ZIP under `dist/`. The release ZIP targets Apple Silicon and is ad hoc signed. You can build and run the app locally if Gatekeeper blocks the download.
