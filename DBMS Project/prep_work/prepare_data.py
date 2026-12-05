"""
prepare_data.py  --  Step 2 of data preparation.

Takes the NASA fire files + the district map + the cleaned AQI station list and creates
one CSV per database table, ready to load into MySQL.

PUT ALL THESE IN THE SAME FOLDER AS THIS SCRIPT:
    firms_2018.csv ... firms_2023.csv        (NASA fire files)
    2011_Dist.shp, 2011_Dist.shx, 2011_Dist.dbf, 2011_Dist.prj   (district map)
    dim_station.csv                          (made by process_aqi.py, from its 'clean' folder)
    aqi_hourly.csv                           (made by process_aqi.py; only used for a final check - optional)

Then press Run in VS Code.  A folder called  load_ready  is created with:
    state.csv  district.csv  agency.csv  station.csv  aqi_category.csv  fire_detection.csv
    rejects_fires.csv   fire_quality_report.txt
"""
import glob
import re
import struct
import sys
from pathlib import Path

import numpy as np
import pandas as pd

HERE = Path(__file__).resolve().parent
OUT = HERE / "load_ready"
OUT.mkdir(exist_ok=True)
FOUR_STATES = ["Punjab", "Haryana", "NCT of Delhi", "Chandigarh"]   # names as written in the district map
log = []


# ============================================================ tiny shapefile reader
# (so you do not have to install any map library)
def read_dbf(path):
    with open(path, "rb") as f:
        head = f.read(32)
        nrec = struct.unpack("<I", head[4:8])[0]
        hlen, rlen = struct.unpack("<HH", head[8:12])
        fields = []
        while True:
            d = f.read(32)
            if d[0] == 0x0D:
                break
            fields.append((d[:11].split(b"\x00")[0].decode("latin1"), d[16]))
        f.seek(hlen)
        rows = []
        for _ in range(nrec):
            rec = f.read(rlen)
            pos, row = 1, {}
            for name, ln in fields:
                row[name] = rec[pos:pos + ln].decode("latin1").strip()
                pos += ln
            rows.append(row)
    return rows


def read_shp(path):
    """one entry per district: (bounding box, list of polygon rings)"""
    out = []
    with open(path, "rb") as f:
        f.seek(100)
        while True:
            h = f.read(8)
            if len(h) < 8:
                break
            c = f.read(struct.unpack(">i", h[4:8])[0] * 2)
            if struct.unpack("<i", c[:4])[0] == 0:
                out.append((None, []))
                continue
            bbox = struct.unpack("<4d", c[4:36])
            nparts, npts = struct.unpack("<ii", c[36:44])
            parts = list(struct.unpack(f"<{nparts}i", c[44:44 + 4 * nparts])) + [npts]
            off = 44 + 4 * nparts
            pts = np.frombuffer(c[off:off + 16 * npts], dtype="<f8").reshape(-1, 2)
            out.append((bbox, [pts[parts[i]:parts[i + 1]] for i in range(nparts)]))
    return out


def points_in_rings(x, y, rings):
    """True for each point that lies inside the polygon (even-odd rule)"""
    inside = np.zeros(len(x), dtype=bool)
    for r in rings:
        xs, ys = r[:, 0], r[:, 1]
        j = len(r) - 1
        for i in range(len(r)):
            if ys[i] != ys[j]:
                inside ^= ((ys[i] > y) != (ys[j] > y)) & \
                          (x < (xs[j] - xs[i]) * (y - ys[i]) / (ys[j] - ys[i]) + xs[i])
            j = i
    return inside


def assign_districts(x, y, shapes):
    """for every point return the index of the district polygon it lies in (-1 = none)"""
    result = np.full(len(x), -1)
    for i, (bb, rings) in enumerate(shapes):
        if bb is None:
            continue
        cand = np.where((result == -1) & (x >= bb[0]) & (x <= bb[2]) & (y >= bb[1]) & (y <= bb[3]))[0]
        if len(cand):
            result[cand[points_in_rings(x[cand], y[cand], rings)]] = i
    return result


