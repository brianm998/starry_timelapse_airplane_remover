# 1466 — WinSDK is imported only by the upload lock's file

Task #1470.

## Decision

`HorizonUploadLock`, the one part of the horizon upload code that calls the Windows API, lives in
`StarCore/Sources/StarCore/HorizonUploadLock.swift` with the `import WinSDK`. The uploader does not import it.

## Why

WinSDK declares `UUID` (a typedef of `GUID`), so a bare `UUID` in a file that imports both it and Foundation can
be ambiguous. Writing `Foundation.UUID` at each failing use would fix today's errors, but the next bare `UUID`
added to the uploader would break Windows again, and only CI after the merge would show it. Keeping the import in
a file that has no use for `UUID` removes the cause.

`ImageAccessor.swift` also imports WinSDK and is left alone: its only use is `UUID().uuidString`, which resolves
because `GUID` has no `uuidString`.
