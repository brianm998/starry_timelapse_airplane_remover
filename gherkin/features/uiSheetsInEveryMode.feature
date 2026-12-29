@uiSheetsInEveryMode @ui @mac-gui @desktop
Feature: Processing and video commands show their sheet in scrub and grid mode

  Process All, Render All, Processing Settings and Render Video open their sheet whichever mode the sequence is in, and the question
  asked at the end of a run shows there too. The gui used to hang these sheets off the edit view, so in scrub or grid mode the command
  set a flag and nothing appeared until the user switched to edit. Starts from the processed sequence the cli made once, so each run
  here has nothing left to do and ends at once.

  Scenario: Every command shows its sheet in scrub and in grid mode
    Given a processed copy of the sequence {sequence}
    When  I open the processed copy
      And I click "sequenceprogress.close"
      And I click "mode.scrub"
      And I choose the menu command "processingSettings"
    Then  "settings.dismiss" is shown
    When  I click "settings.dismiss"
      And I choose the menu command "renderVideo"
    Then  "render.start" is shown
    When  I click the label "ui.cancel"
    Then  "render.start" is not shown
    When  I choose the menu command "processAllFrames"
    Then  "prompt.pre.no" is shown
    When  I click "prompt.pre.no"
    Then  "prompt.post.cancel" is shown at the end of processing
    When  I click "prompt.post.cancel"
      And I choose the menu command "renderAllFrames"
    Then  "prompt.pre.no" is shown
    When  I click "prompt.pre.no"
    Then  "prompt.post.cancel" is shown at the end of processing
    When  I click "prompt.post.cancel"
      And I click "mode.grid"
      And I choose the menu command "processingSettings"
    Then  "settings.dismiss" is shown
    When  I click "settings.dismiss"
      And I choose the menu command "renderVideo"
    Then  "render.start" is shown
    When  I click the label "ui.cancel"
    Then  "render.start" is not shown
    When  I choose the menu command "processAllFrames"
    Then  "prompt.pre.no" is shown
    When  I click "prompt.pre.no"
    Then  "prompt.post.cancel" is shown at the end of processing
    When  I click "prompt.post.cancel"
      And I choose the menu command "renderAllFrames"
    Then  "prompt.pre.no" is shown
