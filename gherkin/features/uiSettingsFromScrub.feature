@uiSettingsFromScrub @ui @mac-gui @desktop
Feature: The processing settings open from scrub mode

  The sequence dialogs do not belong to edit mode: choosing Processing Settings while scrubbing shows the settings sheet
  straight away, without going to edit mode first.

  Scenario: Open the settings in scrub mode and dismiss them
    Given a fresh copy of the sequence {sequence}
    When  I open the copied sequence without its startup questions
      And I click "mode.scrub"
      And I choose the menu command "processingSettings"
    Then  "settings.dismiss" is shown
    When  I click "settings.dismiss"
    Then  "settings.dismiss" is not shown