# ============================================================ check input files
need = ["2011_Dist.shp", "2011_Dist.dbf", "dim_station.csv"]
missing = [n for n in need if not (HERE / n).exists()]
fire_files = sorted(glob.glob(str(HERE / "firms_*.csv")))
if missing or not fire_files:
    sys.exit(f"\nERROR: missing files in {HERE}:\n  {missing or ''} {'(no firms_*.csv files found)' if not fire_files else ''}\n"
             "Put every input file in the SAME folder as prepare_data.py.")

# ============================================================ 1. district map
print("Reading district map...")
shapes = read_shp(HERE / "2011_Dist.shp")
dist = pd.DataFrame(read_dbf(HERE / "2011_Dist.dbf"))
dist["shape_idx"] = range(len(dist))
log.append(f"District map 2011: {len(dist)} districts in {dist.ST_NM.nunique()} states/UTs (WGS84 lat/long, same as NASA).")

# ============================================================ 2. fires: clean
print("Reading fire files...")
fires = pd.concat([pd.read_csv(f, dtype={"acq_time": str}) for f in fire_files], ignore_index=True)
n_raw = len(fires)
log.append(f"Fire files: {len(fire_files)} | raw detections: {n_raw:,} | "
           f"{fires.acq_date.min()} to {fires.acq_date.max()} | satellite: {fires.satellite.unique().tolist()}")

dups = fires.duplicated(["latitude", "longitude", "acq_date", "acq_time"]).sum()
log.append(f"Duplicate detections: {dups}")
fires = fires.drop_duplicates(["latitude", "longitude", "acq_date", "acq_time"])

# keep only 'presumed vegetation fire' (type 0); other types are static land sources / offshore
rej_type = fires[fires.type != 0].assign(reason="not a vegetation fire (FIRMS type != 0)")
fires = fires[fires.type == 0].copy()
log.append(f"Removed {len(rej_type):,} detections that are not vegetation fires (FIRMS type 2/3: static land source / offshore).")

# NASA times are UTC (HHMM). CPCB air-quality times are Indian Standard Time = UTC + 5:30.
t = fires.acq_time.str.zfill(4)
utc = pd.to_datetime(fires.acq_date + " " + t.str[:2] + ":" + t.str[2:], format="%Y-%m-%d %H:%M")
fires["acq_ts_ist"] = utc + pd.Timedelta(hours=5, minutes=30)
shifted = (fires.acq_ts_ist.dt.date != utc.dt.date).sum()
log.append(f"Converted UTC -> IST (+5:30). {shifted:,} night-time detections moved to the next calendar day.")

# ============================================================ 3. fires: which district?
print("Matching fires to districts (a few seconds)...")
fires["shape_idx"] = assign_districts(fires.longitude.values, fires.latitude.values, shapes)
no_dist = fires[fires.shape_idx == -1]
log.append(f"{len(no_dist):,} detections fall outside every Indian district polygon "
           f"(mostly across the border in Pakistan, plus a few thin border slivers) -> removed.")
rej_geo = no_dist.assign(reason="outside all Indian district polygons")
fires = fires[fires.shape_idx != -1].copy()

# ============================================================ 4. stations: which district?
stations = pd.read_csv(HERE / "dim_station.csv")
stations["shape_idx"] = assign_districts(stations.longitude.values, stations.latitude.values, shapes)
# Aya Nagar (code 108) is a Delhi station on the Delhi-Haryana border; the coarse 2011 map puts it in Gurgaon.
manual = {108: ("NCT of Delhi", "South")}
for code, (st_nm, dt_nm) in manual.items():
    idx = dist[(dist.ST_NM == st_nm) & (dist.DISTRICT == dt_nm)].shape_idx.iloc[0]
    stations.loc[stations.cpcb_code == code, "shape_idx"] = idx
log.append(f"Stations matched to a district polygon: {(stations.shape_idx >= 0).sum()} of {len(stations)}; "
           f"{len(manual)} border station fixed by hand (Aya Nagar -> Delhi South).")
assert (stations.shape_idx >= 0).all(), "a station is outside every district polygon"

