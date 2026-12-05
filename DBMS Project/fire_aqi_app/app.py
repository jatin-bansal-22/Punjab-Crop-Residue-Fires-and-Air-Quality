"""
Punjab Crop-Fire & Air-Quality Intelligence System  --  web app (Flask + MySQL)

The app is deliberately thin: every number, table and chart on every page comes from an SQL query
that is shown at the bottom of that page ("SQL used"). The database does the work; Python only
passes parameters and draws the results.

RUN:   open this folder in VS Code -> open app.py -> press Run -> type your MySQL password
       -> open  http://127.0.0.1:5000  in your browser.
"""
import datetime
import decimal
import getpass
import os
import subprocess
import sys
from functools import wraps

# ---- install the two libraries automatically if missing (one time) ----
try:
    import flask
    import mysql.connector
except ImportError:
    print("Installing Flask and mysql-connector-python (one time)...")
    cmd = [sys.executable, "-m", "pip", "install", "flask", "mysql-connector-python"]
    if subprocess.call(cmd) != 0:
        subprocess.call(cmd + ["--break-system-packages"])
    import flask
    import mysql.connector

from flask import Flask, jsonify, redirect, render_template, request, url_for

app = Flask(__name__)

DB = dict(host="127.0.0.1", port=3306, user=os.environ.get("MYSQL_USER", "root"), database="punjab_fire_aqi")
PASSWORD = None          # asked for when the app starts (or set MYSQL_PASSWORD in the environment)
_cache = {}              # results of slow, never-changing queries are remembered here

YEARS = [2018, 2019, 2020, 2021, 2022, 2023]
RADII = [25, 50, 100, 150, 200]


# ================================================================== database helpers
def connect():
    return mysql.connector.connect(password=PASSWORD, **DB)

def clean(v):
    """MySQL returns Decimal/date objects; turn them into plain numbers/text for HTML and JSON."""
    if isinstance(v, decimal.Decimal):
        return int(v) if v == v.to_integral_value() else float(v)
    if isinstance(v, datetime.datetime):
        return v.strftime("%Y-%m-%d %H:%M:%S")
    if isinstance(v, datetime.date):
        return v.isoformat()
    return v


def query(sql, params=None):
    """Run a SELECT and return a list of dicts."""
    conn = connect()
    try:
        cur = conn.cursor(dictionary=True)
        cur.execute(sql, params or {})
        return [{k: clean(v) for k, v in row.items()} for row in cur.fetchall()]
    finally:
        conn.close()


def cached(key, sql, params=None):
    if key not in _cache:
        _cache[key] = query(sql, params)
    return _cache[key]


def safe(fn):
    """Show a friendly message instead of a crash if the database is unreachable or something is missing."""
    @wraps(fn)
    def wrapper(*a, **kw):
        try:
            return fn(*a, **kw)
        except Exception as e:                                   # noqa
            return render_template("error.html", error=str(e)), 500
    return wrapper


# ================================================================== the SQL used by the pages
SEASON = "MONTH(r.ts_ist) * 100 + DAY(r.ts_ist) BETWEEN 915 AND 1130"

SQL_YEARLY = f"""
SELECT fy.yr, fy.fires AS punjab_fires, ay.punjab_aqi, ay.haryana_aqi, ay.delhi_aqi,
       ay.punjab_stations, ay.haryana_stations, ay.delhi_stations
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
      WHERE {SEASON}
      GROUP BY YEAR(r.ts_ist)) ay ON ay.yr = fy.yr
WHERE fy.yr BETWEEN 2018 AND 2023
ORDER BY fy.yr"""

SQL_DISTRICTS = """
SELECT v.district_name,
       SUM(v.fires)     AS fires,
       SUM(v.total_frp) AS total_frp,
       (SELECT COUNT(*) FROM station t WHERE t.district_id = v.district_id) AS stations
FROM v_district_year_fires v                       -- a VIEW (saved query) created in 04_objects.sql
WHERE v.state_name = %(state)s AND v.yr BETWEEN %(y1)s AND %(y2)s
GROUP BY v.district_id, v.district_name
ORDER BY fires DESC"""

