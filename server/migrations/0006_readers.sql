-- E-readers: a CrossPoint reader that shows a machine's newest fax as its
-- sleep screen (docs/plans/2026-12-13-crosspoint.md). One per machine. The
-- reader holds the token in a plugin config file on its SD card; the token
-- reads the screen image and nothing else. The image is in R2 under
-- screens/<machine>.bmp.
CREATE TABLE readers (
  machine TEXT PRIMARY KEY REFERENCES machines (id),
  token_hash TEXT NOT NULL UNIQUE,
  created INTEGER NOT NULL
);
