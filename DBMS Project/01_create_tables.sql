-- =====================================================================
-- 01_create_tables.sql  
-- Project: Punjab crop-residue fires and air quality
-- How to run: open in MySQL Workbench -> press the lightning bolt (runs everything).
-- WARNING: drops and recreates all tables and data.(not the database).
-- =====================================================================
CREATE DATABASE IF NOT EXISTS punjab_fire_aqi CHARACTER SET utf8mb4;
USE punjab_fire_aqi;

-- Drop in reverse order of dependency (child tables first)
DROP TABLE IF EXISTS station_fire_exposure;
DROP TABLE IF EXISTS alert_log;
DROP TABLE IF EXISTS alert_rule;
DROP TABLE IF EXISTS aqi_reading;
DROP TABLE IF EXISTS fire_detection;
DROP TABLE IF EXISTS station;
DROP TABLE IF EXISTS agency;
DROP TABLE IF EXISTS district;
DROP TABLE IF EXISTS state;
DROP TABLE IF EXISTS aqi_category;

-- ---------- LOOKUP / REFERENCE TABLES ----------

-- A state or union territory.
CREATE TABLE state (
    state_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
    state_name  VARCHAR(40)      NOT NULL,
    PRIMARY KEY (state_id),
    UNIQUE KEY uq_state_name (state_name)
) ENGINE=InnoDB;

-- A district (2011 Census boundaries). Each district belongs to exactly one state.
CREATE TABLE district (
    district_id    SMALLINT UNSIGNED NOT NULL AUTO_INCREMENT,
    district_name  VARCHAR(60)       NOT NULL,
    state_id       TINYINT UNSIGNED  NOT NULL,
    census_code    INT UNSIGNED      NULL,
    PRIMARY KEY (district_id),
    UNIQUE KEY uq_district_in_state (state_id, district_name),
    CONSTRAINT fk_district_state FOREIGN KEY (state_id) REFERENCES state (state_id)
) ENGINE=InnoDB;

-- The body that runs a monitoring station (PPCB, DPCC, CPCB, ...).
CREATE TABLE agency (
    agency_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
    agency_name  VARCHAR(40)      NOT NULL,
    PRIMARY KEY (agency_id),
    UNIQUE KEY uq_agency_name (agency_name)
) ENGINE=InnoDB;

-- The six official CPCB AQI bands. The band of a reading is NOT stored in the
-- reading; it is worked out from the AQI value (so nothing is stored twice).
CREATE TABLE aqi_category (
    category_id    TINYINT UNSIGNED  NOT NULL,
    category_name  VARCHAR(20)       NOT NULL,
    min_aqi        SMALLINT UNSIGNED NOT NULL,
    max_aqi        SMALLINT UNSIGNED NOT NULL,
    PRIMARY KEY (category_id),
    UNIQUE KEY uq_category_name (category_name),
    CONSTRAINT chk_category_range CHECK (min_aqi <= max_aqi)
) ENGINE=InnoDB;

-- ---------- MAIN ENTITY TABLES ----------

-- An air-quality monitoring station. station_id is CPCB's own station number.
CREATE TABLE station (
    station_id    SMALLINT UNSIGNED NOT NULL,
    station_name  VARCHAR(100)      NOT NULL,
    city          VARCHAR(40)       NOT NULL,
    agency_id     TINYINT UNSIGNED  NOT NULL,
    latitude      DECIMAL(8,5)      NOT NULL,
    longitude     DECIMAL(8,5)      NOT NULL,
    district_id   SMALLINT UNSIGNED NOT NULL,
    PRIMARY KEY (station_id),
    CONSTRAINT fk_station_agency   FOREIGN KEY (agency_id)   REFERENCES agency   (agency_id),
    CONSTRAINT fk_station_district FOREIGN KEY (district_id) REFERENCES district (district_id),
    CONSTRAINT chk_station_lat CHECK (latitude  BETWEEN 6 AND 38),
    CONSTRAINT chk_station_lon CHECK (longitude BETWEEN 68 AND 98)
) ENGINE=InnoDB;