SQL_DAILY_FIRES = """
SELECT DATE(f.acq_ts_ist) AS d, COUNT(*) AS fires
FROM fire_detection f
JOIN district di ON di.district_id = f.district_id
JOIN state    s  ON s.state_id     = di.state_id
WHERE s.state_name = %(state)s AND f.acq_ts_ist >= %(t1)s AND f.acq_ts_ist < %(t2)s
GROUP BY DATE(f.acq_ts_ist)
ORDER BY d"""

# --- station page: fires within a radius of a station (bounding box first, then exact Haversine distance)
STATION_CTE = """
WITH s AS (
    SELECT station_id, latitude AS lat, longitude AS lon FROM station WHERE station_id = %(sid)s
),
near AS (
    SELECT DATE(f.acq_ts_ist) AS d, COUNT(*) AS fires
    FROM s
    JOIN fire_detection f
      ON f.latitude  BETWEEN s.lat - %(radius)s / 111.0 AND s.lat + %(radius)s / 111.0
     AND f.longitude BETWEEN s.lon - %(radius)s / (111.0 * COS(RADIANS(s.lat)))
                         AND s.lon + %(radius)s / (111.0 * COS(RADIANS(s.lat)))
    WHERE f.acq_ts_ist >= %(t1)s AND f.acq_ts_ist < %(t2)s
      AND 6371 * 2 * ASIN(SQRT(POW(SIN(RADIANS(f.latitude  - s.lat) / 2), 2)
                         + COS(RADIANS(s.lat)) * COS(RADIANS(f.latitude))
                         * POW(SIN(RADIANS(f.longitude - s.lon) / 2), 2))) <= %(radius)s
    GROUP BY DATE(f.acq_ts_ist)
),
aq AS (
    SELECT DATE(r.ts_ist) AS d, ROUND(AVG(r.aqi)) AS avg_aqi, MAX(r.aqi) AS max_aqi
    FROM aqi_reading r
    WHERE r.station_id = %(sid)s AND r.ts_ist >= %(t1)s AND r.ts_ist < %(t2)s
    GROUP BY DATE(r.ts_ist)
)"""

SQL_STATION_SERIES = STATION_CTE + """
SELECT aq.d, COALESCE(near.fires, 0) AS fires, aq.avg_aqi, aq.max_aqi
FROM aq
LEFT JOIN near ON near.d = aq.d
ORDER BY aq.d"""

SQL_STATION_CORR = STATION_CTE + """
SELECT COUNT(*) AS n_days,
       (COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
       / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
        * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))) AS r
FROM (SELECT COALESCE(near.fires, 0) AS x, aq.avg_aqi AS y
      FROM aq LEFT JOIN near ON near.d = aq.d) p"""

SQL_MAP = """
SELECT f.latitude AS lat, f.longitude AS lon, f.frp
FROM station s
JOIN fire_detection f
  ON f.latitude  BETWEEN s.latitude  - %(radius)s / 111.0 AND s.latitude  + %(radius)s / 111.0
 AND f.longitude BETWEEN s.longitude - %(radius)s / (111.0 * COS(RADIANS(s.latitude)))
                     AND s.longitude + %(radius)s / (111.0 * COS(RADIANS(s.latitude)))
WHERE s.station_id = %(sid)s
  AND f.acq_ts_ist >= %(d1)s AND f.acq_ts_ist < %(d2)s
  AND 6371 * 2 * ASIN(SQRT(POW(SIN(RADIANS(f.latitude  - s.latitude) / 2), 2)
                     + COS(RADIANS(s.latitude)) * COS(RADIANS(f.latitude))
                     * POW(SIN(RADIANS(f.longitude - s.longitude) / 2), 2))) <= %(radius)s
LIMIT 3000"""

SQL_STATION_INFO = """
SELECT t.station_id, t.station_name, a.agency_name, t.latitude, t.longitude, d.district_name, s.state_name
FROM station t
JOIN agency   a ON a.agency_id   = t.agency_id
JOIN district d ON d.district_id = t.district_id
JOIN state    s ON s.state_id    = d.state_id
ORDER BY s.state_name, t.station_name"""

