# Mizzle Audio for iPhone

A music player for your own files. It plays them right where they are on your iPhone, with no account, no ads and no tracking.

Version 1.12.9, for iOS 17 or later. Free and open source. There is a [Mac version](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/MizzleAudio) too.

## What it does

- Plays MP3, M4A, FLAC, WAV, AIFF, AAC, ALAC, CAF and M4B from any folders in the Files app, several at once, USB drives included. Your files are never moved or changed.
- Browses by album, artist, newest or track, as a list or two or three albums across, with an A to Z strip. Search shows the albums or the songs it finds, and matching genres. Playlists has a page of every genre.
- Covers appear as you scroll. **Gather all covers** in Settings has them all ready first, for a big collection or a USB drive.
- Tap the artist or album in the player to go straight to it in your library.
- Drag the songs in Up Next into any order, without changing your saved playlists.
- Albums and playlists show their total playing time. Settings lists any files whose tags are missing or couldn't be read.
- Track information shows the filename, location, codec, bitrate, bit depth, sample rate and size.
- Plays albums in track number order, disc by disc.
- No gap between songs when the two files match.
- A 24-band equaliser with 17 presets. Slide, step by half a dB, or type the exact number. It turns the level down to make room for boosts, so loud parts don't crackle.
- A separate sound for each output, so headphones, car and speaker keep their own settings.
- Midnight, for late listening: deep bass and bright treble, with quiet parts brought up and loud parts held back. Your usual sound comes back when you switch it off.
- On an open iPhone Duo, the library and player sit side by side and can swap sides. Or fill the screen with all your album covers, from the button above them, or with the one that's playing.
- Six skins. Cover takes its colours from the album that is playing.
- Playlists you can add to from the player or with a swipe, search and put in order, even while they're playing, favourites, play next, shuffle and repeat. Recently played and Most played fill themselves in, Surprise me picks an album, and Forgotten music picks one you've never played.
- Crossfade between songs, except on albums playing in order.
- **With [Mizzle Audio for Mac](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/MizzleAudio) 1.11.0 or later**, on the same Wi-Fi:
  - **Remote:** see what the Mac is playing, with its cover, and control it: play, pause, skip, position, shuffle, repeat and volume.
  - **The Mac's whole library on your iPhone**, even with no music on it. A button beside the search box changes between the two libraries, and each has its own playlists and history.
  - **Listen on either one:** play it on the Mac, or have the songs sent to the iPhone as they're needed. It works with the screen locked.
  - **Keep on this iPhone:** copy the Mac's albums or playlists to the iPhone, to play anywhere with no Mac or Wi-Fi. They go in **From the Mac**, inside Mizzle's own folder in the Files app, and join the iPhone's own library. Tick several albums with **Select** to keep them all at once. A bar shows how the copying is going and says when it's finished.
  - **Carry on with the same song:** bring it from the Mac to the iPhone, or send it the other way, from the same spot. Both need 1.12.7.
- **Bookmarks**: save a moment in a long set, name it, and jump back to it.
- **Smart Playlists**: lists that fill themselves from rules, such as sets over an hour you've never played.
- **Music Library Statistics**: albums, artists, playing time, space by format and your most played. **Rewind** shows your listening year. It's off until you turn it on, and stays on this iPhone. [More about both](NEW-FEATURES.md).
- **Time-based playback**: choose how long, and it makes a mix of whole songs that stops after the last one.
- A sleep timer that fades out, or stops after the current song.
- Picks up where you left off, and remembers your place in every recording over 20 minutes. Continue listening shows the unfinished ones, with how much is left.
- Works with the lock screen, headphone buttons, AirPlay and Bluetooth.

## Install it

It isn't in the App Store. You need a Mac with Xcode, and a free Apple Account is enough.

1. On this page choose **Code > Download ZIP** and unzip it.
2. Open **MizzleAudio.xcodeproj** in Xcode.
3. Click the blue project icon, then **MizzleAudio** under Targets, then **Signing & Capabilities**. Choose your own Team. If the bundle identifier is taken, change it to something of your own, and keep using the same one for updates.
4. Connect and unlock your iPhone. Turn on Developer Mode if you are asked to.
   For an iPhone Duo, use Xcode 27.1 or later so Mizzle can fill the open screen.
5. Choose your iPhone at the top of the window and press **Command-R**.

An app installed with a free account runs for 7 days. Press Command-R again to renew it. Your playlists and settings stay as long as you don't delete the app.

## Start listening

1. Tap **Choose music folder** and pick the folder that holds your albums. It can be anywhere in the Files app, including a USB drive.
   No folder yet? Choose **Use Mizzle's own**. It starts with a little sample music, and you can add yours in Files under **On My iPhone > Mizzle Audio**, or from the Finder on a Mac.
2. Leave Mizzle open while it reads the album tags. You can play music meanwhile. This happens once, then only new and changed songs are read.
3. Add more folders, or remove one, under **Settings > Music folders**. Removing one never deletes any files.
4. After adding music to a folder, use **Rescan music folders**.

If a drive isn't plugged in, its songs step aside until it's back. **Settings > Start again** erases everything Mizzle has saved, but never your music.

Music you put in Mizzle's own folder is deleted if you delete the app, so keep another copy. **Settings > Delete the sample music** removes only the tunes that came with it.

## Good to know

- Songs with different sample rates have a short gap between them, and some MP3s carry silence of their own.
- Newest goes by each file's date, which may not be the day you added it.
- Copy-protected files and surround sound aren't supported.
- There is no CarPlay screen. Playing over the car's Bluetooth works.
- It is an early version, tested by its maker on an iPhone Duo, an iPhone 18 Pro and an iPhone 17 Pro. Keep a backup of your music, as you should anyway.

## Privacy

Mizzle doesn't connect to the internet or collect anything. The list of songs, playlists and settings stay on your iPhone.

Mizzle only talks to your Mac once you've paired them. It goes over your own Wi-Fi, never the internet. You pair once, by checking that both screens show the same number, and everything after that is encrypted. Songs from the Mac are stored only on your iPhone, and you can remove them in Settings. iOS asks for Local Network permission the first time.

## Checking the code

`bash check.sh` runs the core tests and builds the app without installing it. It needs Xcode.

## Sample music

The five tunes and two covers in `Sample` were made for Mizzle by a small computer program. They are under the same licence as the app.

## Licence

GNU General Public License, version 3. See LICENSE.
