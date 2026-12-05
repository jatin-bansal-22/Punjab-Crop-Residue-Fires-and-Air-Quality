-- =====================================================================
-- 07_robustness.sql  --  Q13 to Q16: do our main findings HOLD UP?   (MySQL 8+ / 9)
-- These queries make every claim in the report reproducible in SQL.
-- Click inside ONE statement and press Cmd+Enter to run just that one.
-- =====================================================================
USE punjab_fire_aqi;

-- ---------------------------------------------------------------------
-- Q13. Is the fire-AQI link the same in EVERY season, or is it an accident of pooling six years?
--      Correlation of daily Punjab fires with Punjab AQI (same day and next day), season by season.
-- Concepts: CTEs, LEFT JOIN + COALESCE, GROUP BY year, aggregate maths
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
    WHERE s.state_name = 'Punjab'
    GROUP BY DATE(r.ts_ist)
),
lags AS (SELECT 0 AS k UNION ALL SELECT 1),
paired AS (
    SELECT YEAR(b.d) AS yr, l.k, COALESCE(f.fires, 0) AS x, a.avg_aqi AS y
    FROM aqi_daily b
    CROSS JOIN lags l
    LEFT JOIN fires_daily f ON f.d = b.d
    JOIN aqi_daily a        ON TO_DAYS(a.d) = TO_DAYS(b.d) + l.k
    WHERE b.d BETWEEN '2018-09-15' AND '2023-12-31' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
)
SELECT yr AS season, k AS days_after_fires, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired
GROUP BY yr, k
ORDER BY yr, k;

-- ---------------------------------------------------------------------
-- Q14. Does Diwali (firecrackers) explain the link?  Same correlation as Q9 for Punjab, first using
--      all season days, then WITHOUT the 6 days around each Diwali (2 days before to 3 days after).
--      Diwali dates (Lakshmi Puja, New Delhi) from published calendars: calendarific.com, drikpanchang.com.
-- Concepts: inline CTE of constants, NOT EXISTS, UNION ALL
-- ---------------------------------------------------------------------
WITH diwali AS (
    SELECT DATE('2018-11-07') AS d UNION ALL SELECT DATE('2019-10-27') UNION ALL SELECT DATE('2020-11-14')
    UNION ALL SELECT DATE('2021-11-04') UNION ALL SELECT DATE('2022-10-24') UNION ALL SELECT DATE('2023-11-12')
),
fires_daily AS (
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
    WHERE s.state_name = 'Punjab'
    GROUP BY DATE(r.ts_ist)
),
lags AS (SELECT 0 AS k UNION ALL SELECT 1 UNION ALL SELECT 2),
paired AS (
    SELECT l.k, COALESCE(f.fires, 0) AS x, a.avg_aqi AS y,
           NOT EXISTS (SELECT 1 FROM diwali w
                       WHERE TO_DAYS(b.d) BETWEEN TO_DAYS(w.d) - 2 AND TO_DAYS(w.d) + 3) AS outside_diwali
    FROM aqi_daily b
    CROSS JOIN lags l
    LEFT JOIN fires_daily f ON f.d = b.d
    JOIN aqi_daily a        ON TO_DAYS(a.d) = TO_DAYS(b.d) + l.k
    WHERE b.d BETWEEN '2018-09-15' AND '2023-12-31' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
)
SELECT 'all season days' AS scenario, k AS days_after_fires, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired GROUP BY k
UNION ALL
SELECT 'without the Diwali window', k, COUNT(*),
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3)
FROM paired WHERE outside_diwali = 1 GROUP BY k
ORDER BY scenario, days_after_fires;

-- ---------------------------------------------------------------------
-- Q15. The strictest test: do DAY-TO-DAY CHANGES move together?  Both fires and AQI climb through
--      the autumn, which alone creates a correlation. Here we correlate the CHANGE in fires from
--      yesterday to today with the change in AQI (same day, and the following day).
-- Concepts: window functions LAG() / LEAD() with PARTITION BY season, correlation of differences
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
    WHERE s.state_name = 'Punjab'
    GROUP BY DATE(r.ts_ist)
),
series AS (
    SELECT b.d, YEAR(b.d) AS yr, COALESCE(f.fires, 0) AS x, b.avg_aqi AS y
    FROM aqi_daily b
    LEFT JOIN fires_daily f ON f.d = b.d
    WHERE b.d BETWEEN '2018-09-15' AND '2023-12-31' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
),
changes AS (
    SELECT x - LAG(x) OVER w   AS dx,
           y - LAG(y) OVER w   AS dy_same_day,
           LEAD(y) OVER w - y  AS dy_next_day
    FROM series
    WINDOW w AS (PARTITION BY yr ORDER BY d)
)
SELECT 'AQI change, same day' AS compared, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(dx * dy_same_day) - SUM(dx) * SUM(dy_same_day))
           / (SQRT(COUNT(*) * SUM(dx * dx) - SUM(dx) * SUM(dx))
            * SQRT(COUNT(*) * SUM(dy_same_day * dy_same_day) - SUM(dy_same_day) * SUM(dy_same_day))), 3) AS correlation_r
FROM changes WHERE dx IS NOT NULL AND dy_same_day IS NOT NULL
UNION ALL
SELECT 'AQI change, next day', COUNT(*),
       ROUND((COUNT(*) * SUM(dx * dy_next_day) - SUM(dx) * SUM(dy_next_day))
           / (SQRT(COUNT(*) * SUM(dx * dx) - SUM(dx) * SUM(dx))
            * SQRT(COUNT(*) * SUM(dy_next_day * dy_next_day) - SUM(dy_next_day) * SUM(dy_next_day))), 3)
FROM changes WHERE dx IS NOT NULL AND dy_next_day IS NOT NULL;

-- ---------------------------------------------------------------------
-- Q16. THE MONITORING GAP BY DISTANCE (a fairer measure than Q10, which counts districts):
--      how far is each Punjab fire from the NEAREST Punjab air-quality station?
-- Concepts: CROSS JOIN, Haversine distance, MIN() per group, CASE buckets, window SUM() OVER ()
-- ---------------------------------------------------------------------
WITH pj_station AS (
    SELECT t.station_id, t.latitude AS lat, t.longitude AS lon
    FROM station t
    JOIN district d ON d.district_id = t.district_id
    JOIN state    s ON s.state_id    = d.state_id
    WHERE s.state_name = 'Punjab'
),
pj_fire AS (
    SELECT f.fire_id, f.latitude AS lat, f.longitude AS lon
    FROM fire_detection f
    JOIN district d ON d.district_id = f.district_id
    JOIN state    s ON s.state_id    = d.state_id
    WHERE s.state_name = 'Punjab'
),
nearest AS (
    SELECT p.fire_id,
           MIN(6371 * 2 * ASIN(SQRT(POW(SIN(RADIANS(p.lat - t.lat) / 2), 2)
                         + COS(RADIANS(t.lat)) * COS(RADIANS(p.lat))
                         * POW(SIN(RADIANS(p.lon - t.lon) / 2), 2)))) AS km
    FROM pj_fire p
    CROSS JOIN pj_station t
    GROUP BY p.fire_id
)
SELECT CASE WHEN km <= 25  THEN '1) 0-25 km'
            WHEN km <= 50  THEN '2) 25-50 km'
            WHEN km <= 100 THEN '3) 50-100 km'
            ELSE                '4) over 100 km' END AS distance_to_nearest_punjab_station,
       COUNT(*) AS fires,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_punjab_fires
FROM nearest
GROUP BY 1
ORDER BY 1;
