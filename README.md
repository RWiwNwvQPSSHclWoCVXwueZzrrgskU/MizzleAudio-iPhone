# Mizzle Audio for iPhone

A music player for your own files. It plays them right where they are on your iPhone, with no account, no ads and no tracking.

Version 0.1.8, for iOS 17 or later. Free and open source. There is a [Mac version](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/MizzleAudio) too.

## What it does

- Plays MP3, M4A, FLAC, WAV, AIFF, AAC, ALAC, CAF and M4B from any folder in the Files app. Your files are never moved or changed.
- Browses by album, artist, newest or track, with an A to Z strip. Search shows the albums or the songs it finds.
- Plays albums in track number order, disc by disc.
- No gap between songs when the two files match.
- A 24-band equaliser with 17 presets. It turns the level down to make room for boosts, so loud parts don't crackle.
- Six skins. Cover takes its colours from the album that is playing.
- Playlists, favourites, play next, shuffle and repeat.
- A sleep timer that fades out, or stops after the current song.
- Picks up where you left off.
- Works with the lock screen, headphone buttons, AirPlay and Bluetooth.

## Install it

It isn't in the App Store. You need a Mac with Xcode, and a free Apple Account is enough.

1. On this page choose **Code > Download ZIP** and unzip it.
2. Open **MizzleAudio.xcodeproj** in Xcode.
3. Click the blue project icon, then **MizzleAudio** under Targets, then **Signing & Capabilities**. Choose your own Team. If the bundle identifier is taken, change it to something of your own, and keep using the same one for updates.
4. Connect and unlock your iPhone. Turn on Developer Mode if you are asked to.
5. Choose your iPhone at the top of the window and press **Command-R**.

An app installed with a free account runs for 7 days. Press Command-R again to renew it. Your playlists and settings stay as long as you don't delete the app.

## Start listening

1. Tap **Choose music folder** and pick the folder that holds your albums.
2. Leave Mizzle open while it reads the album tags. You can play music meanwhile. This happens once, then only new and changed songs are read.
3. After adding music, use **Settings > Rescan music folder**.

Mizzle remembers the playlists and favourites of the last eight folders you chose. **Settings > Start again** erases everything Mizzle has saved, but never your music.

## Good to know

- Songs with different sample rates have a short gap between them, and some MP3s carry silence of their own.
- Newest goes by each file's date, which may not be the day you added it.
- Copy-protected files and surround sound aren't supported.
- There is no CarPlay screen. Playing over the car's Bluetooth works.
- It is an early version, tested by its maker on one iPhone. Keep a backup of your music, as you should anyway.

## Privacy

Mizzle doesn't connect to the internet or collect anything. The list of songs, playlists and settings stay on your iPhone.

## Checking the code

`bash check.sh` runs the core tests and builds the app without installing it. It needs Xcode.

## Licence

GNU General Public License, version 3. See LICENSE.
