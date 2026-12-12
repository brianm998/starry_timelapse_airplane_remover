# 2212: the sheet-ground test samples inside the padding

`StarDialogStyleTests` read a pixel at (24, 24). `ToolHelpView` pads its content by 20pt, so that
pixel can fall on a stroke of the bold white title and read white (seen on macos-26). The sample is
now at (6, 6), inside the padding, where only the ground can be. The expected colour pipeline is
unchanged. Test-only; no product, catalogue or Kotlin change.
