@uiOutlierWindowRows @ui @mac-gui @desktop
Feature: The outlier window lists the current frame's groups and follows the frame

  E6 of the parity plan. Opened from the Window menu, the outlier window lists every large group of the frame being looked at (the gui's used to
  list only the rows an Information-tool drag had filled, so none), and when the frame changes it lists the new frame's: its title says which frame
  it is for and its count (`outlier.window.count`, the heading "Information about N outlier groups") is that frame's. Starts from the processed
  sequence the cli made once. Both counts come from each platform's own cli run (frame 0 has 18 groups over 40 pixels on macOS and 19 on Linux; frame 1
  has 16 on macOS and 8 on Linux), so none is pinned and the two are not compared (they can coincide on a runner: 16 and 16 on macos-15 CI): frame 0's
  and frame 1's must be loaded (not 0). That the window refills per frame is pinned by the unit tests (decision 2478).

  Scenario: The window lists the frame and follows it
    Given a processed copy of the sequence {sequence}
    When  I open the processed copy
      And I click "sequenceprogress.close"
      And I click "mode.edit"
      And I choose the menu command "outlierWindow"
    Then  the "outlier" window is open
      And the "outlier" window is titled "Outliers for frame 0"
      And "outlier.window.count" stops saying "Information about 0 outlier groups"
    When  I click "mode.edit"
      And I press "right"
    Then  the "outlier" window is titled "Outliers for frame 1"
      And "outlier.window.count" stops saying "Information about 0 outlier groups"
      And "outlier.window.count" says something with "Information about"
      And "outlier.window.count" says something with "outlier groups"
