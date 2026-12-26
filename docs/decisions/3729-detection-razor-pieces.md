# 3729: Detection's razor cuts each blob on its own

Decision: when a frame with razor slices is detected again, each slice makes one new blob per blob it
cuts, and a blob it cuts away whole is dropped. Before, the pieces a slice cut from separate blobs
were joined into one, and an emptied blob stayed with no pixels. A custom run takes the steps and
disabled flags as they are when it starts; an edit made during it applies to the next frame.

Output changes only for frames with user slices, the line-trim step (a blob's cached line and
brightness are recomputed after pixels are removed or re-absorbed) and Custom detection.

Not covered: the custom steps are not recorded as a stage input (a later task).
