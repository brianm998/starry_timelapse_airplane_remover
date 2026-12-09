# Fit on the table or on the big set: each table sequence held out of both

Big set: big, keep rows every 5th with that weight. Learner: 400 trees, 63 leaves.

## Finding the table's rows in the big set

| sequence | removals in table | found among big removals | big rows removed for the fold |
|---|---|---|---|
| LRT_02_18_2023-a7sii-2-aurora-topaz-star-v-0_7_0-strong | 7697 | 100.00% | 28365 |
| LRT_03_16_2024-fx3-2-aurora-topaz-star-v-0_7_0-strong | 3188 | 100.00% | 51396 |
| LRT_07_15_2023-a7riiia-2-aurora-topaz-star-v-0_7_0-strong | 20447 | 100.00% | 149826 |
| LRT_12_22_2022-a9-2-aurora-topaz-star-v-0_7_0-strong | 11202 | 100.00% | 327155 |

Big rows (after subsampling) that are not any table row: 9754312 of 10311054, 288130 of them removals.

## all

| sequence | removals | AP table | AP big | P / R / F1 table | P / R / F1 big |
|---|---|---|---|---|---|
| LRT_02_18_2023-a7sii-2-aurora-topaz-star-v-0_7_0-strong | 7697 | 0.773 | 0.785 | 0.990 / 0.393 / 0.563 | 0.989 / 0.351 / 0.519 |
| LRT_03_16_2024-fx3-2-aurora-topaz-star-v-0_7_0-strong | 3188 | 0.745 | 0.758 | 0.740 / 0.663 / 0.700 | 0.799 / 0.618 / 0.697 |
| LRT_07_15_2023-a7riiia-2-aurora-topaz-star-v-0_7_0-strong | 20447 | 0.722 | 0.524 | 0.900 / 0.519 / 0.658 | 0.757 / 0.477 / 0.585 |
| LRT_12_22_2022-a9-2-aurora-topaz-star-v-0_7_0-strong | 11202 | 0.442 | 0.412 | 0.381 / 0.457 / 0.415 | 0.498 / 0.402 / 0.445 |
| mean | | 0.670 | 0.620 | 0.753 / 0.508 / 0.584 | 0.761 / 0.462 / 0.561 |

Thresholds (decision, trash): table 0.839298, 0.000276; big 0.970604, 0.000375

## isolated

| sequence | removals | AP table | AP big | P / R / F1 table | P / R / F1 big |
|---|---|---|---|---|---|
| LRT_02_18_2023-a7sii-2-aurora-topaz-star-v-0_7_0-strong | 7697 | 0.661 | 0.719 | 0.969 / 0.286 / 0.442 | 0.971 / 0.287 / 0.443 |
| LRT_03_16_2024-fx3-2-aurora-topaz-star-v-0_7_0-strong | 3188 | 0.725 | 0.700 | 0.884 / 0.533 / 0.665 | 0.871 / 0.517 / 0.649 |
| LRT_07_15_2023-a7riiia-2-aurora-topaz-star-v-0_7_0-strong | 20447 | 0.459 | 0.557 | 0.608 / 0.345 / 0.440 | 0.785 / 0.382 / 0.514 |
| LRT_12_22_2022-a9-2-aurora-topaz-star-v-0_7_0-strong | 11202 | 0.275 | 0.436 | 0.104 / 0.549 / 0.175 | 0.404 / 0.449 / 0.426 |
| mean | | 0.530 | 0.603 | 0.641 / 0.428 / 0.430 | 0.758 / 0.409 / 0.508 |

Thresholds (decision, trash): table 0.804265, 0.000210; big 0.930801, 0.000000
