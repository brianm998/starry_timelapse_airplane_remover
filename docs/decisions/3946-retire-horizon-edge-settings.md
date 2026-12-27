# Retire the legacy edge controls

Neither client can select the legacy detector. Remove its four Canny settings
and reserve Config wire numbers 33 through 36 so old messages cannot assign
those values to future settings. Ignore the old JSON and artifact keys on
load to preserve cached results. Hand-edited legacy configurations with
custom thresholds or flags will use the former defaults on recomputation.
