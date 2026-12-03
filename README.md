# Movie Picker (unofficial)

An iPhone app that wraps [moviepickerquiz.com](https://moviepickerquiz.com/en/), built with [xtool](https://xtool.sh) on GitHub Actions. Not affiliated with MoviePickerQuiz.

## What it does

- Shows the site full screen: the quiz, the lists and the film pages.
- On every film page, a bar at the bottom has two buttons:
  - **Open in Stremio** opens `stremio:///detail/movie/<IMDb ID>/<IMDb ID>` (the second ID makes Stremio load streams)
  - **Open in Nuvio** opens `nuvio://meta?type=movie&id=<IMDb ID>`
- Every film card in lists, highlights and "Movies like" rows has two small round buttons in its top-right corner: purple ▶ opens the film in Stremio, white N opens it in Nuvio. On tap, the app reads the film's page for its IMDb ID first (the button dims while it looks; it flashes red if no match is found).
- The IMDb ID comes from the page's IMDb link. If a page has none, the app looks the title and year up in Stremio's Cinemeta catalog. If nothing matches, no bar is shown.
- Trailer: the app finds the first real video in the site's YouTube trailer search (skipping ads) and plays it in its own player sheet. Nothing plays until you tap play; swipe down to close. If no video is found, the search opens in a Safari sheet instead. Other sites (IMDb, Wikipedia) open in Safari.
- The app reopens on the last page you viewed.
- A round ‹ back button sits at the middle of the left edge on every page except the quiz home page. With history it goes back; with none (for example right after the app reopens on a film page) it goes up one level using the site's breadcrumb (Home › Comedy › Forrest Gump goes to Comedy), or to the home page. Swiping from the edge also goes back. Videos never autoplay with sound.

## Download

Every push to `main` builds an unsigned IPA and publishes it as the `latest` release. Sign it with Signulous.

## Code

- `Sources/MoviePicker/ContentView.swift`: the web view, link handling, last-page memory, the trailer lookup and player sheet, and the injected button script (`Scripts.openButtons`).
- `Resources/AppIcon.png`: the app icon (site colors: #0b0a0f background, #f5c04a gold).
- `MoviePicker-Info.plist`: shown name ("Movie Picker") and version.
- `scripts/check-js.py`: syntax-checks the injected script before each build.
