-- =====================================================================
-- 05_indexes.sql  --  measure what an index really does.   (MySQL 8.0.18+ for EXPLAIN ANALYZE)
-- Run each EXPLAIN ANALYZE on its own.
-- WHAT TO LOOK AT in each result:
--   * "Table scan" / type ALL  = reads every row (slow).   "Index range scan" = reads only what it needs.
--   * "rows=" is how many rows were read;  "actual time=" is milliseconds.
-- =====================================================================
USE punjab_fire_aqi;

-- Indexes that already exist (PRIMARY KEYs and foreign keys create indexes automatically):
SHOW INDEX FROM aqi_reading;
SHOW INDEX FROM fire_detection;

-- ---------- EXPERIMENT 1: AQI readings for a date range (all stations) ----------
-- The primary key is (station_id, ts_ist). The range is on ts_ist ALONE, so the PK cannot be used:
-- an index is searched from its LEFT-MOST column.
-- BEFORE:
EXPLAIN ANALYZE
SELECT AVG(aqi) FROM aqi_reading
WHERE ts_ist >= '2021-10-15' AND ts_ist < '2021-11-16';

-- ---------- EXPERIMENT 2: fires near one station on a date range ----------
-- BEFORE:
EXPLAIN ANALYZE
SELECT DATE(f.acq_ts_ist) AS d, COUNT(*)
FROM station s
JOIN fire_detection f
  ON f.latitude  BETWEEN s.latitude  - 100 / 111.0 AND s.latitude  + 100 / 111.0
 AND f.longitude BETWEEN s.longitude - 100 / (111.0 * COS(RADIANS(s.latitude)))
                     AND s.longitude + 100 / (111.0 * COS(RADIANS(s.latitude)))
WHERE s.station_id = 1437
  AND f.acq_ts_ist >= '2021-10-15' AND f.acq_ts_ist < '2021-11-16'
GROUP BY DATE(f.acq_ts_ist);

-- ---------- CREATE THE INDEXES (each takes a few seconds to a minute) ----------
CREATE INDEX idx_reading_ts  ON aqi_reading   (ts_ist);
-- Column order matters: time first, because every query filters on a time window.
CREATE INDEX idx_fire_ts_geo ON fire_detection (acq_ts_ist, latitude, longitude);
ANALYZE TABLE aqi_reading, fire_detection;

-- ---------- AFTER: run the same two EXPLAIN ANALYZE statements again ----------
EXPLAIN ANALYZE
SELECT AVG(aqi) FROM aqi_reading
WHERE ts_ist >= '2021-10-15' AND ts_ist < '2021-11-16';

EXPLAIN ANALYZE
SELECT DATE(f.acq_ts_ist) AS d, COUNT(*)
FROM station s
JOIN fire_detection f
  ON f.latitude  BETWEEN s.latitude  - 100 / 111.0 AND s.latitude  + 100 / 111.0
 AND f.longitude BETWEEN s.longitude - 100 / (111.0 * COS(RADIANS(s.latitude)))
                     AND s.longitude + 100 / (111.0 * COS(RADIANS(s.latitude)))
WHERE s.station_id = 1437
  AND f.acq_ts_ist >= '2021-10-15' AND f.acq_ts_ist < '2021-11-16'
GROUP BY DATE(f.acq_ts_ist);

-- ---------- EXPERIMENT 3: Q6 from 03_queries.sql ----------
-- Workbench shows "Duration" under the result grid. Run Q6 from 03_queries.sql, note the time,
-- then run it again now that idx_reading_ts exists, and note the new time.
