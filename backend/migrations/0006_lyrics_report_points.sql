CREATE TABLE IF NOT EXISTS lyrics_report_points (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id TEXT NOT NULL,
    position REAL NOT NULL,
    reported REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS lyrics_report_points_track ON lyrics_report_points(track_id);
