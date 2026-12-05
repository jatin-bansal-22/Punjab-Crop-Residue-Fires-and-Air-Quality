-- =====================================================================
-- 08_housekeeping.sql  --  completeness: fill the summary table, prove the constraints work,
--                          give the app a limited-rights user, and back up the database.   (MySQL 8+ / 9)
-- Run ONE statement at a time (Cmd+Enter). Parts B and C(test) are SUPPOSED to produce red errors:
-- Errors are expected here and show the constraints work.
-- =====================================================================
USE punjab_fire_aqi;

-- ---------------------------------------------------------------------
-- PART A. Fill the pre-computed summary table for all six seasons (100 km radius).
-- (04_objects.sql only filled 2021.) Each CALL takes under a minute.
-- ---------------------------------------------------------------------
CALL sp_refresh_exposure(100, '2018-09-15', '2018-12-01');
CALL sp_refresh_exposure(100, '2019-09-15', '2019-12-01');
CALL sp_refresh_exposure(100, '2020-09-15', '2020-12-01');
CALL sp_refresh_exposure(100, '2021-09-15', '2021-12-01');
CALL sp_refresh_exposure(100, '2022-09-15', '2022-12-01');
CALL sp_refresh_exposure(100, '2023-09-15', '2023-12-01');

-- which stations lived next to the most fire activity over all six seasons?
SELECT t.station_name, SUM(e.fire_count) AS fires_within_100km, MAX(e.fire_count) AS worst_day
FROM station_fire_exposure e
JOIN station t ON t.station_id = e.station_id
WHERE e.radius_km = 100
GROUP BY t.station_id, t.station_name
ORDER BY fires_within_100km DESC
LIMIT 10;

-- ---------------------------------------------------------------------
-- PART B. CONSTRAINT TESTS: every one of these must be REJECTED by the database.
-- Run each separately. Expected error shown after each line.
-- ---------------------------------------------------------------------
-- B1. AQI above 500 (CHECK constraint)                      -> Error 3819: Check constraint 'chk_reading_aqi' is violated
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (1437, '2030-01-01 00:00:00', 900);

-- B2. A reading for a station that does not exist (FOREIGN KEY) -> Error 1452: Cannot add or update a child row
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (99999, '2030-01-01 00:00:00', 100);

-- B3. A second reading for the same station and hour (PRIMARY KEY) -> Error 1062: Duplicate entry
INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (1437, '2022-11-05 00:00:00', 100);

-- B4. An impossible confidence code (CHECK)                  -> Error 3819: Check constraint 'chk_fire_conf' is violated
INSERT INTO fire_detection (acq_ts_ist, latitude, longitude, brightness, frp, confidence, day_night, district_id)
VALUES ('2030-01-01 12:00:00', 30.0, 75.0, 300, 5, 'x', 'D', 1);

-- B5. A station with an impossible latitude (CHECK)          -> Error 3819: Check constraint 'chk_station_lat' is violated
INSERT INTO station (station_id, station_name, city, agency_id, latitude, longitude, district_id)
VALUES (60000, 'Test station', 'Test', 1, 95, 75, 1);

-- B6. Deleting a state that districts still point to (FOREIGN KEY) -> Error 1451: Cannot delete or update a parent row
DELETE FROM state WHERE state_name = 'Punjab';

-- ---------------------------------------------------------------------
-- PART C. AUTHORIZATION: a limited-rights user for the web app (instead of 'root').
-- Change the password below. The procedure, function and trigger run with the rights of the account
-- that created them, so this user does not need extra rights for them.
-- ---------------------------------------------------------------------
CREATE USER IF NOT EXISTS 'fire_app'@'localhost' IDENTIFIED BY 'ChangeThisPassword#1';
GRANT SELECT, EXECUTE ON punjab_fire_aqi.* TO 'fire_app'@'localhost';        -- read everything, call the procedure/function
GRANT INSERT, DELETE ON punjab_fire_aqi.aqi_reading TO 'fire_app'@'localhost';  -- demo readings
GRANT INSERT, DELETE ON punjab_fire_aqi.alert_log   TO 'fire_app'@'localhost';  -- demo alerts
SHOW GRANTS FOR 'fire_app'@'localhost';

-- TEST (open a NEW Workbench connection as fire_app, then run):
--   SELECT COUNT(*) FROM station;          -- works
--   DELETE FROM state;                     -- Error 1142: DELETE command denied  
--   DROP TABLE station;                    -- Error 1142: DROP command denied
-- To run the web app with this user, in the VS Code terminal:   MYSQL_USER=fire_app python3 app.py

-- ---------------------------------------------------------------------
-- PART D. BACKUP AND RESTORE (run in the Mac TERMINAL, not in Workbench).
-- If 'mysqldump: command not found', use the full path, usually /usr/local/mysql/bin/mysqldump
--
--   mysqldump -u root -p --routines --triggers punjab_fire_aqi > punjab_fire_aqi_backup.sql
--
-- Restore into a NEW database to prove the backup works:
--   mysql -u root -p -e "CREATE DATABASE punjab_fire_aqi_restore"
--   mysql -u root -p punjab_fire_aqi_restore < punjab_fire_aqi_backup.sql
-- Then in Workbench:   SELECT COUNT(*) FROM punjab_fire_aqi_restore.aqi_reading;     -- expect 3,401,421
-- ---------------------------------------------------------------------
