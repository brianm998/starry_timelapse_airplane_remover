# A camera read from the shoot name can be confirmed

- `review.py catalog-set` takes an optional `"confirm_camera": true`, which makes `camera_source` `owner` although the
  camera is unchanged. Without it an unchanged camera keeps its source, so saving notes never counts as confirming.
- Horizon Review sends it on "Confirm", or Return in an untouched camera field. Losing focus does not confirm.
