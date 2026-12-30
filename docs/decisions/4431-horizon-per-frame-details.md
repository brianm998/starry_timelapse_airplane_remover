# 4431 — how a frame's own horizon details relate to the set's

- The set has a precision and tags; a frame may override either. Its effective value is its own, else the set's.
- An override equal to the set's value stays an override until "Use the set's details", so a later change to the set
  never changes that frame silently.
- The set's precision is required even when every frame has its own.
- Only included frames with an override are sent as details, with the frame's whole tag list (the engine's list
  replaces the set's); a precision not overridden is sent as unspecified, the set's.
- A stationary sequence has one mask and no per-frame details.