SQL_EXPOSURE_SUMMARY = """
SELECT COUNT(*) AS rows_in_summary, COALESCE(SUM(fire_count), 0) AS fires_total
FROM station_fire_exposure
WHERE station_id = %(sid)s AND radius_km = %(radius)s AND obs_date BETWEEN %(d1)s AND %(d2)s"""

SQL_CORRELATION = """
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
    FROM aqi_daily b
    CROSS JOIN lags l
    LEFT JOIN fires_daily f ON f.d = b.d
    JOIN aqi_daily a        ON a.state_name = b.state_name AND TO_DAYS(a.d) = TO_DAYS(b.d) + l.k
    WHERE b.d >= '2018-09-15' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
)
SELECT state_name, k AS days_after_fires, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired
GROUP BY state_name, k
ORDER BY state_name, k"""

SQL_GAP_A = """
SELECT d.district_name,
       COUNT(*) AS fires,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_punjab_fires,
       (SELECT COUNT(*) FROM station t WHERE t.district_id = d.district_id) AS stations_in_district
FROM fire_detection f
JOIN district d ON d.district_id = f.district_id
JOIN state    s ON s.state_id    = d.state_id
WHERE s.state_name = 'Punjab'
GROUP BY d.district_id, d.district_name
ORDER BY fires DESC"""

SQL_GAP_B = """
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
  AND NOT EXISTS (SELECT 1 FROM station t WHERE t.district_id = d.district_id)"""

SQL_GAP_C = """
SELECT s.state_name,
       (SELECT COUNT(*) FROM fire_detection f JOIN district d ON d.district_id = f.district_id
        WHERE d.state_id = s.state_id) AS fires,
       (SELECT COUNT(*) FROM station t JOIN district d ON d.district_id = t.district_id
        WHERE d.state_id = s.state_id) AS stations
FROM state s
ORDER BY fires DESC"""


# ---- robustness checks and distance-based monitoring gap (the same SQL as 07_robustness.sql, Q13-Q16) ----
SQL_ROB_SEASON = """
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
    WHERE b.d >= '2018-09-15' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
)
SELECT yr AS season, k AS days_after_fires, COUNT(*) AS n_days,
       ROUND((COUNT(*) * SUM(x * y) - SUM(x) * SUM(y))
           / (SQRT(COUNT(*) * SUM(x * x) - SUM(x) * SUM(x))
            * SQRT(COUNT(*) * SUM(y * y) - SUM(y) * SUM(y))), 3) AS correlation_r
FROM paired
GROUP BY yr, k
ORDER BY yr, k"""

SQL_ROB_DIWALI = """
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
    WHERE b.d >= '2018-09-15' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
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
ORDER BY scenario, days_after_fires"""

SQL_ROB_CHANGES = """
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
    WHERE b.d >= '2018-09-15' AND MONTH(b.d) * 100 + DAY(b.d) BETWEEN 915 AND 1130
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
FROM changes WHERE dx IS NOT NULL AND dy_next_day IS NOT NULL"""

SQL_GAP_D = """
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
ORDER BY 1"""

SQL_ALERTS = """
SELECT a.alert_id, ru.rule_name, t.station_name, a.ts_ist, a.aqi,
       fn_aqi_category(a.aqi) AS category                    -- a stored FUNCTION from 04_objects.sql
FROM alert_log a
JOIN alert_rule ru ON ru.rule_id   = a.rule_id
JOIN station    t  ON t.station_id = a.station_id
ORDER BY a.alert_id DESC
LIMIT 20"""

SQL_RULES = "SELECT rule_name, min_aqi, is_active FROM alert_rule ORDER BY min_aqi"
TABLES = ["state", "district", "agency", "station", "aqi_category", "aqi_reading",
          "fire_detection", "alert_rule", "alert_log", "station_fire_exposure"]


