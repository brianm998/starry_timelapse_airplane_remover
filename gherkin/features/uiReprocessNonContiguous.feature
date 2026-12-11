@uiReprocessNonContiguous @ui @mac-gui @desktop
Feature: Re-processing two frames of a selection leaves the frame between them alone

  L6 of the parity plan. In the grid a selection need not be one run of frames: frames 0 and 2 to 18 can be selected with 1 left out. Re-Process Outliers
  on that selection runs the outlier stage again for those frames and for no other (the gui used to clear every frame from the first to the last,
  and so the decisions made on the one between). Frame 1 has every group removed by the user before; after the run, which the processing screen lets
  the user look away from (Preview) while it goes on, it still has them removed. The frames that were run have the decision tree's first answer
  where they had none decided (the frames the cli made have no group decided): in both clients, as "Find Outliers for This Frame" gives it. Starts
  from the processed sequence the cli made once.
  The selection runs to frame 18 and the run is held after its first frame ("the processed copy's run is held after its first frame": StarCore's `MergeOp`
  parks every frame but the first on a `merge.hold` file) until "the held run is released", after the processing screen has been looked away from. On the
  hosted Windows runner stard starves the UI: the run went 00:44:53 to 00:45:47 and the first poll for "processing.modal" came after it, so the modal had gone
  although the daemon was right. A transient modal against a starved poll is a race that no cheaper drawing wins; holding the run removes it. "The processed
  copy processes one frame at a time" leaves the cores to the UI. "I wait for processing to finish" copes with a run that began and ended between polls.
  Command-click on a selected cell that is not the anchor deselects it in both clients, which is how
  frame 1 is left out.

  Scenario: Re-process frames 0 and 2 to 18, not 1
    Given a processed copy of the sequence {sequence}
      And the processed copy processes one frame at a time
      And the processed copy's run is held after its first frame
    When  I open the processed copy
      And I make the window large
      And I click "sequenceprogress.close"
      And I click "mode.edit"
      And I press "right"
    Then  "frame.number" says "frame 1"
    When  I choose the menu command "removeAll"
    Then  "status.remove" stops saying "0 will remove"
    When  I click "mode.grid"
      And I click "grid.cell.0"
      And I shift-click "grid.cell.18"
      And I command-click "grid.cell.1"
      And I right-click "grid.cell.2"
      And I click the label "ui.re_process_outliers"
    Then  "processing.modal" is shown
    When  I press "return"
      And I click "mode.edit"
      And the held run is released
      And I wait for processing to finish
      And I click "mode.grid"
      And I click "grid.cell.0"
      And I click "mode.edit"
    Then  "frame.number" says "frame 0"
      And "status.keep" stops saying "0 will keep"
    When  I click "mode.grid"
      And I click "grid.cell.2"
      And I click "mode.edit"
    Then  "frame.number" says "frame 2"
      And "status.keep" stops saying "0 will keep"
    When  I click "mode.grid"
      And I click "grid.cell.1"
      And I click "mode.edit"
    Then  "frame.number" says "frame 1"
      And "status.keep" says "0 will keep"
      And "status.remove" stops saying "0 will remove"
