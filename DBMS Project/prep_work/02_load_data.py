"""
02_load_data.py  --  Step 3: fill the MySQL tables with the prepared data.

BEFORE RUNNING
  1. MySQL must be running and you must have run 01_create_tables.sql in Workbench.
  2. Put this file in the SAME folder that contains:
         load_ready/        (the folder made by prepare_data.py)
         aqi_hourly.csv     (made earlier by process_aqi.py)
  3. Press Run in VS Code. It asks for your MySQL root password (typing is invisible - just type and press Enter).

It is safe to run again: it empties the tables first.
Takes about 2-6 minutes (3.4 million AQI rows).
"""
import csv
import getpass
import subprocess
import sys
import time
from pathlib import Path

# ---- make sure the MySQL connector library is installed (installs it automatically if not) ----
try:
    import mysql.connector
except ImportError:
    print("Installing mysql-connector-python (one time)...")
    cmd = [sys.executable, "-m", "pip", "install", "mysql-connector-python"]
    if subprocess.call(cmd) != 0:
        subprocess.call(cmd + ["--break-system-packages"])
    import mysql.connector

HERE = Path(__file__).resolve().parent
LOAD = HERE / "load_ready"
DB = "punjab_fire_aqi"
HOST, PORT, USER = "127.0.0.1", 3306, "root"
BATCH = 10_000

# table -> (csv file, columns in the TABLE, in the same order as the CSV columns)
JOBS = [
    ("state",          LOAD / "state.csv",          ["state_id", "state_name"]),
    ("district",       LOAD / "district.csv",       ["district_id", "district_name", "state_id", "census_code"]),
    ("agency",         LOAD / "agency.csv",         ["agency_id", "agency_name"]),
    ("aqi_category",   LOAD / "aqi_category.csv",   ["category_id", "category_name", "min_aqi", "max_aqi"]),
    ("station",        LOAD / "station.csv",        ["station_id", "station_name", "city", "agency_id",
                                                     "latitude", "longitude", "district_id"]),
    ("fire_detection", LOAD / "fire_detection.csv", ["fire_id", "acq_ts_ist", "latitude", "longitude", "brightness",
                                                     "frp", "confidence", "day_night", "district_id"]),
    # the AQI file calls its first column cpcb_code; in the table it is station_id
    ("aqi_reading",    HERE / "aqi_hourly.csv",     ["station_id", "ts_ist", "aqi"]),
]
EXPECTED = {"state": 9, "district": 86, "agency": 8, "aqi_category": 6, "station": 80,
            "fire_detection": 384257, "aqi_reading": 3401421}

# ---------------------------------------------------------------- check files
for _, path, _ in JOBS:
    if not path.exists():
        sys.exit(f"\nERROR: cannot find {path}\nPut 02_load_data.py next to the load_ready folder and aqi_hourly.csv.")

# ---------------------------------------------------------------- connect
password = getpass.getpass(f"MySQL password for user '{USER}': ")
try:
    conn = mysql.connector.connect(host=HOST, port=PORT, user=USER, password=password, database=DB)
except mysql.connector.Error as e:
    sys.exit(f"\nCould not connect: {e}\n"
             "- 'Access denied'      -> wrong password\n"
             "- 'Can't connect'      -> MySQL is not running (System Settings > MySQL > Start)\n"
             "- 'Unknown database'   -> run 01_create_tables.sql in Workbench first")
cur = conn.cursor()
print(f"Connected to MySQL {conn.get_server_info()}, database {DB}")

# ---------------------------------------------------------------- empty the tables
cur.execute("SET FOREIGN_KEY_CHECKS = 0")
for table in ["station_fire_exposure", "alert_log", "alert_rule", "aqi_reading", "fire_detection",
              "station", "agency", "district", "state", "aqi_category"]:
    cur.execute(f"TRUNCATE TABLE {table}")
conn.commit()

