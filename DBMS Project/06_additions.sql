-- =====================================================================
-- 06_additions.sql  --  Q9 to Q12: the "so what" queries, Punjab AND its neighbours.  (MySQL 8+ / 9)
-- Nothing to set up. Click inside ONE statement and press Cmd+Enter to run just that one.
-- =====================================================================
USE punjab_fire_aqi;

-- ---------------------------------------------------------------------
-- Q9. THE KEY QUESTION, for every state: when Punjab has more fires, is the air worse - in Punjab,
--     and also in Haryana, Delhi and Chandigarh?  Pearson correlation between the daily number of
--     PUNJAB fire detections and each state's daily average AQI, measured 0 to 5 days later.
--     (Corrects the first version, Q4, which left out days with zero fires: a day with no fires has
--      no row, so here we start from the days that have AQI data and count a missing fire row as 0.)
-- Concepts: CTEs, LEFT JOIN + COALESCE, CROSS JOIN, aggregate maths (MySQL has no CORR() function)
-- ---------------------------------------------------------------------
WITH fires_daily AS (
    SELECT DATE(f.acq_ts_ist) AS d, COUNT(*) AS fires
    FROM fire_detection f
    JOIN district di ON di.district_id = f.district_id
    JOIN state    s  ON s.state_id     = di.state_id
    WHERE s.state_name = 'Punjab'
    GROUP BY DATE(f.acq_ts_ist)
),
aqi_daily AS (
    SELECT s.state_name, DATE(r.ts_ist) AS d, AVG(r.aqi) AS avg_aqi
    FROM aqi_reading r
    JOIN station  t  ON t.station_id   = r.station_id
    JOIN district di ON di.district_id = t.district_id
    JOIN state    s  ON s.state_id     = di.state_id
    GROUP BY s.state_name, DATE(r.ts_ist)
),
lags AS (
    SELECT 0 AS k UNION ALL SELECT 1 UNION ALL SELECT 2
    UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
),
paired AS (
    SELECT b.state_name, l.k, COALESCE(f.fires, 0) AS x, a.avg_aqi AS y
    FROM aqi_daily b                                                -- b = each state's days with AQI data
    CROSS JOIN lags l
    LEFT JOIN fires_daily f ON f.d = b.d                            -- no fire row = 0 fires
    JOIN aqi_daily a        ON a.state_name = b.state_name
                           AND TO_DAYS(a.d) = TO_DAYS(b.d) + l.k    -- the same state's AQI k days later
    WHERE b.d BETWEEN '2018-09-15' AND '2023-12-31'                                       -- fire data starts in 2018
      AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130          -- burning season only
)
SELECT state_name, k AS days_after_fires, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired
GROUP BY state_name, k
ORDER BY state_name, k;

-- ---------------------------------------------------------------------
-- Q10. THE MONITORING GAP: where are the fires, and where are the air-quality stations?
--      Part A: every Punjab district with its fires, its share, and how many stations it has.
-- Concepts: correlated scalar subquery in SELECT, window function SUM() OVER ()
-- ---------------------------------------------------------------------
SELECT d.district_name,
       COUNT(*) AS fires,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_punjab_fires,
       (SELECT COUNT(*) FROM station t WHERE t.district_id = d.district_id) AS stations_in_district
FROM fire_detection f
JOIN district d ON d.district_id = f.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE s.state_name = 'Punjab'
GROUP BY d.district_id, d.district_name
ORDER BY fires DESC;

--      Part B: the one-number summary - Punjab fires in districts that have NO station.
-- Concepts: NOT EXISTS (anti-join)
SELECT COUNT(*) AS fires_in_districts_without_a_station,
       ROUND(100.0 * COUNT(*) / (SELECT COUNT(*)
                                 FROM fire_detection f2
                                 JOIN district d2 ON d2.district_id = f2.district_id
                                 JOIN state    s2 ON s2.state_id    = d2.state_id
                                 WHERE s2.state_name = 'Punjab'), 1) AS pct_of_all_punjab_fires
FROM fire_detection f
JOIN district d ON d.district_id = f.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE s.state_name = 'Punjab'
  AND NOT EXISTS (SELECT 1 FROM station t WHERE t.district_id = d.district_id);