# ================================================================== pages
@app.route("/")
@safe
def overview():
    counts = []
    for t in TABLES:
        n = query(f"SELECT COUNT(*) AS n FROM {t}")[0]["n"]
        counts.append({"table": t, "rows": n})
    yearly = cached("yearly", SQL_YEARLY)
    gap = cached("gapB", SQL_GAP_B)[0]
    corr = cached("corr", SQL_CORRELATION)
    r_pb = next((c["correlation_r"] for c in corr if c["state_name"] == "Punjab" and c["days_after_fires"] == 0), None)
    return render_template("overview.html", counts=counts, yearly=yearly, gap=gap, r_pb=r_pb, sql=SQL_YEARLY)


@app.route("/fires")
@safe
def fires():
    states = [r["state_name"] for r in cached("states", "SELECT state_name FROM state ORDER BY state_name")]
    state = request.args.get("state", "Punjab")
    year = request.args.get("year", "2021")
    if year == "all":
        y1, y2, t1, t2 = 2018, 2023, "2018-01-01", "2024-01-01"
    else:
        y = int(year); y1 = y2 = y; t1, t2 = f"{y}-01-01", f"{y + 1}-01-01"
    districts = query(SQL_DISTRICTS, {"state": state, "y1": y1, "y2": y2})
    daily = query(SQL_DAILY_FIRES, {"state": state, "t1": t1, "t2": t2})
    return render_template("fires.html", states=states, state=state, years=YEARS, year=year,
                           districts=districts, daily=daily, sql1=SQL_DISTRICTS, sql2=SQL_DAILY_FIRES)


@app.route("/station")
@safe
def station():
    stations = cached("stations", SQL_STATION_INFO)
    sid = int(request.args.get("station_id", 1437))
    year = int(request.args.get("year", 2021))
    radius = int(request.args.get("radius", 100))
    info = next((s for s in stations if s["station_id"] == sid), stations[0])
    p = {"sid": sid, "radius": radius, "t1": f"{year}-09-15", "t2": f"{year}-12-01"}
    series = query(SQL_STATION_SERIES, p)
    corr = query(SQL_STATION_CORR, p)[0]
    peak = max(series, key=lambda r: r["fires"]) if series else None
    summ = query(SQL_EXPOSURE_SUMMARY, {"sid": sid, "radius": radius, "d1": f"{year}-09-15", "d2": f"{year}-11-30"})[0]
    return render_template("station.html", stations=stations, info=info, sid=sid, year=year, years=YEARS,
                           radius=radius, radii=RADII, series=series, corr=corr, peak=peak, summ=summ,
                           msg=request.args.get("msg"), sql1=SQL_STATION_SERIES, sql2=SQL_STATION_CORR,
                           sql3=SQL_MAP)


@app.route("/api/map")
@safe
def api_map():
    sid = int(request.args["station_id"]); radius = int(request.args["radius"])
    day = datetime.date.fromisoformat(request.args["date"])
    rows = query(SQL_MAP, {"sid": sid, "radius": radius, "d1": day.isoformat(),
                           "d2": (day + datetime.timedelta(days=1)).isoformat()})
    return jsonify(rows)


@app.route("/station/refresh", methods=["POST"])
def station_refresh():
    """Calls the stored PROCEDURE from 04_objects.sql (it runs as one transaction)."""
    sid = request.form["station_id"]; year = int(request.form["year"]); radius = int(request.form["radius"])
    try:
        conn = connect()
        cur = conn.cursor()
        cur.callproc("sp_refresh_exposure", (radius, f"{year}-09-15", f"{year}-11-30"))
        for _ in cur.stored_results():
            pass
        conn.commit(); conn.close()
        msg = f"Procedure sp_refresh_exposure ran for {year}, radius {radius} km (all stations)."
    except Exception as e:                                        # noqa
        msg = f"Could not run the procedure: {e}"
    return redirect(url_for("station", station_id=sid, year=year, radius=radius, msg=msg))


@app.route("/correlation")
@safe
def correlation():
    rows = cached("corr", SQL_CORRELATION)
    states = sorted({r["state_name"] for r in rows})
    series = {s: [r["correlation_r"] for r in rows if r["state_name"] == s] for s in states}
    n_days = {s: next(r["n_days"] for r in rows if r["state_name"] == s) for s in states}
    seasons = cached("rob_season", SQL_ROB_SEASON)
    diwali = cached("rob_diwali", SQL_ROB_DIWALI)
    changes = cached("rob_changes", SQL_ROB_CHANGES)
    return render_template("correlation.html", rows=rows, series=series, n_days=n_days, sql=SQL_CORRELATION,
                           seasons=seasons, diwali=diwali, changes=changes,
                           sql_s=SQL_ROB_SEASON, sql_d=SQL_ROB_DIWALI, sql_c=SQL_ROB_CHANGES)


