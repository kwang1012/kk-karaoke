"""Singers flag lyrics that look wrong; an admin sees which songs to fix. One row per song, however many reports."""
import json
import time

from managers import catalog


_POINTS_SCHEMA = (
    """CREATE TABLE IF NOT EXISTS lyrics_report_points (
        id INTEGER PRIMARY KEY AUTOINCREMENT, track_id TEXT NOT NULL, position REAL NOT NULL, reported REAL NOT NULL)""",
    "CREATE INDEX IF NOT EXISTS lyrics_report_points_track ON lyrics_report_points(track_id)",
)
_ready = False


def _ensure_points_table():
    """Migrations are run by hand (scripts/catalog_db.py): the table for report places is made on first use, so
    deploying this cannot break the report list on a catalog that has not been migrated yet. Same SQL as 0006."""
    global _ready
    if _ready:
        return
    for statement in _POINTS_SCHEMA:
        catalog.execute(statement)
    _ready = True


MAX_POINTS = 50  # per song: a song people keep flagging does not grow without end


def report(track_id: str, position: float | None = None):
    """One report. `position` is where in the song the singer was (seconds), so the admin can find what is off."""
    _ensure_points_table()
    now = time.time()
    catalog.execute("""INSERT INTO lyrics_reports(track_id,count,first_reported,last_reported) VALUES(?,1,?,?)
        ON CONFLICT(track_id) DO UPDATE SET count=count+1, last_reported=excluded.last_reported""", (track_id, now, now))
    if position is not None:
        catalog.execute("INSERT INTO lyrics_report_points(track_id,position,reported) VALUES(?,?,?)",
                        (track_id, round(position, 1), now))
        catalog.execute("""DELETE FROM lyrics_report_points WHERE track_id=? AND id NOT IN
            (SELECT id FROM lyrics_report_points WHERE track_id=? ORDER BY id DESC LIMIT ?)""",
                        (track_id, track_id, MAX_POINTS))


def listing():
    _ensure_points_table()
    rows = catalog.execute("""SELECT r.track_id, r.count, r.first_reported, r.last_reported, s.metadata
        FROM lyrics_reports r LEFT JOIN songs s ON s.id=r.track_id AND s.deleted=0
        ORDER BY r.last_reported DESC LIMIT 200""")
    positions: dict[str, list[float]] = {}
    for point in catalog.execute("SELECT track_id, position FROM lyrics_report_points ORDER BY position"):
        positions.setdefault(point["track_id"], []).append(point["position"])
    reports = []
    for row in rows:
        track = json.loads(row["metadata"] or "{}")
        reports.append({
            "track_id": row["track_id"], "name": track.get("name"),
            "artists": [a.get("name") for a in track.get("artists") or [] if isinstance(a, dict)],
            "positions": sorted(set(positions.get(row["track_id"], []))),
            "count": row["count"], "first_reported": row["first_reported"], "last_reported": row["last_reported"],
        })
    return reports


def dismiss(track_id: str):
    _ensure_points_table()
    catalog.execute("DELETE FROM lyrics_reports WHERE track_id=?", (track_id,))
    catalog.execute("DELETE FROM lyrics_report_points WHERE track_id=?", (track_id,))
