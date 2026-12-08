@uiMultiChoiceOtherFrames @ui @mac-gui @desktop
Feature: Applying the multi-choice sheet reaches the groups that overlap in the other frames, and only in the frames of its range

  E4 of the parity plan. The sheet's apply decides the clicked group and, in the frames of its range, every group that lies where it does. The
  cli's static-sky frames share no group positions, so the sequence is made to: frame 4 is given the outlier groups of frame 2, and frame 8 those
  of frame 6 (copies of real groups at the same pixels), before the copy is opened.
  First half: every group of frames 2 and 4 is removed, Keep for all frames is applied from frame 2, and frame 4, which had nothing kept, now keeps
  the group that lies where frame 2's does. Second half: the groups of frames 6 and 8 are removed, "all frames after" Keep is applied from frame 8,
  and frame 8 changes while frame 6, before the range, is left alone. (The generator allows one scenario per feature, so the two scenarios are two
  halves of this one, on different frame pairs.) The apply is a daemon call over all frames and the sheet closes when it returns, so each apply is followed by waiting for the sheet to be gone before keys are pressed. Frames 4 and 6 are visited first so they are loaded when the apply runs.

  Scenario: Keep for all frames reaches the other frame, and "all frames after" leaves an earlier one alone
    Given a processed copy of the sequence {sequence}
      And the processed copy's frame 4 has the outlier groups of frame 2
      And the processed copy's frame 8 has the outlier groups of frame 6
    When  I open the processed copy
      And I click "sequenceprogress.close"
      And I click "mode.edit"
      And I press "right"
      And I press "right"
    Then  "frame.number" says "frame 2"
    When  I choose the menu command "removeAll"
      And I press "right"
      And I press "right"
    Then  "frame.number" says "frame 4"
    When  I choose the menu command "removeAll"
    Then  "status.keep" says "0 will keep"
    When  I press "left"
      And I press "left"
    Then  "frame.number" says "frame 2"
    When  I click "right.multichoice"
      And I click "outlier.first"
      And I click "multichoice.paint.keep"
    Then  "multichoice.summary" says "Clear overlapping outliers in all 19 frames"
    When  I click "multichoice.apply"
    Then  "multichoice.summary" is not shown
    When  I press "right"
      And I press "right"
    Then  "frame.number" says "frame 4"
      And "status.keep" stops saying "0 will keep"
    When  I press "right"
      And I press "right"
    Then  "frame.number" says "frame 6"
    When  I choose the menu command "removeAll"
      And I press "right"
      And I press "right"
    Then  "frame.number" says "frame 8"
    When  I choose the menu command "removeAll"
    Then  "status.keep" says "0 will keep"
    When  I click "outlier.first"
      And I click "multichoice.paint.keep"
      And I click "multichoice.range.allAfter"
    Then  "multichoice.summary" says "Clear overlapping outliers in 11 frames from frame 8 to the end"
    When  I click "multichoice.apply"
    Then  "multichoice.summary" is not shown
      And "status.keep" stops saying "0 will keep"
    When  I press "left"
      And I press "left"
    Then  "frame.number" says "frame 6"
      And "status.keep" is still saying "0 will keep"
