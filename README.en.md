# VoiceInk — GdUniverse Edition

[简体中文](README.md) · [Releases](https://github.com/GdUniverse/VoiceInk/releases) · [Source](https://github.com/GdUniverse/VoiceInk/tree/gduniverse) · [Upstream](https://github.com/Beingpax/VoiceInk)

[![Releases](https://img.shields.io/github/v/release/GdUniverse/VoiceInk?label=Release&color=0969da)](https://github.com/GdUniverse/VoiceInk/releases)
[![Release workflow](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml/badge.svg?branch=automation)](https://github.com/GdUniverse/VoiceInk/actions/workflows/release.yml)
[![GPLv3](https://img.shields.io/badge/license-GPLv3-26734d)](https://www.gnu.org/licenses/gpl-3.0.html)

VoiceInk turns speech into text on macOS. Thank you to [Prakash Joshi Pax](https://github.com/Beingpax) and the contributors who created and open-sourced [VoiceInk](https://github.com/Beingpax/VoiceInk). [GdUniverse](https://github.com/GdUniverse) maintains this unofficial edition independently, with no affiliation or endorsement from the original team. Visit the [official website](https://tryvoiceink.com) or [support the author by purchasing a license](https://tryvoiceink.com/buy).

**[Download VoiceInk.zip](https://github.com/GdUniverse/VoiceInk/releases/latest/download/VoiceInk.zip)** · Apple Silicon · macOS 15+ · [Release notes and corresponding source](https://github.com/GdUniverse/VoiceInk/releases/latest)

> [Version 2.31 · Build 231](https://github.com/GdUniverse/VoiceInk/releases/tag/local-v2.31-b231) passed the [cloud build and tests](https://github.com/GdUniverse/VoiceInk/actions/runs/53023363421) and [isolated update checks before signing and publication](https://github.com/GdUniverse/VoiceInk/actions/runs/53033948428). Dictionary sync was tested with simulated devices in isolated folders. Cloud sync between physical Macs remains unverified.

## Choose an edition

| Edition | Installation and updates | Dictionary sync |
| --- | --- | --- |
| [Official distribution](https://tryvoiceink.com) | Official downloads, updates and support under the author’s terms | Official iCloud / CloudKit integration |
| [Upstream local build](https://github.com/Beingpax/VoiceInk/blob/main/BUILDING.md) | Build again to update | Local only |
| **GdUniverse Edition** | Download from this fork, then update through Sparkle | Optional folder in iCloud Drive or another local sync provider |

This edition uses upstream’s local build mode. It includes no official license or support. You need no development tools, GitHub account, token, signing key or Apple developer account to install or update. Cloud storage, models and online services you choose have their own terms.

## First installation

For **Apple Silicon Macs running macOS 15 or later**.

1. If you already use VoiceInk, back up important data, finish any recordings or transcriptions and quit the app. This edition keeps the app name and bundle identifier, so versions may share settings and local data. Run one at a time. Switching from a local build requires one manual installation.
2. Open [GdUniverse/VoiceInk Releases](https://github.com/GdUniverse/VoiceInk/releases). Choose the application ZIP containing `VoiceInk.app`. GitHub’s `Source code` archives contain source files. Extract the ZIP and move the app to Applications before launching it.
3. Grant permissions such as Microphone and Accessibility as needed. The app is ad-hoc signed and lacks Apple Developer ID signing and notarization. macOS may block first launch or request permissions again after updates. Consult [Apple’s guide](https://support.apple.com/en-us/102445) only if you trust the source. Stop if macOS warns of malware or damaged files. Keep system security protections enabled.

## Updates

Under **Settings → General**, use **Check for Updates** or change the automatic check and download preferences. Both default to on and respect existing preferences. Disable automatic downloads to review updates first. Manual checks remain available when automatic checks are off.

- While VoiceInk is running, Sparkle checks about every four hours by default. Updates download in the background and install on normal quit. An installation requiring a restart waits for recording, transcription, assistant and history tasks to finish. macOS may ask for authorization.
- The feed is fixed to `appcast.xml` in this fork’s latest release. The app embeds only the public verification key. It requires EdDSA signatures on the feed and the ZIP and verifies the archive before extraction. Invalid configuration or signatures stop the update without switching to upstream. Verify the source of the first download separately.
- Releases track stable upstream versions. A fork revision can raise the build number without changing the upstream version. Check the release notes and build number. If an update fails, keep your working copy and check network access and folder permissions. If the update channel breaks, read the release notes before manually installing a trusted copy.

## Sync dictionaries across Macs

**Off by default.** Only custom vocabulary and replacement rules sync. Recordings, transcripts, usage statistics, API keys, models and other settings stay outside this feature. VoiceInk keeps its local database and can use it offline.

1. Open **Settings → Dictionary Sync → Sync with a Folder**. Choose a trusted folder in your personal iCloud Drive. Local folders managed by OneDrive, Dropbox or Nutstore may also work, depending on the client.
2. Review the local, folder, added, duplicate and conflict counts before choosing **Merge**. VoiceInk creates a `VoiceInk Dictionary` subfolder. Wait for your provider to upload it. Select the **same parent folder** on each additional Mac and review the merge.
3. Sync runs at startup, after dictionary changes and when folder changes are detected. Use **Sync Now** to refresh. **Last Folder Sync** records the local merge. Your provider handles delivery to other Macs.
4. Offline edits merge by entry. Use **Review Conflicts** to choose a value, edit it or delete the entry. Concurrent edits and deletions stay inactive pending review, as do rules that would close a replacement loop. If files are pending download, damaged or inaccessible, keep the files and check the provider and permissions before trying again.
5. Turning sync off preserves both copies. **Change Folder** previews a merge of your current local dictionary into the new folder and leaves the old folder intact.

**Privacy**　The JSON files are readable and include dictionary entries, random device identifiers, version information and deletion markers. Keep them in a private folder. Avoid editing or deleting the files manually. Keep live databases outside cloud storage. Folder sync writes only to local storage and the selected directory. It sends no dictionary data to GitHub or the maintainer. Your chosen storage provider handles cloud transfer and storage.

## Source and licensing

- [automation](https://github.com/GdUniverse/VoiceInk/tree/automation) is the default branch for release automation and download instructions. [main](https://github.com/GdUniverse/VoiceInk/tree/main) tracks upstream. [gduniverse](https://github.com/GdUniverse/VoiceInk/tree/gduniverse) holds the fork’s features. Development commits do not automatically become stable releases.
- See the [fork changes](https://github.com/GdUniverse/VoiceInk/blob/gduniverse/FORK.md). For a specific binary, use the corresponding source, change records and build instructions identified in its release. Branches may have moved on.
- VoiceInk and these modifications follow [GNU GPLv3](https://www.gnu.org/licenses/gpl-3.0.html). Thanks to [Sparkle](https://github.com/sparkle-project/Sparkle), [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [FluidAudio](https://github.com/FluidInference/FluidAudio) and the other contributors. Third-party components and models retain their respective licenses. See the [upstream acknowledgments](https://github.com/Beingpax/VoiceInk#acknowledgments) and the notices for each release.

[Maintenance and recovery (Chinese)](MAINTAINING.md)
