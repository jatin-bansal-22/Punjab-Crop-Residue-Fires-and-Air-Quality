-- =====================================================================
-- 04_objects.sql  --  views, a stored function, a stored procedure with a transaction,
--                     and a trigger.   (MySQL 8+ / 9)
-- Run it in pieces: select a block and press Ctrl+Shift+Enter (Mac: Cmd+Shift+Enter),
-- or run the whole file with the lightning bolt.
-- =====================================================================
USE punjab_fire_aqi;

-- =====================================================================
-- PART A: VIEWS  (a saved query that behaves like a table; stores no data itself)
-- =====================================================================
CREATE OR REPLACE VIEW v_reading_category AS
SELECT r.station_id, r.ts_ist, r.aqi, c.category_name
FROM aqi_reading r
JOIN aqi_category c ON r.aqi BETWEEN c.min_aqi AND c.max_aqi;

CREATE OR REPLACE VIEW v_district_year_fires AS
SELECT s.state_name, d.district_id, d.district_name,
       YEAR(f.acq_ts_ist) AS yr,
       COUNT(*)           AS fires,
       ROUND(SUM(f.frp))  AS total_frp
FROM fire_detection f
JOIN district d ON d.district_id = f.district_id
JOIN state    s ON s.state_id    = d.state_id
GROUP BY s.state_name, d.district_id, d.district_name, YEAR(f.acq_ts_ist);

CREATE OR REPLACE VIEW v_station_daily_aqi AS
SELECT t.station_id, t.station_name, d.district_name, s.state_name,
       DATE(r.ts_ist)    AS obs_date,
       ROUND(AVG(r.aqi)) AS avg_aqi,
       MAX(r.aqi)        AS max_aqi,
       COUNT(*)          AS hours_recorded
FROM aqi_reading r
JOIN station  t ON t.station_id  = r.station_id
JOIN district d ON d.district_id = t.district_id
JOIN state    s ON s.state_id    = d.state_id
GROUP BY t.station_id, t.station_name, d.district_name, s.state_name, DATE(r.ts_ist);

-- Try the views:
SELECT * FROM v_district_year_fires WHERE state_name = 'Punjab' AND yr = 2021 ORDER BY fires DESC LIMIT 5;
SELECT * FROM v_station_daily_aqi WHERE station_id = 1437 AND obs_date BETWEEN '2021-11-01' AND '2021-11-07';
SELECT category_name, COUNT(*) AS hours
FROM v_reading_category WHERE station_id = 1437 AND ts_ist >= '2021-10-15' AND ts_ist < '2021-11-16'
GROUP BY category_name ORDER BY hours DESC;

-- =====================================================================
-- PART B: STORED FUNCTION  (returns one value; can be used inside any query)
-- =====================================================================
DROP FUNCTION IF EXISTS fn_aqi_category;
DELIMITER $$
CREATE FUNCTION fn_aqi_category(p_aqi INT) RETURNS VARCHAR(20)
READS SQL DATA
BEGIN
    DECLARE v_name VARCHAR(20);
    SELECT category_name INTO v_name FROM aqi_category WHERE p_aqi BETWEEN min_aqi AND max_aqi;
    RETURN v_name;
END$$
DELIMITER ;

SELECT fn_aqi_category(35) AS a, fn_aqi_category(232) AS b, fn_aqi_category(455) AS c;

