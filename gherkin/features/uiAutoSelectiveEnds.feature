@uiAutoSelectiveEnds @ui @mac-gui @desktop
Feature: A run in Automatic with Selective Auto Clean ends with every frame complete

  L5 of the parity plan. Automatic removal with the auto selective switch on used to leave frames at "creating removal mask" for good, so the run never
  reached its end (a StarCore fix found by a real daemon run). The feature starts such a run from the startup questions and waits for the progress line to
  read every frame complete and the run idle: a frame left unfinished stalls it, which fails the wait. The run is the whole committed sequence, on both
  clients, with no step to finish frames by hand. A freshly opened sequence is already in Edit mode, where the progress line is, and the feature does
  not click the mode picker: during a run on a small window it is a drop-down menu. Return on the processing screen is Preview and puts it away, which
  the feature asserts before it waits.

  Scenario: Automatic with Selective Auto Clean finishes every frame
    Given a fresh copy of the sequence {sequence}
    When  I open the copied sequence
      And I click "startup.horizon.no"
      And I click "startup.moving.static"
      And I click "startup.removal.autoselective"
    Then  "startup.removal.autoselective" is on
    When  I press "return"
    Then  "prompt.pre.no" is shown
    When  I click "prompt.pre.no"
    Then  "processing.modal" is shown
    When  I press "return"
    Then  "processing.modal" is not shown
      And I wait for processing to finish
