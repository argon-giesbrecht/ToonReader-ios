# ToonReader iOS

An experimental embedded-browser comic reader starter for Toongod.

## Build

Push to `main`, then open the repository's Actions tab and download the `ToonReader-unsigned-ipa` artifact from the completed workflow. Sign/install it with Sideloadly on Windows.

## Current limitations

- This is an early starter, not a verified production reader.
- Image discovery currently scans `<img>` elements and scrolls to trigger common lazy loading. Some site-specific image formats may be missed.
- Saving transfers image data from the page's authenticated browser context; very large chapters may use substantial memory and can fail on individual images.
- Bulk series downloading, chapter-list parsing, reading progress, ad filtering, and persistent library indexing are not implemented yet.
- Popup windows are redirected into the embedded browser; this is not comprehensive ad blocking.
- Test on your own device and only save content you are authorized to access.
rebuild test 9:56
rebuild test 9:56
