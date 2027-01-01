-- SPDX-License-Identifier: MPL-2.0
--
-- BUG-480: the probe now reads the colour of an HEVC video from the stream
-- when the container leaves it out, so such a film is known as HDR. Ten-bit
-- HEVC files probed without a transfer function are probed again on the next
-- scan (only the probe stamp is cleared, as in MUS-018). Data only, no
-- schema change (LIB-002).

UPDATE files SET probed_at_ms = NULL
WHERE probed_at_ms IS NOT NULL
  AND json_extract(video_json, '$.codec') = 'hevc'
  AND json_extract(video_json, '$.bit_depth') >= 10
  AND json_extract(video_json, '$.color_transfer') IS NULL;