-- =====================================================================
-- PART C: STORED PROCEDURE + TRANSACTION
-- Fills station_fire_exposure: for every station and day, the number of fires within
-- p_radius_km kilometres. Either ALL rows are written or NONE (rollback on any error).
-- Days with no fire nearby get no row (read a missing row as 0).
-- =====================================================================
DROP PROCEDURE IF EXISTS sp_refresh_exposure;
DELIMITER $$
CREATE PROCEDURE sp_refresh_exposure(IN p_radius_km INT, IN p_start DATE, IN p_end DATE)
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;          -- undo everything if anything fails
        RESIGNAL;          -- and report the original error
    END;

    START TRANSACTION;

    DELETE FROM station_fire_exposure
    WHERE radius_km = p_radius_km AND obs_date BETWEEN p_start AND p_end;

    INSERT INTO station_fire_exposure (station_id, obs_date, radius_km, fire_count, total_frp)
    SELECT s.station_id, DATE(f.acq_ts_ist), p_radius_km, COUNT(*), SUM(f.frp)
    FROM station s
    JOIN fire_detection f
      ON f.latitude  BETWEEN s.latitude  - p_radius_km / 111.0 AND s.latitude  + p_radius_km / 111.0
     AND f.longitude BETWEEN s.longitude - p_radius_km / (111.0 * COS(RADIANS(s.latitude)))
                         AND s.longitude + p_radius_km / (111.0 * COS(RADIANS(s.latitude)))
    WHERE f.acq_ts_ist >= p_start AND f.acq_ts_ist < DATE_ADD(p_end, INTERVAL 1 DAY)
      AND 6371 * 2 * ASIN(SQRT(POW(SIN(RADIANS(f.latitude  - s.latitude) / 2), 2)
                         + COS(RADIANS(s.latitude)) * COS(RADIANS(f.latitude))
                         * POW(SIN(RADIANS(f.longitude - s.longitude) / 2), 2))) <= p_radius_km
    GROUP BY s.station_id, DATE(f.acq_ts_ist);

    COMMIT;

    SELECT COUNT(*) AS rows_in_exposure_table
    FROM station_fire_exposure
    WHERE radius_km = p_radius_km AND obs_date BETWEEN p_start AND p_end;
END$$
DELIMITER ;

-- Run it for the 2021 burning season, 100 km radius (may take up to a minute):
CALL sp_refresh_exposure(100, '2021-09-15', '2021-11-30');

-- Which stations had the most fire activity within 100 km?
SELECT t.station_name, SUM(e.fire_count) AS fires_within_100km, MAX(e.fire_count) AS worst_day
FROM station_fire_exposure e
JOIN station t ON t.station_id = e.station_id
WHERE e.radius_km = 100
GROUP BY t.station_id, t.station_name
ORDER BY fires_within_100km DESC
LIMIT 10;

-- =====================================================================
-- PART D: TRIGGER  (runs automatically after every new AQI reading)
-- If the new reading reaches an active alert rule, one row is added to alert_log
-- (the highest rule it reaches). We create it AFTER the bulk load on purpose: otherwise
-- loading 3.4 million historical rows would have created hundreds of thousands of alerts.
-- =====================================================================
DROP TRIGGER IF EXISTS trg_reading_alert;
DELIMITER $$
CREATE TRIGGER trg_reading_alert
AFTER INSERT ON aqi_reading
FOR EACH ROW
BEGIN
    INSERT INTO alert_log (rule_id, station_id, ts_ist, aqi)
    SELECT rule_id, NEW.station_id, NEW.ts_ist, NEW.aqi
    FROM alert_rule
    WHERE is_active = TRUE AND min_aqi <= NEW.aqi
    ORDER BY min_aqi DESC
    LIMIT 1;
END$$
DELIMITER ;

-- DEMO 1: a Severe reading (alert expected) and a Good reading (no alert expected).
-- (These two rows are made-up test readings for the demo, not real data.)
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (1437, '2026-11-13 12:00:00', 455);
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (1437, '2026-11-13 13:00:00', 80);

SELECT a.alert_id, ru.rule_name, t.station_name, a.ts_ist, a.aqi, fn_aqi_category(a.aqi) AS category
FROM alert_log a
JOIN alert_rule ru ON ru.rule_id    = a.rule_id
JOIN station    t  ON t.station_id  = a.station_id;
-- Expected: exactly ONE row (the 455 reading, rule 'Severe'). The reading of 80 made no alert.

-- DEMO 2: a TRANSACTION that is cancelled. The reading AND the alert the trigger created vanish together.
START TRANSACTION;
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (1437, '2026-11-13 14:00:00', 470);
SELECT COUNT(*) AS alerts_inside_transaction FROM alert_log;     -- expected 2
ROLLBACK;
SELECT COUNT(*) AS alerts_after_rollback FROM alert_log;         -- expected 1

-- CLEAN UP the demo rows (Workbench "safe update" mode needs a key in the WHERE clause)
DELETE FROM alert_log  WHERE alert_id > 0;
DELETE FROM aqi_reading WHERE station_id = 1437 AND ts_ist >= '2026-01-01';
