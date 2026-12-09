rows 2612652, removals 42534, keep rows 2570118

## The final decision (all features)

### shipped .all forest as it runs (remove when score > 0)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.956 | 0.239 | 0.382 | 0.464 | 1838 | 84 | 5859 |
| 03_16_2024-fx3-2 | 0.607 | 0.253 | 0.358 | 0.293 | 808 | 523 | 2380 |
| 07_15_2023-a7riiia-2 | 0.462 | 0.200 | 0.279 | 0.223 | 4092 | 4773 | 16355 |
| 12_22_2022-a9-2 | 0.127 | 0.162 | 0.142 | 0.064 | 1811 | 12421 | 9391 |
| all rows | 0.324 | 0.201 | 0.248 | 0.147 | 8549 | 17801 | 33985 |

### new all model, trained on table, held-out sequences (remove when p > 0.8393)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.990 | 0.393 | 0.563 | 0.773 | 3027 | 31 | 4670 |
| 03_16_2024-fx3-2 | 0.740 | 0.663 | 0.700 | 0.745 | 2115 | 743 | 1073 |
| 07_15_2023-a7riiia-2 | 0.900 | 0.519 | 0.658 | 0.722 | 10605 | 1174 | 9842 |
| 12_22_2022-a9-2 | 0.381 | 0.457 | 0.415 | 0.442 | 5115 | 8316 | 6087 |
| all rows | 0.670 | 0.490 | 0.566 | 0.548 | 20862 | 10264 | 21672 |

### new all model, trained on table: precision at fixed recall (all rows pooled)

| recall | threshold | precision | removed wrong |
|---|---|---|---|
| 0.50 | 0.8259 | 0.650 | 11429 |
| 0.60 | 0.5634 | 0.392 | 39548 |
| 0.70 | 0.1764 | 0.153 | 164984 |
| 0.80 | 0.0217 | 0.047 | 683425 |
| 0.90 | 0.0025 | 0.021 | 1778394 |

### new all model, trained on big, held-out sequences (remove when p > 0.9706)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.989 | 0.351 | 0.519 | 0.785 | 2705 | 29 | 4992 |
| 03_16_2024-fx3-2 | 0.799 | 0.618 | 0.697 | 0.758 | 1969 | 494 | 1219 |
| 07_15_2023-a7riiia-2 | 0.757 | 0.477 | 0.585 | 0.524 | 9752 | 3134 | 10695 |
| 12_22_2022-a9-2 | 0.498 | 0.402 | 0.445 | 0.412 | 4503 | 4532 | 6699 |
| all rows | 0.698 | 0.445 | 0.544 | 0.439 | 18929 | 8189 | 23605 |

### new all model, trained on big: precision at fixed recall (all rows pooled)

| recall | threshold | precision | removed wrong |
|---|---|---|---|
| 0.50 | 0.9282 | 0.530 | 18871 |
| 0.60 | 0.6592 | 0.263 | 71546 |
| 0.70 | 0.2561 | 0.117 | 224929 |
| 0.80 | 0.0634 | 0.052 | 618761 |
| 0.90 | 0.0138 | 0.026 | 1457957 |

## The isolated pre-filter

shipped .isolated forest as it runs (trash when score <= -0.5): keeps 57.6% of removals, throws away 86.0% of keep rows
  02_18_2023-a7sii-2: keeps 57.7% of removals, throws away 89.4% of keep rows
  03_16_2024-fx3-2: keeps 57.0% of removals, throws away 94.2% of keep rows
  07_15_2023-a7riiia-2: keeps 62.0% of removals, throws away 87.9% of keep rows
  12_22_2022-a9-2: keeps 49.9% of removals, throws away 83.8% of keep rows

### shipped .isolated forest as it runs (remove when score > 0)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.709 | 0.374 | 0.489 | 0.493 | 2876 | 1181 | 4821 |
| 03_16_2024-fx3-2 | 0.428 | 0.352 | 0.387 | 0.332 | 1123 | 1498 | 2065 |
| 07_15_2023-a7riiia-2 | 0.592 | 0.423 | 0.494 | 0.447 | 8659 | 5970 | 11788 |
| 12_22_2022-a9-2 | 0.067 | 0.328 | 0.112 | 0.049 | 3675 | 50822 | 7527 |
| all rows | 0.215 | 0.384 | 0.276 | 0.159 | 16333 | 59471 | 26201 |

### new isolated model, trained on table, held-out sequences (remove when p > 0.8043)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.969 | 0.286 | 0.442 | 0.661 | 2201 | 70 | 5496 |
| 03_16_2024-fx3-2 | 0.884 | 0.533 | 0.665 | 0.725 | 1699 | 223 | 1489 |
| 07_15_2023-a7riiia-2 | 0.608 | 0.345 | 0.440 | 0.459 | 7061 | 4560 | 13386 |
| 12_22_2022-a9-2 | 0.104 | 0.549 | 0.175 | 0.275 | 6149 | 53047 | 5053 |
| all rows | 0.228 | 0.402 | 0.291 | 0.236 | 17110 | 57900 | 25424 |

### new isolated model, trained on table: junk thrown away while keeping removals

| removals kept | threshold | keep rows thrown away |
|---|---|---|
| 99.9% | 0.000140344 | 0.1% |
| 99.5% | 0.000210239 | 0.6% |
| 99.0% | 0.000268178 | 1.3% |
| 98.0% | 0.000351314 | 2.8% |
| 95.0% | 0.000768517 | 8.7% |

### new isolated model, trained on big, held-out sequences (remove when p > 0.9308)

| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |
|---|---|---|---|---|---|---|---|
| 02_18_2023-a7sii-2 | 0.971 | 0.287 | 0.443 | 0.719 | 2206 | 67 | 5491 |
| 03_16_2024-fx3-2 | 0.871 | 0.517 | 0.649 | 0.700 | 1648 | 244 | 1540 |
| 07_15_2023-a7riiia-2 | 0.785 | 0.382 | 0.514 | 0.557 | 7810 | 2144 | 12637 |
| 12_22_2022-a9-2 | 0.404 | 0.449 | 0.426 | 0.436 | 5032 | 7412 | 6170 |
| all rows | 0.629 | 0.393 | 0.483 | 0.399 | 16696 | 9867 | 25838 |

### new isolated model, trained on big: junk thrown away while keeping removals

| removals kept | threshold | keep rows thrown away |
|---|---|---|
| 99.9% | 0 | 0.0% |
| 99.5% | 0 | 0.0% |
| 99.0% | 0 | 0.0% |
| 98.0% | 1.28962e-11 | 5.8% |
| 95.0% | 0.000121096 | 13.8% |

ANALYSIS-DONE