-- One fire spotted by the NASA satellite (VIIRS S-NPP). Time is Indian Standard Time.
CREATE TABLE fire_detection (
    fire_id      INT UNSIGNED      NOT NULL AUTO_INCREMENT,
    acq_ts_ist   DATETIME          NOT NULL,
    latitude     DECIMAL(8,5)      NOT NULL,
    longitude    DECIMAL(8,5)      NOT NULL,
    brightness   DECIMAL(6,2)      NOT NULL,
    frp          DECIMAL(7,2)      NOT NULL,      -- fire radiative power (MW): how intense the fire is
    confidence   CHAR(1)           NOT NULL,      -- l = low, n = nominal, h = high
    day_night    CHAR(1)           NOT NULL,      -- D = day pass, N = night pass
    district_id  SMALLINT UNSIGNED NOT NULL,
    PRIMARY KEY (fire_id),
    CONSTRAINT fk_fire_district FOREIGN KEY (district_id) REFERENCES district (district_id),
    CONSTRAINT chk_fire_conf  CHECK (confidence IN ('l','n','h')),
    CONSTRAINT chk_fire_dn    CHECK (day_night  IN ('D','N')),
    CONSTRAINT chk_fire_frp   CHECK (frp >= 0)
) ENGINE=InnoDB;

-- One hourly AQI reading. The key is (station, time): a station has only one reading per hour.
CREATE TABLE aqi_reading (
    station_id  SMALLINT UNSIGNED NOT NULL,
    ts_ist      DATETIME          NOT NULL,
    aqi         SMALLINT UNSIGNED NOT NULL,
    PRIMARY KEY (station_id, ts_ist),
    CONSTRAINT fk_reading_station FOREIGN KEY (station_id) REFERENCES station (station_id),
    CONSTRAINT chk_reading_aqi CHECK (aqi BETWEEN 0 AND 500)
) ENGINE=InnoDB;

-- ---------- APPLICATION TABLES (alerts + summary) ----------

-- A rule such as "alert when AQI is 301 or more".
CREATE TABLE alert_rule (
    rule_id    TINYINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    rule_name  VARCHAR(60)       NOT NULL,
    min_aqi    SMALLINT UNSIGNED NOT NULL,
    is_active  BOOLEAN           NOT NULL DEFAULT TRUE,
    PRIMARY KEY (rule_id),
    UNIQUE KEY uq_rule_name (rule_name)
) ENGINE=InnoDB;

-- Filled automatically by a trigger (added in a later step) when a new reading crosses a rule.
CREATE TABLE alert_log (
    alert_id     BIGINT UNSIGNED   NOT NULL AUTO_INCREMENT,
    rule_id      TINYINT UNSIGNED  NOT NULL,
    station_id   SMALLINT UNSIGNED NOT NULL,
    ts_ist       DATETIME          NOT NULL,
    aqi          SMALLINT UNSIGNED NOT NULL,
    created_at   TIMESTAMP         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (alert_id),
    CONSTRAINT fk_alert_rule    FOREIGN KEY (rule_id)    REFERENCES alert_rule (rule_id),
    CONSTRAINT fk_alert_station FOREIGN KEY (station_id) REFERENCES station    (station_id)
) ENGINE=InnoDB;

-- Pre-computed result: for each station, day and radius, how many fires were nearby.
-- MySQL has no materialized views, so a stored procedure (added later) refreshes this table.
CREATE TABLE station_fire_exposure (
    station_id  SMALLINT UNSIGNED NOT NULL,
    obs_date    DATE              NOT NULL,
    radius_km   SMALLINT UNSIGNED NOT NULL,
    fire_count  INT UNSIGNED      NOT NULL,
    total_frp   DECIMAL(12,2)     NOT NULL,
    PRIMARY KEY (station_id, obs_date, radius_km),
    CONSTRAINT fk_exposure_station FOREIGN KEY (station_id) REFERENCES station (station_id)
) ENGINE=InnoDB;

-- Check: you should see 10 tables.
SHOW TABLES;