# ---------------------------------------------------------------- load
# Foreign-key and unique checks are switched off ONLY while bulk loading (much faster).
# We prove the data is consistent afterwards with the checks below.
cur.execute("SET unique_checks = 0")
t_all = time.time()
for table, path, cols in JOBS:
    sql = f"INSERT INTO {table} ({', '.join(cols)}) VALUES ({', '.join(['%s'] * len(cols))})"
    t0, n, batch = time.time(), 0, []
    with open(path, newline="", encoding="utf-8") as f:
        reader = csv.reader(f)
        header = next(reader)
        if len(header) != len(cols):
            sys.exit(f"ERROR: {path.name} has {len(header)} columns but table {table} expects {len(cols)}")
        for row in reader:
            batch.append([None if v == "" else v for v in row])
            if len(batch) == BATCH:
                cur.executemany(sql, batch); n += len(batch); batch = []
                if n % 200_000 == 0:
                    conn.commit(); print(f"   {table}: {n:,} rows...")
        if batch:
            cur.executemany(sql, batch); n += len(batch)
    conn.commit()
    print(f"{table:<16} loaded {n:>9,} rows   ({time.time() - t0:.1f}s)")

# default alert rules (these are application settings, created by us - not from a dataset)
cur.executemany("INSERT INTO alert_rule (rule_name, min_aqi) VALUES (%s, %s)",
                [("Poor or worse", 201), ("Very Poor or worse", 301), ("Severe", 401)])
conn.commit()
cur.execute("SET unique_checks = 1")
cur.execute("SET FOREIGN_KEY_CHECKS = 1")

# ---------------------------------------------------------------- verify
print("\n=== CHECK 1: row counts ===")
ok = True
for table, want in EXPECTED.items():
    cur.execute(f"SELECT COUNT(*) FROM {table}")
    got = cur.fetchone()[0]
    flag = "OK " if got == want else "BAD"
    ok &= got == want
    print(f"  {flag} {table:<16} expected {want:>9,}  found {got:>9,}")

print("\n=== CHECK 2: orphan rows (rows pointing to something that does not exist) - all must be 0 ===")
orphans = {
    "district -> state":        "SELECT COUNT(*) FROM district d LEFT JOIN state s ON s.state_id=d.state_id WHERE s.state_id IS NULL",
    "station -> district":      "SELECT COUNT(*) FROM station t LEFT JOIN district d ON d.district_id=t.district_id WHERE d.district_id IS NULL",
    "station -> agency":        "SELECT COUNT(*) FROM station t LEFT JOIN agency a ON a.agency_id=t.agency_id WHERE a.agency_id IS NULL",
    "fire -> district":         "SELECT COUNT(*) FROM fire_detection f LEFT JOIN district d ON d.district_id=f.district_id WHERE d.district_id IS NULL",
    "aqi_reading -> station":   "SELECT COUNT(*) FROM aqi_reading r LEFT JOIN station s ON s.station_id=r.station_id WHERE s.station_id IS NULL",
}
for name, q in orphans.items():
    cur.execute(q)
    got = cur.fetchone()[0]
    ok &= got == 0
    print(f"  {'OK ' if got == 0 else 'BAD'} {name:<26} orphans = {got}")

print("\n=== FIRST REAL QUERY: top 5 Punjab districts by fire detections in 2021 ===")
cur.execute("""
    SELECT d.district_name, COUNT(*) AS fires
    FROM fire_detection f
    JOIN district d ON d.district_id = f.district_id
    JOIN state    s ON s.state_id    = d.state_id
    WHERE s.state_name = 'Punjab' AND YEAR(f.acq_ts_ist) = 2021
    GROUP BY d.district_name
    ORDER BY fires DESC
    LIMIT 5""")
for name, fires in cur.fetchall():
    print(f"   {name:<28} {fires:>7,}")

print(f"\n{'ALL CHECKS PASSED' if ok else 'SOME CHECKS FAILED - send me this output'}  (total time {time.time() - t_all:.0f}s)")
conn.close()
