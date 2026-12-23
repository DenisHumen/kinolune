-- SPDX-License-Identifier: MPL-2.0
-- UI-036: internet trailers whose site does not play them in an embedded
-- player (removed, private, embedding forbidden). The next video of the
-- title is picked instead; after a while the video gets another chance. A
-- cache of the device: never synced.

CREATE TABLE trailer_refused (
    site          TEXT    NOT NULL CHECK (site IN ('youtube', 'vimeo')),
    video_key     TEXT    NOT NULL,
    refused_at_ms INTEGER NOT NULL,
    PRIMARY KEY (site, video_key)
) STRICT, WITHOUT ROWID;
