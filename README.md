# Punjab Crop-Residue Fires and Air Quality: a MySQL-based DBMS Project

Every October and November, farm fires in Punjab coincide with some of the worst air in India. Satellite fire detections and air-quality readings are published separately and with defects. This project cleans both, stores them in a normalised **MySQL** database, links every fire and monitoring station to a district, analyses them with **SQL**, and shows the results in a **Flask** web app where every chart displays the SQL behind it.

## Key Numbers

| Measure | Value |
|---|---|
| Hourly AQI readings (80 CPCB stations, 2017–2023) | 3,401,421 |
| Fire detections (NASA VIIRS S-NPP, seasons 2018–2023) | 384,257 |
| Tables / districts / SQL queries | 10 / 86 / 16 |
| Punjab fire counts vs official counts | r = 0.94 |
| Daily fires vs AQI, same day (Punjab / Haryana / Delhi) | r = 0.58 / 0.61 / 0.55 |

> **Note:** The result is an **association, not proof of cause**. It holds in every season and without Diwali, but day-to-day changes are only weakly related (r = 0.19).

## ER Diagram

![ER diagram](DBMS Project/ER-Diagram/er_diagram.png)

More detail: [DBMS Project/ER-Diagram/er_diagram.png](ER-Diagram/er_diagram.md)

## Repository Layout

```
.
├── README.md
├── 01_create_tables.sql
├── 03_queries.sql
├── 04_objects.sql          # views, function, procedure, trigger
├── 05_indexes.sql
├── 06_additions.sql
├── 07_robustness.sql
├── 08_housekeeping.sql
├── prep_work/
│   ├── process_aqi.py
│   ├── prepare_data.py
│   ├── 02_load_data.py     # step 02: loads the data into MySQL
│   └── stations_master.csv
├── fire_aqi_app/           # Flask web app
│   ├── app.py
│   ├── requirements.txt
│   └── templates/
└── ER-Diagram/
    ├── er_diagram.md
    └── er_diagram.png
```

Large data files are **not** included in this repository because of GitHub's file size limit. Download them from the sources below.

## Data Sources

| Data | Source | Notes |
|---|---|---|
| Hourly AQI | [Vonter/india-cpcb-aqi](https://github.com/Vonter/india-cpcb-aqi) (`cpcb-aqi.csv.gz`) | CPCB data consolidated by a community project. Unzip to `cpcb-aqi.csv`. Licence not verified. |
| Station list | [CPCB CAAQMS list](https://app.cpcbccr.com/ccr_docs/caaqms_list_All_India.pdf) | Transcribed into `stations_master.csv` |
| Fires | [NASA FIRMS](https://firms.modaps.eosdis.nasa.gov/download/) | VIIRS S-NPP 375 m, standard processing, CSV. Box: W 73.8, S 27.5, E 77.8, N 32.7. 15 Sep to 30 Nov for each year 2018–2023, saved as `firms_2018.csv` to `firms_2023.csv`. |
| Districts | [DataMeet district maps](https://projects.datameet.org/maps/districts/) | `2011_Dist.shp`, `.shx`, `.dbf`, `.prj` (CC BY 2.5 India) |

## How to Run

### Requirements

- MySQL **8.0.16 or later** (tested on 9.7.1)
- MySQL Workbench
- Python 3

```bash
pip install pandas numpy flask mysql-connector-python
```

### Steps

1. **Clean the AQI data.** Place `cpcb-aqi.csv` in `prep_work/` and run:
   ```bash
   cd prep_work
   python process_aqi.py
   ```
   This creates the `clean/` folder.

2. **Prepare the load files.** Copy `dim_station.csv` and `aqi_hourly.csv` from `clean/` into `prep_work/`. Add the six `firms_20XX.csv` files and the four `2011_Dist.*` files there too. Then run:
   ```bash
   python prepare_data.py
   ```
   This creates the `load_ready/` folder.

3. **Create the tables.** Run `01_create_tables.sql` in MySQL Workbench.

4. **Load the data.** With `load_ready/` and `aqi_hourly.csv` in `prep_work/`, run:
   ```bash
   python 02_load_data.py
   ```
   It asks for your MySQL password, loads the data, and prints row-count and orphan checks.

5. **Run the SQL scripts.** Run `03_queries.sql` to `08_housekeeping.sql` in order in MySQL Workbench, one statement at a time.

6. **Start the web app.** From the repository root:
   ```bash
   cd fire_aqi_app
   python app.py
   ```
   Enter your MySQL password, then open <http://127.0.0.1:5000>.

## Credits

- Fire data: NASA FIRMS
- Air-quality data: Central Pollution Control Board (CPCB)
- District boundaries: DataMeet
- Consolidated AQI file: Vonter
