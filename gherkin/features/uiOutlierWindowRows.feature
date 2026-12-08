@uiOutlierWindowRows @ui @mac-gui @desktop
Feature: The outlier window lists the current frame's groups and follows the frame

  E6 of the parity plan. Opened from the Window menu, the outlier window lists every large group of the frame being looked at (the gui's used to
  list only the rows an Information-tool drag had filled, so none), and when the frame changes it lists the new frame's: its title says which frame
  it is for and its count (`outlier.window.count`, the heading "Information about N outlier groups") is that frame's. Starts from the processed
  sequence the cli made once; frame 0's count (groups over 40 pixels) is pinned; frame 1's differs per platform (each makes its own fixture with its own cli), so it is only required to move off frame 0's.

  Scenario: The window lists the frame and follows it
    Given a processed copy of the sequence {sequence}
    When  I open the processed copy
      And I click "sequenceprogress.close"
      And I click "mode.edit"
      And I choose the menu command "outlierWindow"
    Then  the "outlier" window is open
      And the "outlier" window is titled "Outliers for frame 0"
      And "outlier.window.count" holds the number 18
    When  I click "mode.edit"
      And I press "right"
    Then  the "outlier" window is titled "Outliers for frame 1"
      And "outlier.window.count" stops saying "Information about 18 outlier groups"
