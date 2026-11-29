# 1438 — one-character paths on Linux

- **Cause.** swift-corelibs Foundation 6.0.3 traps in `String._startOfLastPathComponent` unless the string has more
  than one character. `NSString.deletingLastPathComponent` of `"a"` reaches it and the process dies with SIGILL.
- **Fix in the product.** `String.pathLastComponent`, `pathDeletingLastComponent`, `pathFileExtension` and
  `pathDeletingExtension` answer the short strings as Darwin does and ask Foundation about the rest. A one-letter
  relative directory reaches the same trap from a user's command line. Rejected: renaming the frames in the test,
  which leaves the trap; and moving CI to a newer Swift, which leaves it in builds made with 6.0.
- **All four properties.** Only the parent folder was seen to crash. The other three share the same helper in
  Foundation or are one change from it, so none of them is left to be found one run at a time.
