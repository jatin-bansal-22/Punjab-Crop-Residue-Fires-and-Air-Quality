-- =====================================================================
-- 03_queries.sql  --  the analytical queries (MySQL 8+ / 9)
-- Run ONE query at a time: click inside a query, then press
--   Ctrl+Enter  (Mac: Cmd+Enter)  in MySQL Workbench.
-- First line of every session:   USE punjab_fire_aqi;
-- =====================================================================
USE punjab_fire_aqi;

-- ---------------------------------------------------------------------
-- Q1. How many fire detections did each Punjab district have, year by year?
-- Concepts: JOIN (3 tables), GROUP BY, conditional aggregation (CASE), ORDER BY
-- ---------------------------------------------------------------------
SELECT d.district_name,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2018 THEN 1 ELSE 0 END) AS y2018,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2019 THEN 1 ELSE 0 END) AS y2019,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2020 THEN 1 ELSE 0 END) AS y2020,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2021 THEN 1 ELSE 0 END) AS y2021,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2022 THEN 1 ELSE 0 END) AS y2022,
       SUM(CASE WHEN YEAR(f.acq_ts_ist) = 2023 THEN 1 ELSE 0 END) AS y2023,
       COUNT(*) AS total
FROM fire_detection f
JOIN district d ON d.district_id = f.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE s.state_name = 'Punjab'
GROUP BY d.district_name
ORDER BY total DESC;

-- ---------------------------------------------------------------------
-- Q2. Top 3 districts each year, and how much each changed from the year before.
-- Concepts: CTE (WITH), window functions RANK() and LAG()
-- ---------------------------------------------------------------------
WITH yearly AS (
    SELECT d.district_name, YEAR(f.acq_ts_ist) AS yr, COUNT(*) AS fires
    FROM fire_detection f
    JOIN district d ON d.district_id = f.district_id
    JOIN state    s ON s.state_id    = d.state_id
    WHERE s.state_name = 'Punjab'
    GROUP BY d.district_name, YEAR(f.acq_ts_ist)
),
ranked AS (
    SELECT district_name, yr, fires,
           RANK() OVER (PARTITION BY yr ORDER BY fires DESC)           AS rnk,
           LAG(fires) OVER (PARTITION BY district_name ORDER BY yr)    AS prev_year_fires
    FROM yearly
)
SELECT yr, rnk, district_name, fires, prev_year_fires,
       ROUND(100.0 * (fires - prev_year_fires) / prev_year_fires, 1) AS pct_change
FROM ranked
WHERE rnk <= 3
ORDER BY yr, rnk;

-- ---------------------------------------------------------------------
-- Q3. For each Punjab station: average AQI in the burning season (15 Sep - 30 Nov)
--     versus the rest of the year, and the ratio between them.
-- Concepts: JOIN, conditional AVG, HAVING
-- ---------------------------------------------------------------------
SELECT t.station_name,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
                      THEN r.aqi END)) AS season_avg_aqi,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) NOT BETWEEN 915 AND 1130
                      THEN r.aqi END)) AS rest_of_year_avg_aqi,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130 THEN r.aqi END)
           / AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) NOT BETWEEN 915 AND 1130 THEN r.aqi END), 2) AS ratio
FROM aqi_reading r
JOIN station  t ON t.station_id  = r.station_id
JOIN district d ON d.district_id = t.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE s.state_name = 'Punjab' AND r.ts_ist < '2024-01-01'      -- study period only (excludes demo rows)
GROUP BY t.station_id, t.station_name
HAVING COUNT(*) > 10000
ORDER BY ratio DESC;

-- ---------------------------------------------------------------------
-- Q3B. Same question as Q3, but for each STATE: is the autumn air worse than the rest of the year,
--      and is Delhi / Haryana hit as hard as Punjab?   (all 4 states, all stations)
-- Concepts: JOIN across 4 tables, conditional AVG, GROUP BY state
-- ---------------------------------------------------------------------
SELECT s.state_name,
       COUNT(DISTINCT t.station_id) AS stations,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130 THEN r.aqi END)) AS season_avg_aqi,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) NOT BETWEEN 915 AND 1130 THEN r.aqi END)) AS rest_of_year_avg_aqi,
       ROUND(AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130 THEN r.aqi END)
           / AVG(CASE WHEN MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) NOT BETWEEN 915 AND 1130 THEN r.aqi END), 2) AS ratio
FROM aqi_reading r
JOIN station  t ON t.station_id  = r.station_id
JOIN district d ON d.district_id = t.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE r.ts_ist < '2024-01-01'                                  -- study period only (excludes demo rows)
GROUP BY s.state_id, s.state_name
ORDER BY ratio DESC;

