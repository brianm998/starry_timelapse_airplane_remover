# 1687: the location dialogs poll once under the Gherkin runner (#1741)

**Cause.** The free-space poll in `WorkingLocationSection` keeps the Compose test clock from idling; the runner's watchdog reads the
resulting render loop as a Skia wedge. It is the same cause as #1563, on the real StarApp path.

**Decision.** A `LocalFreeSpacePollMs` composition local carries the interval; only the test host overrides it. Plain art/pictures stay as they are.
For the 22-vs-21 count, features assert a click takes one off the noted count instead of pinning a platform's absolute.

**Verification (CI only).** `Gherkin/desktop` ui jobs print no RENDER WEDGE; uiOutlierClicks and uiOutlierMultiClick pass on Windows.