--      Part C: the same picture for EVERY state in the database (fires seen vs stations available).
-- Concepts: correlated scalar subqueries
SELECT s.state_name,
       (SELECT COUNT(*) FROM fire_detection f JOIN district d ON d.district_id = f.district_id
        WHERE d.state_id = s.state_id) AS fires,
       (SELECT COUNT(*) FROM station t JOIN district d ON d.district_id = t.district_id
        WHERE d.state_id = s.state_id) AS stations
FROM state s
ORDER BY fires DESC;

-- ---------------------------------------------------------------------
-- Q11. Year by year: Punjab's fire total next to the average burning-season AQI of Punjab,
--      Haryana and Delhi.  Do the years with more fires also have worse air - and does Delhi follow Punjab?
-- Concepts: two derived tables (subqueries in FROM) joined on year, conditional AVG
-- ---------------------------------------------------------------------
SELECT fy.yr, fy.fires AS punjab_fires,
       ay.punjab_aqi, ay.haryana_aqi, ay.delhi_aqi,
       ay.punjab_stations, ay.haryana_stations, ay.delhi_stations      -- stations that reported: it changes by year
FROM (SELECT YEAR(f.acq_ts_ist) AS yr, COUNT(*) AS fires
      FROM fire_detection f
      JOIN district d ON d.district_id = f.district_id
      JOIN state    s ON s.state_id    = d.state_id
      WHERE s.state_name = 'Punjab'
      GROUP BY YEAR(f.acq_ts_ist)) fy
JOIN (SELECT YEAR(r.ts_ist) AS yr,
             ROUND(AVG(CASE WHEN s.state_name = 'Punjab'       THEN r.aqi END)) AS punjab_aqi,
             ROUND(AVG(CASE WHEN s.state_name = 'Haryana'      THEN r.aqi END)) AS haryana_aqi,
             ROUND(AVG(CASE WHEN s.state_name = 'NCT of Delhi' THEN r.aqi END)) AS delhi_aqi,
             COUNT(DISTINCT CASE WHEN s.state_name = 'Punjab'       THEN t.station_id END) AS punjab_stations,
             COUNT(DISTINCT CASE WHEN s.state_name = 'Haryana'      THEN t.station_id END) AS haryana_stations,
             COUNT(DISTINCT CASE WHEN s.state_name = 'NCT of Delhi' THEN t.station_id END) AS delhi_stations
      FROM aqi_reading r
      JOIN station  t ON t.station_id  = r.station_id
      JOIN district d ON d.district_id = t.district_id
      JOIN state    s ON s.state_id    = d.state_id
      WHERE MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
      GROUP BY YEAR(r.ts_ist)) ay ON ay.yr = fy.yr
WHERE fy.yr BETWEEN 2018 AND 2023
ORDER BY fy.yr;

-- ---------------------------------------------------------------------
-- Q12. The 3 worst burning-season days of each state (state-wide daily average AQI), and how many
--      Punjab fire detections were recorded on that same day.
-- Concepts: CTEs, ROW_NUMBER() OVER (PARTITION BY state), LEFT JOIN
-- ---------------------------------------------------------------------
WITH state_day AS (
    SELECT s.state_name, DATE(r.ts_ist) AS d, ROUND(AVG(r.aqi)) AS avg_aqi
    FROM aqi_reading r
    JOIN station  t ON t.station_id  = r.station_id
    JOIN district di ON di.district_id = t.district_id
    JOIN state    s ON s.state_id    = di.state_id
    WHERE MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
      AND YEAR(r.ts_ist) BETWEEN 2018 AND 2023
    GROUP BY s.state_name, DATE(r.ts_ist)
),
ranked AS (
    SELECT state_day.*, ROW_NUMBER() OVER (PARTITION BY state_name ORDER BY avg_aqi DESC) AS rn
    FROM state_day
),
punjab_fires AS (
    SELECT DATE(f.acq_ts_ist) AS d, COUNT(*) AS fires
    FROM fire_detection f
    JOIN district di ON di.district_id = f.district_id
    JOIN state    s  ON s.state_id     = di.state_id
    WHERE s.state_name = 'Punjab'
    GROUP BY DATE(f.acq_ts_ist)
)
SELECT r.state_name, r.rn AS rank_in_state, r.d AS day, r.avg_aqi,
       COALESCE(pf.fires, 0) AS punjab_fires_that_day
FROM ranked r
LEFT JOIN punjab_fires pf ON pf.d = r.d
WHERE r.rn <= 3
ORDER BY r.state_name, r.rn;