-- ---------------------------------------------------------------------
-- Q4. THE KEY QUESTION: do days with more Punjab fires have worse air?
--     Pearson correlation between daily Punjab fire count and daily average AQI,
--     when the AQI is measured 0, 1, 2 ... 5 days AFTER the fires.
--     Change 'Punjab' in the aqi_daily part to 'NCT of Delhi' or 'Haryana' to see other states.
-- Concepts: several CTEs, CROSS JOIN, aggregate maths (MySQL has no CORR() function)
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
    SELECT DATE(r.ts_ist) AS d, AVG(r.aqi) AS avg_aqi
    FROM aqi_reading r
    JOIN station  t  ON t.station_id   = r.station_id
    JOIN district di ON di.district_id = t.district_id
    JOIN state    s  ON s.state_id     = di.state_id
    WHERE s.state_name = 'Punjab'            -- <- change here
    GROUP BY DATE(r.ts_ist)
),
lags AS (
    SELECT 0 AS k UNION ALL SELECT 1 UNION ALL SELECT 2
    UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
),
paired AS (
    SELECT l.k, f.fires AS x, a.avg_aqi AS y
    FROM fires_daily f
    CROSS JOIN lags l
    JOIN aqi_daily a ON TO_DAYS(a.d) = TO_DAYS(f.d) + l.k
    WHERE MONTH(f.d) * 100 + DAY(f.d) BETWEEN 915 AND 1130      -- burning season only
)
SELECT k AS days_after_fires,
       COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired
GROUP BY k
ORDER BY k;

