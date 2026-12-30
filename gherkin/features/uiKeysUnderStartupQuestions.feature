@uiKeysUnderStartupQuestions @ui @mac-gui @desktop
Feature: Under the startup questions the single-key hotkeys do nothing

  A dialog on screen takes the single-key hotkeys away: S used to switch to scrub mode and lose the questions. The menu items are off, the keys
  change nothing, and they all work again once the last dialog is closed.

  Scenario: Press mode keys and the painter's key over the first question
    Given a fresh copy of the sequence {sequence}
    When  I open the copied sequence
    Then  "startup.horizon.yes" is shown
      And the menu command "scrubMode" is disabled
      And the menu command "editMode" is disabled
      And the menu command "gridMode" is disabled
      And the menu command "removeAll" is disabled
      And the menu command "paintHorizon" is disabled
    When  I press "s"
      And I press "g"
      And I press "e"
      And I press "h"
    Then  "startup.horizon.yes" is shown
    When  I click "startup.advanced"
      And I click "settings.dismiss"
    Then  the menu command "scrubMode" is enabled
      And "mode.edit" is selected
