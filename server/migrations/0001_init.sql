-- Accounts: a claimed number is the account. Each device on it is a station.
CREATE TABLE numbers (
  number TEXT PRIMARY KEY,
  created INTEGER NOT NULL
);

CREATE TABLE stations (
  id TEXT PRIMARY KEY,
  number TEXT NOT NULL REFERENCES numbers (number),
  name TEXT NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('phone', 'bridge')),
  width INTEGER NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  created INTEGER NOT NULL
);
CREATE INDEX stations_number ON stations (number);

-- Photos uploaded before a fax is sent. Content is in R2 under photos/<id>.
CREATE TABLE photos (
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  type TEXT NOT NULL,
  size INTEGER NOT NULL,
  created INTEGER NOT NULL
);

-- No content here: the HTML is in R2 under faxes/<id>.html.
CREATE TABLE faxes (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  sender TEXT NOT NULL REFERENCES stations (id),
  sender_number TEXT NOT NULL,
  photos INTEGER NOT NULL,
  created INTEGER NOT NULL,
  deleted INTEGER
);

CREATE TABLE fax_photos (
  fax_id TEXT NOT NULL REFERENCES faxes (id),
  n INTEGER NOT NULL,
  photo_id TEXT NOT NULL,
  PRIMARY KEY (fax_id, n)
);

-- One per receiving station. state: queued, sent, done. result: OK or FAIL once done.
CREATE TABLE transmissions (
  id TEXT PRIMARY KEY,
  fax_id TEXT NOT NULL REFERENCES faxes (id),
  station TEXT NOT NULL REFERENCES stations (id),
  to_number TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'queued',
  result TEXT,
  reason TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  start INTEGER,
  finish INTEGER,
  created INTEGER NOT NULL
);
CREATE INDEX transmissions_fax ON transmissions (fax_id);
CREATE INDEX transmissions_station ON transmissions (station, created);
