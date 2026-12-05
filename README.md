# HNReader

A native macOS app for browsing Hacker News stories in reverse-chronological order. Filters by minimum points, tracks unread stories between sessions. Read-only.

<p align="center">
  <img src="./screenshot.png" alt="Screenshot">
</p>

## Install

Requires macOS 27 or later.

### Homebrew

```sh
brew tap tbeseda/tap
brew install --cask hn-reader
```

### Manual

Download `HNReader.zip` from the [latest release](../../releases/latest), unzip, and move to `/Applications`.

The app is not signed. To open it for the first time, either:

- Run `xattr -cr /Applications/HNReader.app` in Terminal, then open normally
- Or attempt to open, then go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**

## Usage

Stories load on launch. Refresh with Cmd+R. A divider separates new stories from the ones you saw at the last refresh. A background check updates the dock badge with the count of new stories.

- Click a title to open the link in your browser.
- Click the points or comment count to open the HN discussion.
- Click the time to show the author, posted time, link, and self-post text.
- Type in the search field to filter by title or site.
- The filter button holds the minimum points, community posts, front page, and AI filters.
- Experimental: **Hide AI stories** in the filter panel classifies stories with keyword lists and the on-device Apple Intelligence model. It needs Apple Intelligence. Titles never leave your Mac. The app fetches the page description of stories from the past week, and its keyword list from this repo. Turn classification off under **Settings > Experimental**.

## Build from source

```
xcodebuild -project HNReader.xcodeproj -scheme HNReader -configuration Release build
```

Requires Xcode 27 and macOS 27 or later.
