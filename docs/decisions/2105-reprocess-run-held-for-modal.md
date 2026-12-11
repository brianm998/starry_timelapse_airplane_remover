# 2105: hold the uiReprocessNonContiguous run until the processing modal has been seen

Context: `Gherkin/desktop (windows-2022) · ui` stayed red on develop after #1741, #2124 and #2185. In run 48676940561 the only red feature was
uiReprocessNonContiguous: "processing.modal is shown" timed out. stard's log shows the run started 00:44:53 and finished cleanly 00:45:47; the step's
deadline began about 00:45:48, because the hosted runner's UI thread is starved while stard uses both cores (cell clicks took 5-10 s each). The first poll
came after the run, and the modal, which exists only while it runs, had gone.

Why the earlier fixes did not hold: each made drawing cheaper or the run longer (gear, plain art, flipbook, wedge watchdog, the 0 and 2..18 selection). None
made the run unable to end before the poll, so each held until the runner was slow enough again.

Decision: the feature uses the existing hold: "the processed copy processes one frame at a time" and "the processed copy's run is held after its first frame"
in the Given block, and "the held run is released" after the processing screen has been looked away from, as uiStartDuringRun does. The run cannot end before
the poll. Feature text and generated outputs only; no product code, no catalogue key, no Swift/Kotlin twin work (both runners implement the steps).
