"""
process_aqi.py  --  clean the raw CPCB hourly AQI file and make load-ready CSVs.

PUT THESE 3 FILES IN THE SAME FOLDER:
    process_aqi.py
    cpcb-aqi.csv
    stations_master.csv

Then open this file in VS Code and press the Run (play) button.

It creates a new folder called  clean  next to these files, containing:
    dim_station.csv       one row per station (80), with CPCB code + latitude/longitude
    aqi_hourly.csv        one row per station per hour: cpcb_code, ts_ist, aqi
    rejects_stations.csv  rows dropped because the station is not in CPCB's list
    rejects_invalid_aqi.csv  hourly values dropped because AQI was outside 0-500
    quality_report.txt    the numbers for your report's data-cleaning section
"""
import re
import sys
from pathlib import Path

import pandas as pd

# ---------------------------------------------------------------- settings
HERE = Path(__file__).resolve().parent          # the folder this script is in
RAW_FILE = HERE / "cpcb-aqi.csv"                # raw AQI file
MASTER_FILE = HERE / "stations_master.csv"      # official station list with lat/long
OUT = HERE / "clean"                            # output folder (created automatically)
STATES = ["Punjab", "Haryana", "Delhi", "Chandigarh"]
AQI_MIN, AQI_MAX = 0, 500                       # CPCB AQI scale

# ------------------------------------------------------- check files exist
for f in (RAW_FILE, MASTER_FILE):
    if not f.exists():
        sys.exit(f"\nERROR: cannot find  {f.name}  in  {HERE}\n"
                 f"Put process_aqi.py, cpcb-aqi.csv and stations_master.csv in the SAME folder.")

OUT.mkdir(exist_ok=True)
log = []


def norm(text):
    """Make names comparable: 'Alipur, Delhi' + 'DPCC' -> 'alipur delhi dpcc'."""
    return re.sub(r"[^a-z0-9]+", " ", str(text).lower()).strip()


# ------------------------------------------- STEP 1: load the raw file
print("Reading the raw file (about 1 minute)...")
raw = pd.read_csv(RAW_FILE, parse_dates=["Date"])
log.append(f"Raw file: {RAW_FILE.name} | station-days (rows) = {len(raw):,} | "
           f"dates {raw.Date.min().date()} to {raw.Date.max().date()}")
log.append(f"Distinct 'Station ID' values in raw file: {raw['Station ID'].nunique()}")

# ------------------- STEP 2: evidence that Station ID is not a reliable key
names_per_id = raw.groupby("Station ID")["Station Name"].nunique()
shared = names_per_id[names_per_id > 1]
log.append(f"Station IDs shared by MORE than one station name: {len(shared)} "
           f"(worst: {shared.idxmax()} covers {shared.max()} different stations)")

# -------- STEP 3: keep our 4 states, then match each station to CPCB's list
raw = raw[raw.State.isin(STATES)].copy()
master = pd.read_csv(MASTER_FILE)
master["key"] = (master.station_name + " " + master.agency).map(norm)
raw["key"] = raw["Station Name"].map(norm)

matched = raw.merge(master[["key", "cpcb_code"]], on="key", how="left")
not_official = matched[matched.cpcb_code.isna()]
log.append(f"Station-days in the 4 states (by the file's State label): {len(raw):,}")
log.append(f"Dropped {len(not_official):,} station-days from "
           f"{not_official['Station Name'].nunique()} stations that are NOT on CPCB's "
           f"official list for these states (wrongly labelled state).")
not_official[["State", "Station ID", "Station Name", "Date"]] \
    .assign(reason="not on CPCB station list for the 4 target states") \
    .to_csv(OUT / "rejects_stations.csv", index=False)

matched = matched[matched.cpcb_code.notna()].copy()
matched["cpcb_code"] = matched.cpcb_code.astype(int)
log.append(f"Stations kept: {matched.cpcb_code.nunique()}")

# ---- STEP 4: unpivot 24 hour-columns into one row per station per hour (1NF)
hour_cols = [c for c in matched.columns if re.fullmatch(r"\d\d:00:00", c)]
long = matched.melt(id_vars=["cpcb_code", "Date"], value_vars=hour_cols,
                    var_name="hour", value_name="aqi")
total_cells = len(long)

# ------------------------------- STEP 5: drop empty hours (no invented values)
long = long.dropna(subset=["aqi"])
empty = total_cells - len(long)
log.append(f"Hourly cells: {total_cells:,} | empty (sensor off / not reported): "
           f"{empty:,} ({100 * empty / total_cells:.1f}%) | kept: {len(long):,}")

# --------------------------------- STEP 6: remove impossible AQI values
bad = long[(long.aqi < AQI_MIN) | (long.aqi > AQI_MAX)]
log.append(f"Impossible AQI (outside {AQI_MIN}-{AQI_MAX}) removed: {len(bad):,} "
           f"(largest value seen: {long.aqi.max():.0f})")
bad.assign(reason=f"AQI outside {AQI_MIN}-{AQI_MAX}").to_csv(OUT / "rejects_invalid_aqi.csv", index=False)
long = long[(long.aqi >= AQI_MIN) & (long.aqi <= AQI_MAX)]

# ---------- STEP 7: build one timestamp column (Indian Standard Time, as CPCB publishes)
long["ts_ist"] = pd.to_datetime(long.Date.dt.strftime("%Y-%m-%d") + " " + long.hour)
long["aqi"] = long.aqi.round().astype(int)
long = long[["cpcb_code", "ts_ist", "aqi"]].sort_values(["cpcb_code", "ts_ist"])

# --------------------------------------------- STEP 8: remove duplicates
dups = long.duplicated(["cpcb_code", "ts_ist"]).sum()
log.append(f"Duplicate (station, hour) rows found: {dups}")
long = long.drop_duplicates(["cpcb_code", "ts_ist"])

# -------------------------------------------------------- STEP 9: save
long.to_csv(OUT / "aqi_hourly.csv", index=False)
log.append(f"FINAL aqi_hourly rows: {len(long):,} | {long.ts_ist.min()} to {long.ts_ist.max()}")

dim = master[master.cpcb_code.isin(long.cpcb_code.unique())].drop(columns="key")
dim.to_csv(OUT / "dim_station.csv", index=False)
log.append(f"dim_station rows: {len(dim)} | by state: {dim.state.value_counts().to_dict()}")

report = "\n".join(log)
(OUT / "quality_report.txt").write_text(report)
print("\n" + report)
print(f"\nDONE. Output files are in: {OUT}")
