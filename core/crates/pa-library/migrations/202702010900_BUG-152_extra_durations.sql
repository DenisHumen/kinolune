-- SPDX-License-Identifier: MPL-2.0
-- BUG-152: how long an extra is.
--
-- The shallow scan makes no `files` row for an extra in a folder of its own
-- (`Featurettes/`, `Trailers/`), so the probe never read it and its card had
-- no duration. The probe writes it here, after the rest of the library.
--
--   duration_ms    of an extra; NULL if unknown.
--   probed_at_ms   when the probe read it, also when nothing came out of it;
--                  NULL: waits for the probe. Kept while path and size are
--                  the same, so a new analysis of the folder reads nothing.

ALTER TABLE group_assets ADD COLUMN duration_ms INTEGER
    CHECK (duration_ms IS NULL OR duration_ms > 0);
ALTER TABLE group_assets ADD COLUMN probed_at_ms INTEGER;
