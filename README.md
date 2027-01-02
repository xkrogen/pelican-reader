<p align="center">
  <img src="PelicanReader/Assets.xcassets/AppIcon.appiconset/PelicanReaderAppIcon.png" width="112" alt="Pelican Reader app icon">
</p>

<h1 align="center">Pelican Reader</h1>

<p align="center">
  Save articles and newsletters on your iPhone. Read them on the train, on a flight, or anywhere the signal drops.
</p>

<p align="center">
  <a href="https://github.com/xkrogen/pelican-reader/actions/workflows/ci.yml"><img src="https://github.com/xkrogen/pelican-reader/actions/workflows/ci.yml/badge.svg?branch=master" alt="CI status"></a>
  <img src="https://img.shields.io/badge/iOS-18%2B-176a66" alt="iOS 18 or later">
  <img src="https://img.shields.io/badge/Swift-SwiftUI%20%2B%20WebKit-e75c32" alt="Swift, SwiftUI and WebKit">
</p>

<p align="center">
  <img src="docs/images/library.png" width="32%" alt="Library with publisher initials, unread indicators and reading times">
  &nbsp;&nbsp;&nbsp;
  <img src="docs/images/reader.png" width="32%" alt="Saved article with floating close, mark unread and archive controls">
</p>

Pelican keeps a reading list and a cache of downloaded pages on your device. It preserves the publisher’s layout, including images and, on supported pages, interactive graphics and video. There’s no Pelican account or hosted backend.

New readers see a guided tour on first launch. To revisit it, open **Settings → Help → Replay tutorial**.

## From a link to an offline copy

1. Share a page to **Pelican Reader** from Safari, or tap **+** and paste a URL. You can queue links while offline.
2. Open Pelican while connected. Once the download finishes, look for **Available offline** before you disconnect.
3. Read the saved page. Tap a link to see its address and, while online, start loading its live preview. Swipe up to expand the preview or choose **Save**, **Open**, **Copy** or **Share**. Hold an action icon to see its name. Scroll back up to reveal the reader controls.

Pelican remembers where you left off in each article and newsletter. A thin bar under the title and details shows your position. Marking an article unread keeps your place.

Keep newsletters and links together or split them into **Inbox** and **Saved**. Tap the magnifying glass to search the current list, including downloaded text. Narrow results by age, read status, source or **Favorites only**. Counts update as you search and filter.

Swipe right a short distance to toggle read status or keep going to archive. Swipe left to toggle a favorite or keep going to choose a priority. Release to act, or slide back to cancel. Customize all four gestures in **Settings → Swipe actions**.

Long-press any item and choose **Edit tags** to search and check existing tags or create one. Scroll the list to see more than five tags. Selected tags appear beside the reading time. Filter by one or more tags to see items with any of them. You can also star items, set priorities and sort each list independently. Use **Settings → Tags** to create or delete tags across the library. Uncheck a tag in **Edit tags** to remove it from one item only. Deleting a tag keeps your articles and removes the tag from items and rules. Rules with no remaining action are deleted.

For recurring issues, choose **New newsletter rule** or **New feed rule**. Match a sender, feed name, title prefix or exact title and apply tags, a priority or both. Manage rules in **Settings → Rules**. You can remove a rule’s tag from a single issue.

## Follow a publication

Open **Settings → Subscriptions → Add subscription** and paste an RSS, Atom or JSON Feed URL, or enter a Gmail label. Web feeds need no Google setup. Pelican downloads the articles linked by the feed for offline reading.

Regular refreshes look back seven days. Open a subscription and choose **Fetch history** to enter a number of days or import all available history once. Feed publishers may only list their latest issues. Removing a subscription keeps the items you’ve already imported.

## Run it locally

You’ll need a Mac with Xcode 26 or later and an iPhone simulator. The deployment target is iOS 18. The simulator build works without Google credentials or a development team.

```sh
git clone https://github.com/xkrogen/pelican-reader.git
cd pelican-reader
open PelicanReader.xcodeproj
```

Choose the **PelicanReader** scheme, select an iPhone simulator and press **⌘R**. For a sample newsletter, add `-enable-test-fixtures` to the Debug scheme’s launch arguments and open **Settings → Test fixtures**.

[Device signing and Gmail setup](docs/setup.md) · [Testing](CONTRIBUTING.md) · [Architecture](docs/architecture.md)

## Sign-ins and privacy

- **Publishers** — Use **Settings → Add Login** to sign in directly on a site you subscribe to. Live previews, the browser and offline downloads share that session. Saved pages open in an isolated reader. An expired session may require a fresh login.
- **Newsletters** — Optional Gmail integration uses your own iOS OAuth client. It requests read-only Gmail access and imports the last seven days from each label you choose on one connected account. Settings shows the last successful fetch for that label. Tap the circular arrows to refresh. The newsletter image setting also controls fetching favicons from sender websites. Cached icons remain available offline.
- **Network activity** — Capturing content contacts its hosts. A remote image URL may identify its recipient. Tapping a link while online immediately loads it in WebKit using saved publisher sessions, before you expand the preview or choose an action. This can load page content and scripts and contact tracking redirects, which may count as a newsletter click. The expanded preview and **Open** use the same loaded browser. Offline, tapping does not request a preview.
- **Storage** — At 250 MB, Pelican starts clearing older archived media. The default hard limit is 1 GB. In Settings, **One-time cleanup** previews how much space you can free while keeping your library entries. Library backups include links, tags, rules, subscriptions, sender details and recovery IDs. Keep exports private, especially if a feed URL includes an access token. Backups exclude downloads and login sessions.

## What to expect

Pelican is a build-from-source project. Some sites block capture, require an active subscription or rely on a live service. Pelican can fall back to a static copy, and evicted pages can only be fetched again while the original is available. There’s no cross-device sync.

Found a page that breaks? [Report a reproducible issue](https://github.com/xkrogen/pelican-reader/issues/new) using a public example. See [security reporting](SECURITY.md) for private disclosures.

## License

Code and documentation are available under the [MIT License](LICENSE). The original Pelican mark and app icon artwork are reserved separately and are not covered by that license.

- `PelicanReader/Assets.xcassets/PelicanMark.imageset/pelican-mark.svg`
- `PelicanReader/Assets.xcassets/AppIcon.appiconset/PelicanReaderAppIcon.png`
- `docs/branding/pelican-app-icon.svg`

Third-party dependencies retain their respective licenses.
