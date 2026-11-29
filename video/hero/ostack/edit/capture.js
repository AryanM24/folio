// Folio is a native Mac app, so its screens are not captured by scripts/capture.mjs (a browser). They come from the
// real SwiftUI views drawn by AppKit at 2x (see capture/README.md) and live in media/ui/. Nothing here for the browser.
export const VIEWPORT = { width: 1600, height: 1000 };
export const CAPTURES = [];
