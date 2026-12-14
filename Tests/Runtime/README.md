# Host runtime smoke test

Run `Tests/Runtime/run.sh` on a Mac with Xcode selected. The test builds a
temporary macOS executable and three dynamic libraries using this repository's
transformer. A temporary copy of the loader uses the scratch directory as its
app container and omits the Simulator-only platform guard. The host calls the
loader entry point directly. The script cleans up the build directory on exit.

The test checks the loader's ready session and PID, then sends HMAC-authenticated
requests through the file inbox. One intentionally corrupted patch must trigger
a hash-mismatch receipt without changing the app or posting a notification. The
three valid requests must each produce one main-thread reload notification and a
successful receipt. The last edit restores the original source.

Expected output, verified with Xcode 27.1 and Apple Swift 6.4 on arm64 macOS:

```text
blue 8 | 9 | blue blue 8
Rejected tampered patch
blue 8 | 9 | blue blue 8
red 8 | 19 | red red 8
green 8 | 29 | green green 8
blue 8 | 9 | blue blue 8
```

The columns report a computed property reading private mutable storage, a
method result, and the value constructed inside a SwiftUI body getter. The
runner evaluates that getter explicitly. Simulator injection, SwiftUI redraw,
`@State` retention, and Xcode build-log recovery need separate integration tests.