# ============================================================ 5. build tables
# DISTRICT: every district of our 4 states + any other district that received a fire
used = set(fires.shape_idx) | set(stations.shape_idx)
keep = dist[dist.ST_NM.isin(FOUR_STATES) | dist.shape_idx.isin(used)].copy()
keep = keep.sort_values(["ST_NM", "DISTRICT"]).reset_index(drop=True)

state = pd.DataFrame({"state_name": sorted(keep.ST_NM.unique())})
state.insert(0, "state_id", range(1, len(state) + 1))

keep = keep.merge(state, left_on="ST_NM", right_on="state_name")
keep.insert(0, "district_id", range(1, len(keep) + 1))
district = keep[["district_id", "DISTRICT", "state_id", "censuscode"]].rename(
    columns={"DISTRICT": "district_name", "censuscode": "census_code"})
assert district.census_code.is_unique, "census_code not unique"
sh2d = dict(zip(keep.shape_idx, keep.district_id))

agency = pd.DataFrame({"agency_name": sorted(stations.agency.unique())})
agency.insert(0, "agency_id", range(1, len(agency) + 1))

station = stations.merge(agency, left_on="agency", right_on="agency_name")
station["district_id"] = station.shape_idx.map(sh2d)
station = station.rename(columns={"cpcb_code": "station_id"})[
    ["station_id", "station_name", "city", "agency_id", "latitude", "longitude", "district_id"]] \
    .sort_values("station_id")

categories = pd.DataFrame({
    "category_id": [1, 2, 3, 4, 5, 6],
    "category_name": ["Good", "Satisfactory", "Moderate", "Poor", "Very Poor", "Severe"],
    "min_aqi": [0, 51, 101, 201, 301, 401],
    "max_aqi": [50, 100, 200, 300, 400, 500]})

fires["district_id"] = fires.shape_idx.map(sh2d)
fires = fires.sort_values("acq_ts_ist").reset_index(drop=True)
fires.insert(0, "fire_id", range(1, len(fires) + 1))
fire_detection = fires.rename(columns={"daynight": "day_night"})[
    ["fire_id", "acq_ts_ist", "latitude", "longitude", "brightness", "frp", "confidence", "day_night", "district_id"]]

# ============================================================ 6. save
state.to_csv(OUT / "state.csv", index=False)
district.to_csv(OUT / "district.csv", index=False)
agency.to_csv(OUT / "agency.csv", index=False)
station.to_csv(OUT / "station.csv", index=False)
categories.to_csv(OUT / "aqi_category.csv", index=False)
fire_detection.to_csv(OUT / "fire_detection.csv", index=False)
pd.concat([rej_type[["latitude", "longitude", "acq_date", "acq_time", "type", "reason"]],
           rej_geo[["latitude", "longitude", "acq_date", "acq_time", "type", "reason"]]]) \
    .to_csv(OUT / "rejects_fires.csv", index=False)

log.append("")
log.append(f"FINAL fire_detection rows: {len(fire_detection):,} (of {n_raw:,} raw; "
           f"{100 * len(fire_detection) / n_raw:.1f}% kept)")
log.append(f"Rows per table -> state: {len(state)} | district: {len(district)} | agency: {len(agency)} | "
           f"station: {len(station)} | aqi_category: {len(categories)} | fire_detection: {len(fire_detection):,}")
pj = district[district.state_id == int(state[state.state_name == 'Punjab'].state_id.iloc[0])]
per_year = fire_detection.merge(district[["district_id", "state_id"]], on="district_id")
per_year = per_year[per_year.state_id == int(state[state.state_name == 'Punjab'].state_id.iloc[0])]
per_year = per_year.groupby(per_year.acq_ts_ist.dt.year).size()
log.append(f"Punjab fire detections per year (our NASA S-NPP count): {per_year.to_dict()}")

# optional check that every AQI station exists in station.csv
aqi_file = HERE / "aqi_hourly.csv"
if aqi_file.exists():
    codes = set(pd.read_csv(aqi_file, usecols=["cpcb_code"]).cpcb_code.unique())
    log.append(f"Check: AQI station codes {len(codes)} | all present in station table: {codes <= set(station.station_id)}")

report = "\n".join(log)
(OUT / "fire_quality_report.txt").write_text(report)
print("\n" + report)
print(f"\nDONE. Files are in: {OUT}")
