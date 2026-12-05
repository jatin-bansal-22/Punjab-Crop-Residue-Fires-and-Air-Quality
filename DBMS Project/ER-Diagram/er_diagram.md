# ER Diagram – Air Quality & Fire Monitoring System

**Notation:** Chen

---

## 1. Legend

| Symbol | Meaning |
|---|---|
| Rectangle | Strong entity |
| Double rectangle | Weak entity |
| Diamond | Relationship |
| Double diamond | Identifying relationship |
| Underlined attribute | Key attribute |
| Dashed-underlined attribute | Partial key (weak entity) |
| Double line | Total participation |

---

## 2. Entities and Attributes

### 2.1 STATE
| Attribute | Notes |
|---|---|
| **State_ID** | Key |
| State_Name | |

### 2.2 DISTRICT
| Attribute | Notes |
|---|---|
| **District_ID** | Key |
| District_Name | |
| Census_Code | |

### 2.3 AGENCY
| Attribute | Notes |
|---|---|
| **Agency_ID** | Key |
| Agency_Name | |

### 2.4 STATION
| Attribute | Notes |
|---|---|
| **Station_ID** | Key |
| Station_Name | |
| City | |
| Location | Composite: Latitude, Longitude |

### 2.5 AQI_CATEGORY
| Attribute | Notes |
|---|---|
| **Category_ID** | Key |
| Category_Name | |
| Min_AQI | |
| Max_AQI | |

### 2.6 AQI_READING
| Attribute | Notes |
|---|---|
| TS_IST | Timestamp (IST) |
| AQI | |

### 2.7 STATION_FIRE_EXPOSURE
| Attribute | Notes |
|---|---|
| Obs_Date | Observation date |
| Radius_KM | |
| Fire_Count | |
| Total_FRP | Total fire radiative power |

### 2.8 ALERT_LOG
| Attribute | Notes |
|---|---|
| **Alert_ID** | Key |
| TS_IST | Timestamp (IST) |
| AQI | |
| Created_At | |

### 2.9 ALERT_RULE
| Attribute | Notes |
|---|---|
| **Rule_ID** | Key |
| Rule_Name | |
| Min_AQI | |
| Is_Active | |

### 2.10 FIRE_DETECTION
| Attribute | Notes |
|---|---|
| **Fire_ID** | Key |
| Acq_TS_IST | Acquisition timestamp (IST) |
| Brightness | |
| FRP | Fire radiative power |
| Confidence | |
| Day_Night | |
| Location | Composite: Latitude, Longitude |

---

## 3. Relationships

| # | Relationship | Entity 1 | Cardinality | Entity 2 |
|---|---|---|---|---|
| 1 | CONTAINS | STATE | 1 : N | DISTRICT |
| 2 | LOCATED_IN | DISTRICT | 1 : N | STATION |
| 3 | OPERATES | AGENCY | 1 : N | STATION |
| 4 | RECORDS | STATION | 1 : N | AQI_READING |
| 5 | CLASSIFIED_BY | AQI_CATEGORY | 1 : N | AQI_READING |
| 6 | SUMMARISED_IN | STATION | 1 : N | STATION_FIRE_EXPOSURE |
| 7 | RAISES | AQI_READING | 1 : N | ALERT_LOG |
| 8 | TRIGGERS | ALERT_RULE | 1 : N | ALERT_LOG |
| 9 | DETECTED_IN | DISTRICT | 1 : N | FIRE_DETECTION |

---

## 4. Diagram Overview (text form)

```
STATE ──1─<CONTAINS>─N── DISTRICT ──1─<LOCATED_IN>─N── STATION ──N─<OPERATES>─1── AGENCY
                            │                             │
                            │1                            ├──1─<RECORDS>─N────────► AQI_READING ◄──N─<CLASSIFIED_BY>─1── AQI_CATEGORY
                  <DETECTED_IN>                           │                              │
                            │N                            │                              │1
                      FIRE_DETECTION                      │                           <RAISES>
                                                          │1                             │N
                                                   <SUMMARISED_IN>                    ALERT_LOG ◄──N─<TRIGGERS>─1── ALERT_RULE
                                                          │N
                                                STATION_FIRE_EXPOSURE
```

---

## 5. Notes

- The source PDF lists the entities, relationships, attributes and 1:N cardinalities, but not exactly which shapes are double-bordered or which lines are double. The weak-entity and total-participation markings are therefore not reproduced above; please check them against the original figure.
- Likely weak entities, based on their partial-key-style attributes: **AQI_READING** (`TS_IST`) and **STATION_FIRE_EXPOSURE** (`Obs_Date`). Confirm in the diagram.
- `Location` (in STATION and FIRE_DETECTION) is a composite attribute made of `Latitude` and `Longitude`.
