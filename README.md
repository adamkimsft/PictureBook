# PictureBook

An iOS app that turns albums from your photo library into books you can page through.

## Features

- **Bookshelf:** pick any of your albums (plus Favorites, Recents, Selfies and so on). Each album becomes a book, and its key photo is the cover.
- **Book reader** with a real page-curl animation:
  - **Two-page spread:** two photos side by side like an open book, with a spine shadow.
  - **Single page:** one photo at a time.
  - **Automatic:** a spread in landscape, a single page in portrait. Choose the mode from the ••• menu. The app remembers your choice.
- **Bookmarks:** tap the bookmark button to mark the page you're on. In a spread, you pick the left or right page. A red ribbon hangs from each bookmarked page. The Bookmarks list jumps to a page, and you can swipe to delete a bookmark.
- **Remembers your place:** each book reopens on the last photo you viewed.
- **Live Text,** the same VisionKit engine as the Photos app:
  - Touch and hold text in any photo to select it, then copy, look it up, translate it or share it.
  - Phone numbers, links, addresses and QR codes are detected too.
  - Tap the **Live Text** button (text.viewfinder) to highlight all the text on the visible pages. Page turning pauses while it's on, so your touches select text instead of turning the page.
- **Page scrubber** to jump anywhere in a long album.
- Stays in sync with the Photos library. If you add or remove photos, the book updates and keeps your place.
- Works on iPhone and iPad, in light and dark mode, and with limited photo access.

## Requirements

- Xcode 16 or later
- iOS 17 or later
- Live Text needs a device with an A12 Bionic chip or newer. On the Simulator, Live Text depends on your Mac.

## Getting started

1. Open `PictureBook.xcodeproj`.
2. Select the **PictureBook** target, go to **Signing & Capabilities**, and choose your Team. Change the bundle identifier (`com.example.PictureBook`) if you need to.
3. Build and run. For the best experience, run on a real device that has some photo albums.

If the project file gives you trouble, regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen` in this folder.

## Code layout

| File | Role |
|---|---|
| `App/PictureBookApp.swift` | App entry point and root view (permission screen or bookshelf) |
| `Services/PhotoLibraryService.swift` | PhotoKit: authorization, albums, assets, thumbnails, change observer; `BookContent` (one album's pages) |
| `Models/LibraryStore.swift` | Saves books, bookmarks and the last-viewed photo (UserDefaults, JSON) |
| `Reader/BookViewController.swift` | Page-curl `UIPageViewController` with spine location `.mid` (spread) or `.min` (single); rebuilt when the layout changes |
| `Reader/PageViewController.swift` | One page: loads the photo (including iCloud downloads) and adds `ImageAnalysisInteraction` for Live Text |
| `Reader/BookReader.swift` | SwiftUI bridge (`UIViewControllerRepresentable`) |
| `Views/*` | Bookshelf, album picker, reader chrome, bookmarks, thumbnails, permission screen |

Bookmarks and reading position are stored by `PHAsset.localIdentifier`, so they still work if photos are reordered or added to the album.