@app.route("/gap")
@safe
def gap():
    a = cached("gapA", SQL_GAP_A); b = cached("gapB", SQL_GAP_B)[0]; c = cached("gapC", SQL_GAP_C)
    d = cached("gapD", SQL_GAP_D)
    return render_template("gap.html", a=a, gapb=b, c=c, d=d, sqla=SQL_GAP_A, sqlb=SQL_GAP_B, sqlc=SQL_GAP_C, sqld=SQL_GAP_D)


@app.route("/alerts", methods=["GET", "POST"])
@safe
def alerts():
    stations = cached("stations", SQL_STATION_INFO)
    result = None
    if request.method == "POST":
        result = {"ok": False, "text": ""}
        try:
            sid = int(request.form["station_id"]); aqi = int(request.form["aqi"])
            ts = datetime.datetime.fromisoformat(request.form["ts"]).strftime("%Y-%m-%d %H:%M:%S")
            mode = request.form.get("mode", "commit")
            if not 0 <= aqi <= 500:
                raise ValueError("AQI must be between 0 and 500.")
            if ts < "2024-01-01":
                raise ValueError("Demo readings must be dated 2024 or later, so they never mix with the 2017-2023 data.")
            conn = connect(); cur = conn.cursor()
            try:
                conn.start_transaction()
                cur.execute("INSERT INTO aqi_reading (station_id, ts_ist, aqi) VALUES (%s, %s, %s)", (sid, ts, aqi))
                cur.execute("SELECT COUNT(*) FROM alert_log")
                inside = cur.fetchone()[0]
                if mode == "rollback":
                    conn.rollback()
                else:
                    conn.commit()
                cur.execute("SELECT COUNT(*) FROM alert_log")
                after = cur.fetchone()[0]
            finally:
                conn.close()
            if mode == "rollback":
                result = {"ok": True, "text": f"Reading inserted, then ROLLED BACK. Alerts inside the transaction: {inside}. "
                                              f"Alerts after rollback: {after}. The reading and its alert vanished together."}
            else:
                result = {"ok": True, "text": f"Reading saved (COMMIT). Alerts in the table now: {after}. "
                                              f"The trigger decides by itself whether an alert is needed."}
        except Exception as e:                                    # noqa
            result = {"ok": False, "text": f"Not saved: {e}"}
    try:
        rows = query(SQL_ALERTS)
        err = None
    except Exception as e:                                        # noqa
        rows, err = [], f"{e}  (run 04_objects.sql first: it creates the function and the trigger)"
    rules = query(SQL_RULES)
    return render_template("alerts.html", stations=stations, rows=rows, rules=rules, result=result, err=err,
                           now=datetime.datetime.now().strftime("%Y-%m-%dT%H:%M"), sql=SQL_ALERTS)


@app.route("/alerts/clear", methods=["POST"])
@safe
def alerts_clear():
    conn = connect(); cur = conn.cursor()
    cur.execute("DELETE FROM alert_log WHERE alert_id > 0")
    cur.execute("DELETE FROM aqi_reading WHERE ts_ist >= '2024-01-01'")
    conn.commit(); conn.close()
    return redirect(url_for("alerts"))


if __name__ == "__main__":
    PASSWORD = os.environ.get("MYSQL_PASSWORD") or getpass.getpass(f"MySQL password for user '{DB['user']}': ")
    try:
        connect().close()
    except mysql.connector.Error as e:
        sys.exit(f"Could not connect to MySQL: {e}\n(Is MySQL running? Is the password right? Did you run the earlier steps?)")
    print("\nApp is running.  Open  http://127.0.0.1:5000  in your browser.   (Stop with Ctrl+C)\n")
    app.run(host="127.0.0.1", port=5000, debug=False, use_reloader=False)