-- ---------------------------------------------------------------------
-- Q5. THE SPATIAL JOIN: for the Patiala (Model Town) station, how many fires burned
--     within 100 km each day in the 2021 season, plus a rolling 3-day total,
--     next to that day's average AQI.
-- Concepts: bounding-box pre-filter + Haversine distance, CTEs, window SUM() with a frame
-- ---------------------------------------------------------------------
WITH s AS (
    SELECT station_id, latitude AS lat, longitude AS lon
    FROM station WHERE station_id = 1437
),
near_fires AS (
    SELECT DATE(f.acq_ts_ist) AS d, COUNT(*) AS fires, ROUND(SUM(f.frp)) AS total_frp
    FROM s
    JOIN fire_detection f
      ON f.latitude  BETWEEN s.lat - 100 / 111.0 AND s.lat + 100 / 111.0
     AND f.longitude BETWEEN s.lon - 100 / (111.0 * COS(RADIANS(s.lat)))
                         AND s.lon + 100 / (111.0 * COS(RADIANS(s.lat)))
    WHERE f.acq_ts_ist >= '2021-10-15' AND f.acq_ts_ist < '2021-11-16'
      AND 6371 * 2 * ASIN(SQRT(POW(SIN(RADIANS(f.latitude  - s.lat) / 2), 2)
                         + COS(RADIANS(s.lat)) * COS(RADIANS(f.latitude))
                         * POW(SIN(RADIANS(f.longitude - s.lon) / 2), 2))) <= 100
    GROUP BY DATE(f.acq_ts_ist)
),
aqi_d AS (
    SELECT DATE(r.ts_ist) AS d, ROUND(AVG(r.aqi)) AS avg_aqi
    FROM aqi_reading r JOIN s ON s.station_id = r.station_id
    WHERE r.ts_ist >= '2021-10-15' AND r.ts_ist < '2021-11-16'
    GROUP BY DATE(r.ts_ist)
)
SELECT n.d AS day, n.fires AS fires_within_100km,
       SUM(n.fires) OVER (ORDER BY n.d ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS fires_last_3_days,
       a.avg_aqi
FROM near_fires n
LEFT JOIN aqi_d a ON a.d = n.d
ORDER BY n.d;

-- ---------------------------------------------------------------------
-- Q6. Which stations were MORE polluted than the average station of their own state
--     during 15 Oct - 15 Nov 2021?
-- Concepts: CORRELATED subquery (the inner query depends on the outer row's state)
-- Note: Slow without an index on aqi_reading(ts_ist); see 05_indexes.sql
-- ---------------------------------------------------------------------
SELECT s.state_name, t.station_name, ROUND(AVG(r.aqi)) AS station_avg_aqi
FROM aqi_reading r
JOIN station  t ON t.station_id  = r.station_id
JOIN district d ON d.district_id = t.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE r.ts_ist >= '2021-10-15' AND r.ts_ist < '2021-11-16'
GROUP BY s.state_id, s.state_name, t.station_id, t.station_name
HAVING AVG(r.aqi) > (
        SELECT AVG(r2.aqi)
        FROM aqi_reading r2
        JOIN station  t2 ON t2.station_id  = r2.station_id
        JOIN district d2 ON d2.district_id = t2.district_id
        WHERE d2.state_id = s.state_id                       -- <- links inner query to the outer row
          AND r2.ts_ist >= '2021-10-15' AND r2.ts_ist < '2021-11-16')
ORDER BY s.state_name, station_avg_aqi DESC;

-- ---------------------------------------------------------------------
-- Q7. The single worst day (highest daily average AQI) for every Punjab station,
--     counting only burning-season days (15 Sep - 30 Nov). Without this filter the
--     worst days fall in June 2018, which is outside the stubble season and that the cause was not investigated.
-- Concepts: CTEs, ROW_NUMBER() OVER (PARTITION BY ...)
-- ---------------------------------------------------------------------
WITH daily AS (
    SELECT t.station_name, DATE(r.ts_ist) AS d,
           ROUND(AVG(r.aqi)) AS avg_aqi, MAX(r.aqi) AS peak_hour_aqi
    FROM aqi_reading r
    JOIN station  t ON t.station_id  = r.station_id
    JOIN district di ON di.district_id = t.district_id
    JOIN state    s ON s.state_id    = di.state_id
    WHERE s.state_name = 'Punjab' AND r.ts_ist < '2024-01-01'
      AND MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
    GROUP BY t.station_id, t.station_name, DATE(r.ts_ist)
),
ranked AS (
    SELECT daily.*, ROW_NUMBER() OVER (PARTITION BY station_name ORDER BY avg_aqi DESC) AS rn
    FROM daily
)
SELECT station_name, d AS worst_day, avg_aqi, peak_hour_aqi
FROM ranked
WHERE rn = 1
ORDER BY avg_aqi DESC;

-- ---------------------------------------------------------------------
-- Q8. How many hours did each Punjab station spend in 'Very Poor' or 'Severe' air
--     during each burning season (2018-2023)? (percentage of its recorded hours)
-- Concepts: joining to a lookup table with BETWEEN, conditional counting
-- ---------------------------------------------------------------------
SELECT t.station_name, YEAR(r.ts_ist) AS yr,
       COUNT(*) AS hours_recorded,
       SUM(CASE WHEN c.category_id >= 5 THEN 1 ELSE 0 END) AS hours_very_poor_or_severe,
       ROUND(100.0 * SUM(CASE WHEN c.category_id >= 5 THEN 1 ELSE 0 END) / COUNT(*), 1) AS pct_of_hours
FROM aqi_reading r
JOIN aqi_category c ON r.aqi BETWEEN c.min_aqi AND c.max_aqi
JOIN station  t  ON t.station_id   = r.station_id
JOIN district di ON di.district_id = t.district_id
JOIN state    s  ON s.state_id     = di.state_id
WHERE s.state_name = 'Punjab'
  AND MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
  AND YEAR(r.ts_ist) BETWEEN 2018 AND 2023   -- 2017 covers only 3 stations; later years excluded (demo rows)
GROUP BY t.station_id, t.station_name, YEAR(r.ts_ist)
ORDER BY yr, pct_of_hours DESC;

-- ---------------------------------------------------------------------
-- Q8B. Same as Q8 but for each STATE: what share of all recorded hours in each burning season
--      was 'Very Poor' or 'Severe' (AQI 301+)?  (2018-2023, all stations of the state)
-- Concepts: lookup-table join with BETWEEN, GROUP BY state and year
-- ---------------------------------------------------------------------
SELECT s.state_name, YEAR(r.ts_ist) AS yr,
       COUNT(DISTINCT t.station_id) AS stations_reporting,      -- the station mix changes by year: read with care
       COUNT(*) AS hours_recorded,
       ROUND(100.0 * SUM(CASE WHEN c.category_id >= 5 THEN 1 ELSE 0 END) / COUNT(*), 1) AS pct_very_poor_or_severe
FROM aqi_reading r
JOIN aqi_category c ON r.aqi BETWEEN c.min_aqi AND c.max_aqi
JOIN station  t  ON t.station_id   = r.station_id
JOIN district di ON di.district_id = t.district_id
JOIN state    s  ON s.state_id     = di.state_id
WHERE MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130
  AND YEAR(r.ts_ist) BETWEEN 2018 AND 2023
GROUP BY s.state_id, s.state_name, YEAR(r.ts_ist)
ORDER BY yr, pct_very_poor_or_severe DESC;
