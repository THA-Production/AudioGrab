# AudioGrab

A native macOS app (SwiftUI) that downloads audio from **YouTube, TikTok, Instagram, SoundCloud, Spotify and Apple Music** links as MP3, M4A, Opus, FLAC or WAV.

Paste or drag in one link or a whole batch — single tracks, YouTube playlists, Spotify/Apple Music albums and playlists all work. Files land in `~/Music/AudioGrab` by default, with title, artist and cover art filled in.

## How it works

| Source | What AudioGrab does |
| --- | --- |
| YouTube, YouTube Music, TikTok, Instagram (reels/posts), SoundCloud, and [1,000+ other sites](https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md) | Hands the link to **yt-dlp**, which grabs the best audio stream; **ffmpeg** converts it to the format you picked. |
| Spotify (track / album / playlist) | Reads the song names from Spotify's public embed page, finds each song on YouTube (preferring a result with the same length), downloads it, then writes Spotify's title, artist, album and cover art into the file. |
| Apple Music (song / album / playlist) | Same idea, using Apple's public iTunes Lookup API for song details and high-resolution cover art. |

Spotify and Apple Music streams are DRM-protected, so AudioGrab never downloads from them directly. This is the same approach as [spotDL](https://github.com/spotDL/spotify-downloader). No API keys or accounts are needed for any service.

### Why not RapidAPI / Apify?

The RapidAPI "YouTube MP3" API, the Apify Instagram actors and the hosted TikTok-Downloader-API are third-party web services. They need API keys, most of them cost money per request, and they break or disappear without warning. Most of them run yt-dlp on their own servers anyway. AudioGrab runs yt-dlp on your Mac instead, so it's free, private, has no rate limits, and can be fixed by updating yt-dlp (the app can do that for you).

## Instagram audio

Paste the link of a **reel, post or story** and AudioGrab saves its audio (Instagram often needs you signed in: Settings › Accounts › *Use cookies from your browser*). Files are named `<title> [<post id>]`, so two reels from the same account never overwrite each other. Posts without any sound get a clear message instead of an error, and any leftover video is cleaned up.

Instagram **sound pages** (`instagram.com/reels/audio/…`) work too: AudioGrab opens the page in a private, logged-out browser view (no account, nothing stored), reads the audio file Instagram's own player loads, and saves it. Instagram only shows some sounds to logged-out visitors, and what it shows is the sound's stored clip (often 10–100 seconds), not a full song. When a sound isn't available, click **Search by song name**: type what the page shows and AudioGrab finds the full song on YouTube and tags it (or paste the link of a reel that uses the sound). Profiles aren't supported.

## Stem separation (optional)

Split any downloaded song into **Vocals, Drums, Bass and Other**, plus an instrumental, using [Demucs](https://github.com/facebookresearch/demucs) running locally on your Mac. Click the stems button on a finished download, or turn on **Settings › General › Stem separation** to split every download automatically.

- Needs Apple Silicon. The first time you use it, AudioGrab downloads the engine (about 600 MB: Python, PyTorch and the model) into `~/Library/Application Support/AudioGrab/stems`. Nothing is installed system-wide, and **Settings › General** can remove it again.
- Stems are saved in a `Song (Stems)` folder, in the format chosen under Output (Original format uses FLAC, since stems have no original). The original song moves into that folder too (switch this off in Settings).
- A 4-minute song takes roughly a minute or two. Only one song is split at a time.
- **Drag songs from Finder into the window** to split them without downloading anything. Dropped songs are copied into the stems folder, never moved, and the stems go next to the song (or into the download folder if that place can't be written to).
- You can also **type a song name** into the link box (for example `mwira paris`): AudioGrab finds the song on YouTube and saves it with a proper title and artist.

## Requirements

- macOS 13 Ventura or newer (Apple Silicon or Intel)
- Xcode 15+ **or** the Command Line Tools (`xcode-select --install`), to build it
- [Homebrew](https://brew.sh), to install ffmpeg

## Easy install (no developer experience needed)

Double-click **`Install AudioGrab.command`**. It installs Apple's free Command Line Tools if they're missing, builds the app, downloads yt-dlp and ffmpeg into `~/Library/Application Support/AudioGrab/bin`, copies AudioGrab to Applications and opens it. No Homebrew needed. Step-by-step instructions for whoever receives this folder, including how to get past macOS's "unidentified developer" warning, are in **`START HERE.txt`**.

## Build and install manually

```bash
cd AudioGrab
bash scripts/build_app.sh
cp -R dist/AudioGrab.app /Applications/
```

You can also open `Package.swift` in Xcode and press ⌘R, or run it straight from the terminal with `swift run`.

For a build that runs on both Apple Silicon and Intel Macs (this needs full Xcode): `UNIVERSAL=1 bash scripts/build_app.sh`.

> If you copy the built app to a *different* Mac, Gatekeeper will block it the first time because it's only ad-hoc signed. Right-click it, choose **Open**, then confirm.

## First launch

AudioGrab needs two free command-line tools. The window shows a setup banner until both are found.

1. **yt-dlp**: click **Install yt-dlp** in the banner. AudioGrab downloads the official build from GitHub into `~/Library/Application Support/AudioGrab/bin` and keeps it up to date. If you already have it from Homebrew (`brew install yt-dlp`), that copy works too.
2. **ffmpeg**: run `brew install ffmpeg`, then click **Check Again**.

AudioGrab looks in `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin` and `~/.local/bin`. You can set custom paths in **Settings › Tools**.

## Using it

- **Paste** a link into the field and press Return, or click **Paste** to take everything on the clipboard. Many links at once are fine.
- **Drag** links from Safari or Chrome onto the window.
- **⇧⌘V** pastes and downloads from anywhere in the app. **⇧⌘O** opens the download folder.
- Double-click a finished row to show it in Finder. Right-click any row to copy the link, see the yt-dlp log, retry, or remove it.
- Tracks you already downloaded from Spotify/Apple Music are skipped, so re-adding a playlist only fetches the new songs.

### Settings

- **General**: download folder, format (MP3 320 kbps by default), file-name template, cover art, playlist handling, number of simultaneous downloads.
- **Accounts**: use cookies from Safari, Chrome, Firefox, Brave, Edge… for content that needs you to be signed in.
- **Tools**: yt-dlp / ffmpeg status, versions, custom paths, update yt-dlp.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Sign in to confirm you're not a bot", Instagram "login required", private TikToks | Settings › Accounts › **Use cookies from** your browser (sign in to the site there first). For Safari, give AudioGrab Full Disk Access. |
| A site suddenly stopped working | Settings › Tools › **Update Now**. Sites change constantly and yt-dlp ships fixes within days. If you use the Homebrew copy, run `brew upgrade yt-dlp` instead. |
| Spotify/Apple Music matched the wrong version | Paste the YouTube link of the version you want instead. The duration filter catches most mismatches, but not all. |
| "ffmpeg not found" | `brew install ffmpeg`, then Settings › Tools › Check Tools Again. |
| Very long Spotify playlists are incomplete | Spotify's embed page only lists the first part of very large playlists. Split the playlist or add the remaining songs separately. |
| Something else | Right-click the row › **Show Log** to see yt-dlp's full output. |

## Project layout

```
Package.swift                     Swift package (macOS 13+, no dependencies)
Sources/AudioGrab/
  AudioGrabApp.swift              App entry, window, menus, quit handling
  Models/                         Platform detection, formats, settings, jobs, track info
  Services/
    DownloadManager.swift         Queue, concurrency, direct + matched download flows
    YTDLP.swift                   yt-dlp arguments and output parsing
    MetadataResolver.swift        Spotify embed + Apple Music / iTunes lookups
    Tagger.swift                  ffmpeg re-tagging and cover art for matched tracks
    ProcessRunner.swift           Async Process wrapper with line streaming + cancel
    ToolLocator.swift             Finds / installs / updates yt-dlp and ffmpeg
  Views/                          SwiftUI: main window, rows, setup banner, settings
scripts/
  build_app.sh                    Builds and signs dist/AudioGrab.app
  make_icon.swift                 Draws the app icon
```

## Research notes

What I looked at before building this:

- **yt-dlp** is what nearly every serious downloader on the [youtube-mp3-downloader](https://github.com/topics/youtube-mp3-downloader) topic uses (Arroxy, yt-grabber, YouTube-Music-Download…). It covers YouTube, TikTok and Instagram, gets several releases a month, and fixed TikTok and YouTube extraction again in 2026.
- **spotDL** and most projects on the [spotify-downloader](https://github.com/topics/spotify-downloader) topic (spotify-dl, savify, Spowlo…) work by reading Spotify metadata and downloading the matching song from YouTube. AudioGrab does the same, without needing a Spotify developer account.
- Native macOS front-ends like [swiftui-ytdl](https://github.com/downIoads/swiftui-ytdl) and [MacYTDL](https://github.com/section83/MacYTDL) confirmed the approach of installing and updating yt-dlp from inside the app.

## Please use it responsibly

Download content you own, content that's freely licensed, or content you have permission to save, and respect each platform's terms of service and your local copyright law. AudioGrab doesn't remove or get around DRM.

## Credits

Built on [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense) and [FFmpeg](https://ffmpeg.org) (LGPL/GPL), which are installed separately. The Spotify/Apple Music matching idea comes from [spotDL](https://github.com/spotDL/spotify-downloader).

The service logos in the link box and download list come from [Simple Icons](https://github.com/simple-icons/simple-icons) (CC0). Instagram, TikTok, YouTube, Spotify, Apple Music and SoundCloud, and their logos, are trademarks of their owners. AudioGrab only shows them to indicate which service a link comes from and is not affiliated with any of them. Stem separation uses [Demucs](https://github.com/facebookresearch/demucs).
