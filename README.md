# PictureBook

An iOS app that turns albums from your photo library into books you can page through. It's designed especially for photos of real books: page spreads photographed while holding the book open.

## Features

### Bookshelf
- **Choose albums** the way the Photos app shows them: your albums and folders, in the order you arranged them, with folders opening into their own lists. Smart albums and shared albums aren't offered. The list appears immediately; each album's photo count and cover load as you scroll, and are remembered.
- **Covers** use the album's key photo. If it's a two-page spread, the cover shows just the left page, with the hands holding the book removed (see *Focus on Text*).
- The version number is shown at the bottom of the shelf. Tap it to open the in-app diagnostic log.

### Reading
- **Page-curl reader:**
  - **Two-page spread:** two photos side by side like an open book, with a spine shadow.
  - **Single page:** one photo at a time.
  - **Automatic:** a spread in landscape, a single page in portrait. Choose the mode from the ••• menu. The app remembers your choice.
- **Bottom bar:** ‹ › page buttons, a page scrubber, and the page number.
- **Landscape:** the book uses the full screen height. The title is hidden and the top controls float over the page; a button in the bottom bar hides or shows them. The home indicator is hidden while reading, so the scrubber doesn't trigger it.
- **Remembers your place:** each book reopens on the last photo you viewed.
- **Bookmarks:** tap the bookmark button to mark the page you're on. In a spread, you pick the left or right page. A red ribbon hangs from each bookmarked page. The Bookmarks list jumps to a page, and you can swipe to delete a bookmark.

### Zoom
- **Pinch a page to zoom.** The photo grows out of the page and fills the whole reading area, even in spread mode.
- While zoomed, pan freely, double-tap to zoom in, and **swipe past an edge to turn the page**. The next page opens with the same zoom and framing.
- **Mirror Zoom** (bottom bar) jumps to the same spot on the facing page: same zoom and height, same distance from the opposite edge.
- **Mirror Zoom Diagonally** (bottom bar, left of Mirror Zoom) continues reading: it moves half a column along the reading order, mirrored top to bottom. On a spread, the bottom of the left page goes to the top of the right page; the bottom of the right page goes to the top of the next photo's left page (and the top halves go back the other way). A single page, or a spread viewed near its center, counts as one column. The zoom stays the same, except between a portrait page and a landscape spread, where the same fraction of the page's width stays in view, centered on the page.
- Pinch out, or double-tap while zoomed in, to return to the book.
- **Each book remembers its zoom**, and reopens zoomed in the same place.

### Focus on Text
For photos of book pages held in your hands. Turn it on per book from the ••• menu.
- The photo's left and right sides are cropped to the block of text (its full height is kept), leaving out the hands, the background, and the page edges.
- A thumb that reaches into the margin is painted over with the paper's color. Text is never painted over.
- Pages with little text (a full-page picture, say) are shown unchanged. Your photos are never modified; the result is worked out once per photo and cached.

### Live Text and notes
- **Live Text,** the same VisionKit engine as the Photos app: touch and hold text to select it, then copy, look it up, translate it, or share it. Phone numbers, links, addresses, and QR codes are detected too.
- Tap the **Live Text** button (text.viewfinder) to highlight all the text on the visible pages. Page turning pauses while it's on, so your touches select text instead of turning the page.
- **Notes (iOS 18 or later):** with text selected, tap **Translate Here** (speech bubble) in the bottom bar. A note with the translation is added just above the selected text, lined up with its first letter, in small half-transparent type scaled to the text, and saved with the book.
  - **Reusing notes:** if the same words already have notes elsewhere in the book, you're asked whether to use one of them (each different note is listed) or translate again. Matching ignores case, spacing, and punctuation at the ends.
  - **Tap** a note to hide it: it becomes a thin pencil lying over the words. Tap the pencil to show the note again.
  - **Touch and hold** a note or pencil to **Edit Note** or **Delete Note**.
  - Notes are up to 40 characters (longer translations are shortened). A note stays on one line if it fits before the edge of its page; otherwise it wraps onto more lines above the words.
  - ••• → **Show Notes** hides or shows all of a book's notes.
  - Translation happens on device, into your device language. The first time, iOS may ask to download the language.

### Editing albums
- **Replace a page's photo** (••• → Replace Photo…): pick a different photo from your library. In the Photos album, the new photo takes the old one's position. The old photo is only removed from the album; it stays in your library. The page's bookmark and your reading position move to the new photo.

### Everywhere
- Stays in sync with the Photos library. If you add or remove photos, the book updates and keeps your place.
- Works on iPhone and iPad, in light and dark mode, and with limited photo access.

## Requirements

- Xcode 26 or later (the code uses Swift 6.2 features such as `@concurrent`)
- iOS 17 or later. Notes need iOS 18 or later; on earlier versions the Translate Here button doesn't appear.
- Live Text needs a device with an A12 Bionic chip or newer. On the Simulator, Live Text and some Vision features depend on your Mac, and may not work.

## Getting started

1. Open `PictureBook.xcodeproj`.
2. Select the **PictureBook** target, go to **Signing & Capabilities**, and choose your Team. Change the bundle identifier (`com.example.PictureBook`) if you need to.
3. Build and run. For the best experience, run on a real device that has some photo albums.

If the project file gives you trouble, regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen` in this folder. The version number is set in both `project.yml` and the Xcode project; keep them in step.

## Code layout

| File | Role |
|---|---|
| `App/PictureBookApp.swift` | App entry point and root view (permission screen or bookshelf) |
| `App/Theme.swift` | Paper and desk colors, serif fonts |
| `Models/Models.swift` | Books, bookmarks, zoom state, notes, album picker types |
| `Models/LibraryStore.swift` | Saves books and their bookmarks, reading position, zoom, settings, and notes (UserDefaults, JSON) |
| `Services/PhotoLibraryService.swift` | PhotoKit: authorization, album/folder discovery, cached album details, assets, thumbnails, replacing a photo in an album, change observer; `BookContent` (one album's pages) |
| `Services/SpreadDetector.swift` | Recognizes two-page spreads (for covers) |
| `Services/TextFocus.swift` | Focus on Text: finds the text block, crops the sides, paints out fingers in the margins |
| `Services/TextFocusLoader.swift` | Applies Focus on Text to page images and covers, with caching |
| `Services/TextLocator.swift` | Finds where selected text is on a photo (for notes) |
| `Services/AppLog.swift` | In-app diagnostic log (in memory; cleared on launch) |
| `Reader/BookViewController.swift` | Page-curl `UIPageViewController` with spine location `.mid` (spread) or `.min` (single); zoom, Mirror Zoom (and diagonally), and note plumbing |
| `Reader/PageViewController.swift` | One page: loads the photo (including iCloud downloads), Live Text, notes |
| `Reader/ZoomedPageView.swift` | The zoomed photo: pan, pinch, edge-swipe page turns |
| `Reader/NotesOverlayView.swift` | Draws notes over a photo, and hidden notes as pencils |
| `Reader/BookReader.swift` | SwiftUI bridge (`UIViewControllerRepresentable`) |
| `Views/NoteTranslator.swift` | On-device translation with the Translation framework |
| `Views/*` | Bookshelf, album picker, reader chrome, bookmarks, log, thumbnails, permission screen |

Bookmarks, reading position, and notes are stored by `PHAsset.localIdentifier`, so they still work if photos are reordered or added to the album. Note positions are stored relative to the full photo, so they line up whether or not Focus on Text is on, and at any zoom.
