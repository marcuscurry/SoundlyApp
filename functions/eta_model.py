"""Empirical Link Light Rail ETA Residual Model (GBDT + Empirical Bayes Segment Priors).

Predicts the residual arrival error over OneBusAway's constant-deviation baseline:
    y_residual_sec = t_actual_arrival - t_oba_predicted
    t_empirical    = t_oba_predicted + y_hat_residual(X)

Design Goals:
1. Zero heavy C/binary dependencies in Cloud Functions (`soundly_venv`):
   Pure-Python Histogram Huber-Loss Gradient-Boosted Decision Trees (`GBDTResidualModel`)
   with native missing-value branch routing, Newton L2-regularized leaves, chronological
   validation early stopping, gain-based feature importances, and JSON serialization.
2. Zero training-serving skew:
   `extract_eta_features(...)` produces the exact same 20-feature vector whether called on
   historical BigQuery trajectory rows, live OneBusAway `arrivals-and-departures-for-stop`
   responses, Bronze `trips-for-route` batches, or rider `WatchedTrainFeedbackContext` docs.
3. Strict causal ordering:
   Chronological splits by `service_date` and causal physical floor clamping so multi-stop
   upstream predictions never violate physical minimum run times.
"""

from __future__ import annotations

import math
import random
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any
from zoneinfo import ZoneInfo

import collector
import elt_pipeline
import gtfs_static

PACIFIC = ZoneInfo("America/Los_Angeles")

LINE_1_ROUTE_ID = "40_100479"
LINE_2_ROUTE_ID = "40_2LINE"

# Corridor zones capturing distinct Seattle Link track & signaling regimes:
# 0: North Aerial/Tunnel Extension (Lynnwood -> University of Washington)
# 1: Downtown Seattle Transit Tunnel & Central Merge (Capitol Hill -> ID/Chinatown)
# 2: SODO / Beacon Hill / Surface Rainier Valley Signalized Corridor (Stadium -> Rainier Beach)
# 3: South Elevated Aerial Corridor (Tukwila -> Federal Way Downtown)
# 4: Eastside I-90 / 2 Line Corridor (Judkins Park -> Downtown Redmond)
ZONE_NORTH = 0
ZONE_DOWNTOWN_TUNNEL = 1
ZONE_RAINIER_SURFACE = 2
ZONE_SOUTH_AERIAL = 3
ZONE_EASTSIDE_2LINE = 4

# Canonical station catalog (station_name, nb_stop_id, sb_stop_id, lat, lon, corridor_zone)
# synchronized with `TransitStation.swift`.
STATION_CATALOG: tuple[tuple[str, str, str, float, float, int], ...] = (
    ("Lynnwood City Center", "40_N23-T1", "40_N23-T2", 47.8156, -122.2947, ZONE_NORTH),
    ("Mountlake Terrace", "40_N19-T1", "40_N19-T2", 47.7850, -122.3148, ZONE_NORTH),
    ("Shoreline North/185th", "40_N17-T1", "40_N17-T2", 47.7641, -122.3229, ZONE_NORTH),
    ("Shoreline South/148th", "40_N15-T1", "40_N15-T2", 47.7361, -122.3252, ZONE_NORTH),
    ("Northgate Station", "40_990006", "40_990005", 47.7030, -122.3283, ZONE_NORTH),
    ("Roosevelt Station", "40_990004", "40_990003", 47.6766, -122.3160, ZONE_NORTH),
    ("U District Station", "40_990002", "40_990001", 47.6603, -122.3141, ZONE_NORTH),
    ("University of Washington Station", "40_99605", "40_99604", 47.6498, -122.3038, ZONE_NORTH),
    ("Capitol Hill Station", "40_99603", "40_99610", 47.6196, -122.3202, ZONE_DOWNTOWN_TUNNEL),
    ("Westlake Station", "40_1121", "40_1108", 47.6116, -122.3367, ZONE_DOWNTOWN_TUNNEL),
    ("Symphony Station", "40_565", "40_455", 47.6077, -122.3360, ZONE_DOWNTOWN_TUNNEL),
    ("Pioneer Square Station", "40_532", "40_501", 47.6027, -122.3313, ZONE_DOWNTOWN_TUNNEL),
    (
        "International District/Chinatown Station",
        "40_621",
        "40_623",
        47.5980,
        -122.3280,
        ZONE_DOWNTOWN_TUNNEL,
    ),
    ("Stadium Station", "40_99260", "40_99101", 47.5921, -122.3272, ZONE_RAINIER_SURFACE),
    ("SODO Station", "40_99256", "40_99111", 47.5803, -122.3274, ZONE_RAINIER_SURFACE),
    ("Beacon Hill Station", "40_99240", "40_99121", 47.5794, -122.3113, ZONE_RAINIER_SURFACE),
    ("Mount Baker Station", "40_55860", "40_55949", 47.5767, -122.2978, ZONE_RAINIER_SURFACE),
    ("Columbia City Station", "40_55778", "40_56039", 47.5597, -122.2926, ZONE_RAINIER_SURFACE),
    ("Othello Station", "40_55656", "40_56159", 47.5380, -122.2816, ZONE_RAINIER_SURFACE),
    ("Rainier Beach Station", "40_55578", "40_56173", 47.5226, -122.2793, ZONE_RAINIER_SURFACE),
    (
        "Tukwila International Boulevard Station",
        "40_99905",
        "40_99900",
        47.4641,
        -122.2882,
        ZONE_SOUTH_AERIAL,
    ),
    ("SeaTac/Airport Station", "40_99903", "40_99904", 47.4450, -122.2969, ZONE_SOUTH_AERIAL),
    ("Angle Lake Station", "40_99913", "40_99914", 47.4226, -122.2978, ZONE_SOUTH_AERIAL),
    ("Kent Des Moines Station", "40_S03-T1", "40_S03-T2", 47.3895, -122.2944, ZONE_SOUTH_AERIAL),
    ("Star Lake Station", "40_S05-T1", "40_S05-T2", 47.3593, -122.2974, ZONE_SOUTH_AERIAL),
    (
        "Federal Way Downtown Station",
        "40_S07-T2",
        "40_S07-T1",
        47.3162,
        -122.3036,
        ZONE_SOUTH_AERIAL,
    ),
    ("Judkins Park", "40_E01-T1", "40_E01-T2", 47.5903, -122.3043, ZONE_EASTSIDE_2LINE),
    ("Mercer Island", "40_E07-T1", "40_E07-T2", 47.5882, -122.2333, ZONE_EASTSIDE_2LINE),
    ("South Bellevue", "40_E09-T1", "40_E09-T2", 47.5866, -122.1904, ZONE_EASTSIDE_2LINE),
    ("Bellevue Downtown", "40_E15-T1", "40_E15-T2", 47.6152, -122.1919, ZONE_EASTSIDE_2LINE),
    ("Wilburton", "40_E19-T1", "40_E19-T2", 47.6181, -122.1837, ZONE_EASTSIDE_2LINE),
    ("Spring District", "40_E21-T1", "40_E21-T2", 47.6238, -122.1786, ZONE_EASTSIDE_2LINE),
    ("Overlake Village", "40_E25-T1", "40_E25-T2", 47.6364, -122.1388, ZONE_EASTSIDE_2LINE),
    ("Redmond Technology", "40_E27-T1", "40_E27-T2", 47.6448, -122.1336, ZONE_EASTSIDE_2LINE),
    ("Marymoor Village", "40_E29-T1", "40_E29-T2", 47.6673, -122.1098, ZONE_EASTSIDE_2LINE),
    ("Downtown Redmond", "40_E31-T1", "40_E31-T2", 47.6716, -122.1184, ZONE_EASTSIDE_2LINE),
)

STOP_METADATA: dict[str, dict[str, Any]] = {}
STATION_NAME_LOOKUP: dict[str, tuple[str, str, int]] = {}
for _name, _nb_id, _sb_id, _lat, _lon, _zone in STATION_CATALOG:
    STOP_METADATA[_nb_id] = {
        "station_name": _name,
        "direction_id": 1,
        "lat": _lat,
        "lon": _lon,
        "zone": _zone,
    }
    STOP_METADATA[_sb_id] = {
        "station_name": _name,
        "direction_id": 0,
        "lat": _lat,
        "lon": _lon,
        "zone": _zone,
    }
    _norm = _name.lower().replace(" station", "").strip()
    STATION_NAME_LOOKUP[_name.lower().strip()] = (_nb_id, _sb_id, _zone)
    STATION_NAME_LOOKUP[_norm] = (_nb_id, _sb_id, _zone)


FEATURE_NAMES: tuple[str, ...] = (
    "route_is_line2",
    "direction_id",
    "stops_away",
    "oba_remaining_sec",
    "scheduled_remaining_sec",
    "current_schedule_deviation_sec",
    "deviation_momentum_sec",
    "next_stop_offset_sec",
    "closest_stop_offset_sec",
    "telemetry_age_sec",
    "distance_to_target_meters",
    "lead_train_headway_sec",
    "hour_sin",
    "hour_cos",
    "is_weekend",
    "is_peak_commute",
    "has_active_alert",
    "corridor_zone",
    "current_corridor_zone",
    "prior_segment_drift_sec",
)


def normalize_route_id(route_id_or_label: str | None) -> str:
    """Normalize route ID or short label (`1 Line`, `2 Line`, `40_2LINE`) to canonical OBA ID."""
    if not route_id_or_label:
        return LINE_1_ROUTE_ID
    cleaned = str(route_id_or_label).strip().upper()
    if "2LINE" in cleaned or cleaned in ("2", "2 LINE", "LINE 2", "40_2LINE"):
        return LINE_2_ROUTE_ID
    return LINE_1_ROUTE_ID


def infer_direction_id(
    direction_id: str | int | float | None = None,
    stop_id: str | None = None,
    headsign: str | None = None,
) -> float:
    """Resolve direction (`1.0` Northbound/Lynnwood, `0.0` Southbound/Federal Way/Redmond)."""
    if stop_id and stop_id in STOP_METADATA:
        return float(STOP_METADATA[stop_id]["direction_id"])
    if direction_id is not None and str(direction_id).strip() in ("0", "1", "0.0", "1.0"):
        return 1.0 if float(direction_id) >= 0.5 else 0.0
    if headsign:
        hs = headsign.lower()
        if any(tok in hs for tok in ("lynnwood", "northgate", "uw", "u district", "westlake")):
            return 1.0
        if any(
            tok in hs
            for tok in ("federal way", "angle lake", "seatac", "redmond", "bellevue", "beacon")
        ):
            return 0.0
    return 1.0


def classify_corridor_zone(
    stop_id: str | None,
    lat: float | None = None,
    lon: float | None = None,
    route_id: str | None = None,
) -> int:
    """Classify a Link stop into one of the 5 signaling/track corridor regimes."""
    if stop_id:
        meta = STOP_METADATA.get(stop_id)
        if meta is not None:
            return int(meta["zone"])
        if stop_id.startswith("40_E"):
            return ZONE_EASTSIDE_2LINE
        if stop_id.startswith("40_N"):
            return ZONE_NORTH
        if stop_id.startswith("40_S"):
            return ZONE_SOUTH_AERIAL

    if lon is not None and lon > -122.27:
        return ZONE_EASTSIDE_2LINE
    if lat is not None:
        if lat >= 47.635:
            return ZONE_NORTH
        if lat >= 47.595:
            return ZONE_DOWNTOWN_TUNNEL
        if lat >= 47.510:
            return ZONE_RAINIER_SURFACE
        return ZONE_SOUTH_AERIAL

    if normalize_route_id(route_id) == LINE_2_ROUTE_ID:
        return ZONE_EASTSIDE_2LINE
    return ZONE_DOWNTOWN_TUNNEL


def resolve_stop_id_from_feedback(
    boarding_station_name: str | None,
    headsign: str | None = None,
    line_label: str | None = None,
) -> tuple[str | None, str]:
    """Map iOS `WatchedTrainFeedbackContext` station name + headsign to `(stop_id, route_id)`."""
    route_id = normalize_route_id(line_label)
    if not boarding_station_name:
        return None, route_id
    raw = boarding_station_name.strip()
    if raw in STOP_METADATA:
        return raw, route_id

    key = raw.lower()
    norm = key.replace(" station", "").strip()
    match = STATION_NAME_LOOKUP.get(key) or STATION_NAME_LOOKUP.get(norm)
    if not match:
        for candidate_key, pair in STATION_NAME_LOOKUP.items():
            if norm and (norm in candidate_key or candidate_key in norm):
                match = pair
                break
    if not match:
        return None, route_id

    nb_id, sb_id, _ = match
    direction = infer_direction_id(headsign=headsign)
    return (nb_id if direction >= 0.5 else sb_id), route_id


def haversine_meters(
    lat1: float | None,
    lon1: float | None,
    lat2: float | None,
    lon2: float | None,
) -> float | None:
    """Great-circle distance in meters between two WGS84 points."""
    if lat1 is None or lon1 is None or lat2 is None or lon2 is None:
        return None
    if (lat1 == 0.0 and lon1 == 0.0) or (lat2 == 0.0 and lon2 == 0.0):
        return None
    r_earth = 6_371_000.0
    phi1 = math.radians(lat1)
    phi2 = math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlambda = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2.0) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlambda / 2.0) ** 2
    return 2.0 * r_earth * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1.0 - a)))


def _safe_float(val: Any) -> float | None:
    if val is None or isinstance(val, bool):
        return None
    try:
        f = float(val)
    except (TypeError, ValueError):
        return None
    if math.isnan(f) or math.isinf(f):
        return None
    return f


def _to_utc_datetime(val: Any) -> datetime | None:
    if val is None:
        return None
    if isinstance(val, datetime):
        return val if val.tzinfo else val.replace(tzinfo=timezone.utc)
    if isinstance(val, (int, float)):
        # Auto-detect epoch milliseconds vs seconds.
        sec = val / 1000.0 if val > 10_000_000_000 else float(val)
        if sec <= 0:
            return None
        return datetime.fromtimestamp(sec, tz=timezone.utc)
    if isinstance(val, str):
        cleaned = val.strip()
        if not cleaned:
            return None
        if cleaned.endswith("Z"):
            cleaned = cleaned[:-1] + "+00:00"
        try:
            dt = datetime.fromisoformat(cleaned)
            return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
        except ValueError:
            return None
    return None


class SegmentDriftPrior:
    """Empirical Bayes historical residual drift estimator fitted strictly on training dates.

    Shrinks noisy fine-grained `(route_id, current_stop_id, target_stop_id)` residual means
    toward `(route_id, current_zone, target_zone)` and a global mean with weight `m`:
        estimate = (sum_r + m * parent_mean) / (n + m)
    """

    def __init__(self, shrinkage_m: float = 25.0, clip_abs_sec: float = 600.0) -> None:
        self.shrinkage_m = float(shrinkage_m)
        self.clip_abs_sec = float(clip_abs_sec)
        self.global_mean: float = 0.0
        self.zone_priors: dict[str, float] = {}
        self.segment_priors: dict[str, float] = {}

    @staticmethod
    def _zone_key(route_id: str, current_zone: int, target_zone: int) -> str:
        return f"{normalize_route_id(route_id)}|{int(current_zone)}|{int(target_zone)}"

    @staticmethod
    def _seg_key(route_id: str, current_stop_id: str | None, target_stop_id: str | None) -> str:
        return f"{normalize_route_id(route_id)}|{current_stop_id or '?'}|{target_stop_id or '?'}"

    def fit(self, records: list[dict[str, Any]]) -> "SegmentDriftPrior":
        if not records:
            self.global_mean = 0.0
            self.zone_priors = {}
            self.segment_priors = {}
            return self

        total_sum = 0.0
        total_n = 0
        zone_sums: dict[str, list[float]] = {}
        seg_sums: dict[str, tuple[str, float, int]] = {}

        for rec in records:
            y = _safe_float(rec.get("y_residual_seconds"))
            if y is None:
                continue
            y_clipped = max(-self.clip_abs_sec, min(self.clip_abs_sec, y))
            route_id = normalize_route_id(rec.get("route_id"))
            curr_stop = rec.get("current_stop_id") or rec.get("stop_id")
            targ_stop = rec.get("target_stop_id") or rec.get("stop_id")
            curr_zone = classify_corridor_zone(curr_stop, route_id=route_id)
            targ_zone = classify_corridor_zone(
                targ_stop,
                lat=_safe_float(rec.get("target_stop_lat")),
                lon=_safe_float(rec.get("target_stop_lon")),
                route_id=route_id,
            )

            total_sum += y_clipped
            total_n += 1

            zk = self._zone_key(route_id, curr_zone, targ_zone)
            z_acc = zone_sums.get(zk)
            if z_acc is None:
                zone_sums[zk] = [y_clipped, 1.0]
            else:
                z_acc[0] += y_clipped
                z_acc[1] += 1.0

            sk = self._seg_key(route_id, curr_stop, targ_stop)
            prev = seg_sums.get(sk)
            if prev is None:
                seg_sums[sk] = (zk, y_clipped, 1)
            else:
                seg_sums[sk] = (zk, prev[1] + y_clipped, prev[2] + 1)

        self.global_mean = (total_sum / total_n) if total_n > 0 else 0.0
        m_zone = max(5.0, self.shrinkage_m * 0.5)
        self.zone_priors = {
            zk: (acc[0] + m_zone * self.global_mean) / (acc[1] + m_zone)
            for zk, acc in zone_sums.items()
        }
        self.segment_priors = {}
        for sk, (zk, s_sum, s_n) in seg_sums.items():
            parent = self.zone_priors.get(zk, self.global_mean)
            self.segment_priors[sk] = (s_sum + self.shrinkage_m * parent) / (
                s_n + self.shrinkage_m
            )
        return self

    def lookup(
        self,
        route_id: str | None,
        current_stop_id: str | None,
        target_stop_id: str | None,
        current_zone: int | None = None,
        target_zone: int | None = None,
    ) -> float:
        norm_route = normalize_route_id(route_id)
        sk = self._seg_key(norm_route, current_stop_id, target_stop_id)
        if sk in self.segment_priors:
            return self.segment_priors[sk]
        cz = (
            current_zone
            if current_zone is not None
            else classify_corridor_zone(current_stop_id, route_id=norm_route)
        )
        tz = (
            target_zone
            if target_zone is not None
            else classify_corridor_zone(target_stop_id, route_id=norm_route)
        )
        zk = self._zone_key(norm_route, cz, tz)
        return self.zone_priors.get(zk, self.global_mean)

    def to_dict(self) -> dict[str, Any]:
        return {
            "shrinkage_m": self.shrinkage_m,
            "clip_abs_sec": self.clip_abs_sec,
            "global_mean": self.global_mean,
            "zone_priors": dict(self.zone_priors),
            "segment_priors": dict(self.segment_priors),
        }

    @classmethod
    def from_dict(cls, data: dict[str, Any] | None) -> "SegmentDriftPrior":
        prior = cls(
            shrinkage_m=float((data or {}).get("shrinkage_m", 25.0)),
            clip_abs_sec=float((data or {}).get("clip_abs_sec", 600.0)),
        )
        if data:
            prior.global_mean = float(data.get("global_mean", 0.0))
            prior.zone_priors = {str(k): float(v) for k, v in (data.get("zone_priors") or {}).items()}
            prior.segment_priors = {
                str(k): float(v) for k, v in (data.get("segment_priors") or {}).items()
            }
        return prior


def extract_eta_features(
    record: dict[str, Any],
    segment_prior: SegmentDriftPrior | None = None,
) -> list[float | None]:
    """Convert a normalized trajectory dict into the canonical 20-element feature vector.

    Accepted keys (supports BigQuery training rows, live OBA proxy entries, and feedback rows):
      - `route_id` / `route_name` / `line_label`
      - `direction_id`, `headsign`
      - `current_stop_id` (train's immediate `nextStop`), `target_stop_id` (rider's station)
      - `stops_away`
      - `observed_at`, `oba_predicted_arrival`, `scheduled_arrival`
      - `current_schedule_deviation_sec` / `schedule_deviation_seconds`
      - `deviation_momentum_sec`
      - `next_stop_offset_sec` / `next_stop_offset_seconds`
      - `closest_stop_offset_sec` / `closest_stop_offset_seconds`
      - `telemetry_age_sec` OR (`track_location_updated_at` / `vehicle_updated_at`)
      - `distance_to_target_meters` OR (`track_lat`/`lat`, `track_lon`/`lon`, `target_stop_lat`, `target_stop_lon`)
      - `lead_train_headway_sec`
      - `has_active_alert`
    """
    route_id = normalize_route_id(
        record.get("route_id") or record.get("route_name") or record.get("line_label")
    )
    route_is_line2 = 1.0 if route_id == LINE_2_ROUTE_ID else 0.0

    target_stop_id = record.get("target_stop_id") or record.get("stop_id")
    current_stop_id = record.get("current_stop_id") or target_stop_id

    direction_val = infer_direction_id(
        direction_id=record.get("direction_id"),
        stop_id=target_stop_id or current_stop_id,
        headsign=record.get("headsign"),
    )

    observed_dt = _to_utc_datetime(record.get("observed_at"))
    oba_pred_dt = _to_utc_datetime(
        record.get("oba_predicted_arrival") or record.get("predicted_arrival")
    )
    sched_dt = _to_utc_datetime(record.get("scheduled_arrival"))

    oba_remaining = _safe_float(record.get("oba_remaining_sec"))
    if oba_remaining is None and observed_dt and oba_pred_dt:
        oba_remaining = (oba_pred_dt - observed_dt).total_seconds()

    sched_remaining = _safe_float(record.get("scheduled_remaining_sec"))
    if sched_remaining is None and observed_dt and sched_dt:
        sched_remaining = (sched_dt - observed_dt).total_seconds()

    curr_dev = _safe_float(
        record.get("current_schedule_deviation_sec")
        if "current_schedule_deviation_sec" in record
        else record.get("schedule_deviation_seconds")
    )
    if curr_dev is None and oba_pred_dt and sched_dt:
        curr_dev = (oba_pred_dt - sched_dt).total_seconds()

    stops_away = _safe_float(record.get("stops_away"))
    if stops_away is None:
        if current_stop_id and target_stop_id and current_stop_id == target_stop_id:
            stops_away = 0.0
        elif sched_remaining is not None:
            stops_away = float(max(0, round(sched_remaining / 150.0)))
    elif stops_away < 0:
        stops_away = 0.0

    dev_momentum = _safe_float(record.get("deviation_momentum_sec"))
    next_stop_offset = _safe_float(
        record.get("next_stop_offset_sec")
        if "next_stop_offset_sec" in record
        else record.get("next_stop_offset_seconds")
    )
    closest_stop_offset = _safe_float(
        record.get("closest_stop_offset_sec")
        if "closest_stop_offset_sec" in record
        else record.get("closest_stop_offset_seconds")
    )

    telemetry_age = _safe_float(record.get("telemetry_age_sec"))
    if telemetry_age is None and observed_dt is not None:
        loc_dt = _to_utc_datetime(record.get("track_location_updated_at")) or _to_utc_datetime(
            record.get("vehicle_updated_at")
        )
        if loc_dt is not None:
            telemetry_age = max(0.0, min(900.0, (observed_dt - loc_dt).total_seconds()))
    elif telemetry_age is not None:
        telemetry_age = max(0.0, min(900.0, telemetry_age))

    target_meta = STOP_METADATA.get(target_stop_id or "", {})
    targ_lat = _safe_float(record.get("target_stop_lat")) or target_meta.get("lat")
    targ_lon = _safe_float(record.get("target_stop_lon")) or target_meta.get("lon")

    dist_meters = _safe_float(record.get("distance_to_target_meters"))
    if dist_meters is None:
        train_lat = _safe_float(record.get("track_lat"))
        train_lon = _safe_float(record.get("track_lon"))
        if train_lat is None or train_lon is None:
            train_lat = _safe_float(record.get("lat"))
            train_lon = _safe_float(record.get("lon"))
        dist_meters = haversine_meters(train_lat, train_lon, targ_lat, targ_lon)

    lead_headway = _safe_float(record.get("lead_train_headway_sec"))

    ref_dt = observed_dt or oba_pred_dt or sched_dt or datetime.now(timezone.utc)
    pt_dt = ref_dt.astimezone(PACIFIC)
    fractional_hour = pt_dt.hour + (pt_dt.minute / 60.0)
    angle = 2.0 * math.pi * fractional_hour / 24.0
    hour_sin = math.sin(angle)
    hour_cos = math.cos(angle)
    is_weekend = 1.0 if pt_dt.weekday() >= 5 else 0.0
    is_peak_commute = (
        1.0
        if (is_weekend == 0.0 and (7.0 <= fractional_hour <= 9.5 or 16.0 <= fractional_hour <= 18.5))
        else 0.0
    )

    alert_raw = record.get("has_active_alert")
    has_active_alert = 1.0 if bool(alert_raw) and alert_raw not in (0, 0.0, "0", "false") else 0.0

    target_zone = classify_corridor_zone(target_stop_id, lat=targ_lat, lon=targ_lon, route_id=route_id)
    current_zone = classify_corridor_zone(current_stop_id, route_id=route_id)

    prior_drift = (
        segment_prior.lookup(
            route_id=route_id,
            current_stop_id=current_stop_id,
            target_stop_id=target_stop_id,
            current_zone=current_zone,
            target_zone=target_zone,
        )
        if segment_prior is not None
        else 0.0
    )

    return [
        route_is_line2,
        direction_val,
        stops_away,
        oba_remaining,
        sched_remaining,
        curr_dev,
        dev_momentum,
        next_stop_offset,
        closest_stop_offset,
        telemetry_age,
        dist_meters,
        lead_headway,
        hour_sin,
        hour_cos,
        is_weekend,
        is_peak_commute,
        has_active_alert,
        float(target_zone),
        float(current_zone),
        float(prior_drift),
    ]


def _quantile_thresholds(values: list[float], max_bins: int) -> list[float]:
    """Compute deduplicated sorted candidate split thresholds from non-null feature values."""
    if not values:
        return []
    sorted_vals = sorted(values)
    n = len(sorted_vals)
    if n <= max_bins:
        unique_vals = sorted(set(sorted_vals))
        return [
            0.5 * (unique_vals[i] + unique_vals[i + 1]) for i in range(len(unique_vals) - 1)
        ]

    thresholds: list[float] = []
    last: float | None = None
    for b in range(1, max_bins):
        idx = min(n - 1, int(round(b * (n - 1) / max_bins)))
        candidate = sorted_vals[idx]
        if last is None or candidate > last + 1e-9:
            thresholds.append(candidate)
            last = candidate
    return thresholds


def _bisect_bin(thresholds: list[float], value: float) -> int:
    """Binary search returning histogram bin index `0..len(thresholds)`."""
    lo = 0
    hi = len(thresholds)
    while lo < hi:
        mid = (lo + hi) // 2
        if value <= thresholds[mid]:
            hi = mid
        else:
            lo = mid + 1
    return lo


class GBDTResidualModel:
    """Pure-Python Histogram Huber-Loss Gradient-Boosted Decision Tree Regressor.

    Predicts `y_residual_seconds = actual_arrival_sec - oba_predicted_sec`.
    """

    def __init__(
        self,
        *,
        model_version: str = "gbdt_v1",
        n_estimators: int = 120,
        learning_rate: float = 0.07,
        max_depth: int = 4,
        min_child_samples: int = 20,
        l2_reg: float = 5.0,
        min_split_gain: float = 1.0,
        huber_delta: float = 90.0,
        max_bins: int = 48,
        subsample: float = 0.85,
        colsample: float = 0.85,
        early_stopping_rounds: int = 15,
        random_seed: int = 42,
        segment_prior: SegmentDriftPrior | None = None,
    ) -> None:
        self.model_version = model_version
        self.n_estimators = int(n_estimators)
        self.learning_rate = float(learning_rate)
        self.max_depth = int(max_depth)
        self.min_child_samples = int(min_child_samples)
        self.l2_reg = float(l2_reg)
        self.min_split_gain = float(min_split_gain)
        self.huber_delta = float(huber_delta)
        self.max_bins = int(max_bins)
        self.subsample = float(subsample)
        self.colsample = float(colsample)
        self.early_stopping_rounds = int(early_stopping_rounds)
        self.random_seed = int(random_seed)

        self.feature_names: tuple[str, ...] = FEATURE_NAMES
        self.segment_prior: SegmentDriftPrior = segment_prior or SegmentDriftPrior()
        self.base_score: float = 0.0
        self.trees: list[dict[str, Any]] = []
        self._feature_gains: list[float] = [0.0] * len(self.feature_names)
        self.training_metadata: dict[str, Any] = {}

    def _huber_loss(self, y_true: float, y_pred: float) -> float:
        err = abs(y_true - y_pred)
        d = self.huber_delta
        if err <= d:
            return 0.5 * err * err
        return d * (err - 0.5 * d)

    def _compute_grad_hess(
        self, y_true: list[float], y_pred: list[float]
    ) -> tuple[list[float], list[float]]:
        d = self.huber_delta
        grads = [0.0] * len(y_true)
        hess = [0.0] * len(y_true)
        for i in range(len(y_true)):
            diff = y_pred[i] - y_true[i]
            if -d <= diff <= d:
                grads[i] = diff
                hess[i] = 1.0
            elif diff > d:
                grads[i] = d
                hess[i] = 0.15
            else:
                grads[i] = -d
                hess[i] = 0.15
        return grads, hess

    @staticmethod
    def _weighted_median(values: list[float]) -> float:
        if not values:
            return 0.0
        s = sorted(values)
        mid = len(s) // 2
        if len(s) % 2 == 1:
            return s[mid]
        return 0.5 * (s[mid - 1] + s[mid])

    @classmethod
    def _apply_tree_batch(
        cls,
        node: dict[str, Any],
        rows: list[list[float | None]],
        indices: list[int],
        preds: list[float],
        lr: float,
    ) -> None:
        if "leaf" in node:
            delta = lr * float(node["leaf"])
            if delta != 0.0:
                for idx in indices:
                    preds[idx] += delta
            return

        feat = node["f"]
        thresh = node["t"]
        miss_left = node.get("ml", True)
        left_idx: list[int] = []
        right_idx: list[int] = []
        for idx in indices:
            val = rows[idx][feat]
            if val is None:
                if miss_left:
                    left_idx.append(idx)
                else:
                    right_idx.append(idx)
            elif val <= thresh:
                left_idx.append(idx)
            else:
                right_idx.append(idx)

        if left_idx:
            cls._apply_tree_batch(node["l"], rows, left_idx, preds, lr)
        if right_idx:
            cls._apply_tree_batch(node["r"], rows, right_idx, preds, lr)

    def fit(
        self,
        train_records: list[dict[str, Any]],
        val_records: list[dict[str, Any]] | None = None,
        progress_fn: Any = None,
    ) -> "GBDTResidualModel":
        """Fit Empirical Bayes segment prior and GBDT ensemble strictly on `train_records`."""
        if not train_records:
            raise ValueError("train_records must be non-empty")

        self.segment_prior.fit(train_records)

        x_train: list[list[float | None]] = []
        y_train: list[float] = []
        for rec in train_records:
            y = _safe_float(rec.get("y_residual_seconds"))
            if y is None:
                continue
            # Winsorize extreme multi-hour corrupt labels during gradient fitting while preserving tails.
            y_clamped = max(-1800.0, min(1800.0, y))
            x_train.append(extract_eta_features(rec, segment_prior=self.segment_prior))
            y_train.append(y_clamped)

        n_samples = len(y_train)
        if n_samples == 0:
            raise ValueError("No valid `y_residual_seconds` targets in train_records")

        x_val: list[list[float | None]] = []
        y_val: list[float] = []
        if val_records:
            for rec in val_records:
                y = _safe_float(rec.get("y_residual_seconds"))
                if y is None:
                    continue
                x_val.append(extract_eta_features(rec, segment_prior=self.segment_prior))
                y_val.append(y)

        n_features = len(self.feature_names)
        self._feature_gains = [0.0] * n_features

        # Precompute quantile thresholds & integer bin matrix once (-1 = missing/None).
        thresholds_per_feat: list[list[float]] = []
        binned_cols: list[list[int]] = []
        for f_idx in range(n_features):
            non_null = [row[f_idx] for row in x_train if row[f_idx] is not None]
            thresh = _quantile_thresholds(non_null, self.max_bins)  # type: ignore[arg-type]
            thresholds_per_feat.append(thresh)
            if not thresh:
                binned_cols.append([-1] * n_samples)
            else:
                col_bins = [
                    -1 if row[f_idx] is None else _bisect_bin(thresh, row[f_idx])  # type: ignore[arg-type]
                    for row in x_train
                ]
                binned_cols.append(col_bins)

        self.base_score = self._weighted_median(y_train)
        train_preds = [self.base_score] * n_samples
        val_preds = [self.base_score] * len(y_val)

        rng = random.Random(self.random_seed)
        all_indices = list(range(n_samples))
        all_feat_indices = list(range(n_features))
        col_k = max(1, int(round(self.colsample * n_features)))
        row_k = max(min(n_samples, self.min_child_samples * 2), int(round(self.subsample * n_samples)))

        self.trees = []
        best_val_loss = float("inf")
        best_tree_count = 0
        rounds_without_improve = 0

        if y_val:
            best_val_loss = sum(
                self._huber_loss(y_val[i], val_preds[i]) for i in range(len(y_val))
            ) / len(y_val)

        all_val_indices = list(range(len(y_val)))
        for round_idx in range(self.n_estimators):
            grads, hess = self._compute_grad_hess(y_train, train_preds)
            active_rows = (
                rng.sample(all_indices, row_k) if row_k < n_samples else list(all_indices)
            )
            active_feats = (
                sorted(rng.sample(all_feat_indices, col_k))
                if col_k < n_features
                else all_feat_indices
            )

            tree = self._build_tree(
                row_indices=active_rows,
                active_feats=active_feats,
                binned_cols=binned_cols,
                thresholds_per_feat=thresholds_per_feat,
                grads=grads,
                hess=hess,
                depth=0,
            )
            self.trees.append(tree)

            lr = self.learning_rate
            self._apply_tree_batch(tree, x_train, all_indices, train_preds, lr)

            mean_val_loss: float | None = None
            if y_val:
                self._apply_tree_batch(tree, x_val, all_val_indices, val_preds, lr)
                d = self.huber_delta
                val_loss_sum = 0.0
                for i in all_val_indices:
                    err = abs(y_val[i] - val_preds[i])
                    val_loss_sum += 0.5 * err * err if err <= d else d * (err - 0.5 * d)
                mean_val_loss = val_loss_sum / len(y_val)
                if mean_val_loss < best_val_loss - 1e-5:
                    best_val_loss = mean_val_loss
                    best_tree_count = len(self.trees)
                    rounds_without_improve = 0
                else:
                    rounds_without_improve += 1
                    if (
                        self.early_stopping_rounds > 0
                        and rounds_without_improve >= self.early_stopping_rounds
                    ):
                        if progress_fn is not None:
                            progress_fn(round_idx + 1, self.n_estimators, mean_val_loss)
                        break
            else:
                best_tree_count = len(self.trees)

            if progress_fn is not None and (
                (round_idx + 1) % 25 == 0 or (round_idx + 1) == self.n_estimators
            ):
                progress_fn(round_idx + 1, self.n_estimators, mean_val_loss)

        if y_val and best_tree_count > 0:
            self.trees = self.trees[:best_tree_count]
        elif y_val and best_tree_count == 0:
            # Base score alone beat every tree on validation; keep 0 trees cleanly.
            self.trees = []

        self.training_metadata = {
            "train_samples": n_samples,
            "val_samples": len(y_val),
            "trees_fitted": len(self.trees),
            "base_score_sec": round(self.base_score, 3),
            "trained_at": datetime.now(timezone.utc).isoformat(),
        }
        return self

    def _build_tree(
        self,
        *,
        row_indices: list[int],
        active_feats: list[int],
        binned_cols: list[list[int]],
        thresholds_per_feat: list[list[float]],
        grads: list[float],
        hess: list[float],
        depth: int,
    ) -> dict[str, Any]:
        sum_g = 0.0
        sum_h = 0.0
        for idx in row_indices:
            sum_g += grads[idx]
            sum_h += hess[idx]

        leaf_value = -sum_g / (sum_h + self.l2_reg)
        n_node = len(row_indices)
        if depth >= self.max_depth or n_node < 2 * self.min_child_samples:
            return {"leaf": round(leaf_value, 5)}

        parent_score = (sum_g * sum_g) / (sum_h + self.l2_reg)
        best_gain = self.min_split_gain
        best_feat = -1
        best_bin = -1
        best_threshold = 0.0
        best_missing_left = True

        for f_idx in active_feats:
            thresholds = thresholds_per_feat[f_idx]
            n_thresh = len(thresholds)
            if n_thresh == 0:
                continue

            n_bins = n_thresh + 1
            bin_g = [0.0] * n_bins
            bin_h = [0.0] * n_bins
            bin_c = [0] * n_bins
            miss_g = 0.0
            miss_h = 0.0
            miss_c = 0

            col = binned_cols[f_idx]
            for idx in row_indices:
                b = col[idx]
                if b < 0:
                    miss_g += grads[idx]
                    miss_h += hess[idx]
                    miss_c += 1
                else:
                    bin_g[b] += grads[idx]
                    bin_h[b] += hess[idx]
                    bin_c[b] += 1

            non_miss_c = n_node - miss_c
            if non_miss_c < 2:
                continue

            run_g = 0.0
            run_h = 0.0
            run_c = 0
            # Threshold `t` splits bins `0..t` (left) vs `t+1..n_thresh` (right).
            for t in range(n_thresh):
                run_g += bin_g[t]
                run_h += bin_h[t]
                run_c += bin_c[t]

                # Option A: Route missing values LEFT.
                c_left_a = run_c + miss_c
                c_right_a = n_node - c_left_a
                if c_left_a >= self.min_child_samples and c_right_a >= self.min_child_samples:
                    gl = run_g + miss_g
                    hl = run_h + miss_h
                    gr = sum_g - gl
                    hr = sum_h - hl
                    gain_a = 0.5 * (
                        (gl * gl) / (hl + self.l2_reg)
                        + (gr * gr) / (hr + self.l2_reg)
                        - parent_score
                    )
                    if gain_a > best_gain:
                        best_gain = gain_a
                        best_feat = f_idx
                        best_bin = t
                        best_threshold = thresholds[t]
                        best_missing_left = True

                # Option B: Route missing values RIGHT (only distinct if miss_c > 0).
                if miss_c > 0:
                    c_left_b = run_c
                    c_right_b = n_node - c_left_b
                    if c_left_b >= self.min_child_samples and c_right_b >= self.min_child_samples:
                        gl = run_g
                        hl = run_h
                        gr = sum_g - gl
                        hr = sum_h - hl
                        gain_b = 0.5 * (
                            (gl * gl) / (hl + self.l2_reg)
                            + (gr * gr) / (hr + self.l2_reg)
                            - parent_score
                        )
                        if gain_b > best_gain:
                            best_gain = gain_b
                            best_feat = f_idx
                            best_bin = t
                            best_threshold = thresholds[t]
                            best_missing_left = False

        if best_feat < 0:
            return {"leaf": round(leaf_value, 5)}

        self._feature_gains[best_feat] += best_gain
        left_rows: list[int] = []
        right_rows: list[int] = []
        best_col = binned_cols[best_feat]
        for idx in row_indices:
            b = best_col[idx]
            if b < 0:
                if best_missing_left:
                    left_rows.append(idx)
                else:
                    right_rows.append(idx)
            elif b <= best_bin:
                left_rows.append(idx)
            else:
                right_rows.append(idx)

        if not left_rows or not right_rows:
            return {"leaf": round(leaf_value, 5)}

        return {
            "f": best_feat,
            "t": best_threshold,
            "ml": best_missing_left,
            "l": self._build_tree(
                row_indices=left_rows,
                active_feats=active_feats,
                binned_cols=binned_cols,
                thresholds_per_feat=thresholds_per_feat,
                grads=grads,
                hess=hess,
                depth=depth + 1,
            ),
            "r": self._build_tree(
                row_indices=right_rows,
                active_feats=active_feats,
                binned_cols=binned_cols,
                thresholds_per_feat=thresholds_per_feat,
                grads=grads,
                hess=hess,
                depth=depth + 1,
            ),
        }

    @staticmethod
    def _predict_tree(node: dict[str, Any], features: list[float | None]) -> float:
        curr = node
        while "leaf" not in curr:
            val = features[curr["f"]]
            if val is None:
                go_left = curr.get("ml", True)
            else:
                go_left = val <= curr["t"]
            curr = curr["l"] if go_left else curr["r"]
        return float(curr["leaf"])

    def predict_raw_residual_from_features(self, features: list[float | None]) -> float:
        pred = self.base_score
        lr = self.learning_rate
        for tree in self.trees:
            pred += lr * self._predict_tree(tree, features)
        # Guardrail clamp: +/- 20m max adjustment over live OBA baseline.
        return max(-480.0, min(1200.0, pred))

    def predict_record(self, record: dict[str, Any]) -> dict[str, Any]:
        """Predict residual seconds and causal physical empirical arrival timestamp."""
        features = extract_eta_features(record, segment_prior=self.segment_prior)
        raw_residual = self.predict_raw_residual_from_features(features)

        observed_dt = _to_utc_datetime(record.get("observed_at"))
        oba_pred_dt = _to_utc_datetime(
            record.get("oba_predicted_arrival") or record.get("predicted_arrival")
        )
        stops_away = features[2]
        oba_remaining = features[3]
        telemetry_age = features[9]

        # Smooth zero-horizon boundary convergence: when a train has fresh telemetry (<= 60s)
        # and is under 3 minutes from the platform, smoothly taper multi-stop drift adjustments
        # to 0.0 inside the final 20s boarding window so platform boarding detection never lags.
        tapered_residual = raw_residual
        if oba_remaining is not None and (telemetry_age is None or telemetry_age <= 60.0):
            if oba_remaining <= 20.0 and (stops_away is None or stops_away <= 0.0):
                tapered_residual = 0.0
            elif 0.0 <= oba_remaining < 180.0:
                taper = max(0.0, (oba_remaining - 20.0) / 160.0)
                tapered_residual = raw_residual * taper

        applied_residual = tapered_residual
        empirical_dt: datetime | None = None
        if oba_pred_dt is not None:
            candidate_epoch = oba_pred_dt.timestamp() + tapered_residual
            # Causal physical travel-time floor when train is still upstream (`stops_away >= 1`).
            if observed_dt is not None and stops_away is not None and stops_away >= 1.0:
                min_travel_sec = max(25.0, min(stops_away, 25.0) * 35.0)
                floor_epoch = observed_dt.timestamp() + min_travel_sec
                if candidate_epoch < floor_epoch:
                    candidate_epoch = floor_epoch
                    applied_residual = candidate_epoch - oba_pred_dt.timestamp()
            empirical_dt = datetime.fromtimestamp(candidate_epoch, tz=timezone.utc)

        return {
            "model_version": self.model_version,
            "predicted_residual_seconds": round(applied_residual, 2),
            "raw_residual_seconds": round(raw_residual, 2),
            "oba_predicted_arrival": oba_pred_dt,
            "empirical_predicted_arrival": empirical_dt,
        }

    def feature_importances(self) -> dict[str, float]:
        """Normalized total split gain per feature name."""
        total = sum(self._feature_gains)
        if total <= 0:
            return {name: 0.0 for name in self.feature_names}
        pairs = {
            name: round(self._feature_gains[i] / total, 4)
            for i, name in enumerate(self.feature_names)
        }
        return dict(sorted(pairs.items(), key=lambda kv: kv[1], reverse=True))

    def to_dict(self) -> dict[str, Any]:
        return {
            "format_version": 1,
            "model_version": self.model_version,
            "feature_names": list(self.feature_names),
            "hyperparameters": {
                "n_estimators": self.n_estimators,
                "learning_rate": self.learning_rate,
                "max_depth": self.max_depth,
                "min_child_samples": self.min_child_samples,
                "l2_reg": self.l2_reg,
                "min_split_gain": self.min_split_gain,
                "huber_delta": self.huber_delta,
                "max_bins": self.max_bins,
                "subsample": self.subsample,
                "colsample": self.colsample,
                "early_stopping_rounds": self.early_stopping_rounds,
                "random_seed": self.random_seed,
            },
            "base_score": self.base_score,
            "feature_gains": [round(g, 4) for g in self._feature_gains],
            "training_metadata": self.training_metadata,
            "segment_prior": self.segment_prior.to_dict(),
            "trees": self.trees,
        }

    @classmethod
    def from_dict(cls, payload: dict[str, Any]) -> "GBDTResidualModel":
        hp = payload.get("hyperparameters") or {}
        model = cls(
            model_version=str(payload.get("model_version") or "gbdt_v1"),
            n_estimators=int(hp.get("n_estimators", 120)),
            learning_rate=float(hp.get("learning_rate", 0.07)),
            max_depth=int(hp.get("max_depth", 4)),
            min_child_samples=int(hp.get("min_child_samples", 20)),
            l2_reg=float(hp.get("l2_reg", 5.0)),
            min_split_gain=float(hp.get("min_split_gain", 1.0)),
            huber_delta=float(hp.get("huber_delta", 90.0)),
            max_bins=int(hp.get("max_bins", 48)),
            subsample=float(hp.get("subsample", 0.85)),
            colsample=float(hp.get("colsample", 0.85)),
            early_stopping_rounds=int(hp.get("early_stopping_rounds", 15)),
            random_seed=int(hp.get("random_seed", 42)),
            segment_prior=SegmentDriftPrior.from_dict(payload.get("segment_prior")),
        )
        model.base_score = float(payload.get("base_score", 0.0))
        model.trees = list(payload.get("trees") or [])
        raw_gains = payload.get("feature_gains") or []
        if len(raw_gains) == len(model.feature_names):
            model._feature_gains = [float(g) for g in raw_gains]
        model.training_metadata = dict(payload.get("training_metadata") or {})
        return model


def chronological_split_by_date(
    records: list[dict[str, Any]],
    train_frac: float = 0.70,
    val_frac: float = 0.15,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    """Split trajectory observations strictly by chronological `service_date` (zero trip leakage)."""
    if not records:
        return [], [], []

    def _date_key(rec: dict[str, Any]) -> str:
        sd = rec.get("service_date")
        if hasattr(sd, "isoformat"):
            return sd.isoformat()
        if sd:
            return str(sd)
        dt = _to_utc_datetime(rec.get("observed_at"))
        return dt.astimezone(PACIFIC).date().isoformat() if dt else "1970-01-01"

    unique_dates = sorted({_date_key(r) for r in records})
    if len(unique_dates) >= 4:
        n_dates = len(unique_dates)
        n_train = max(1, int(round(n_dates * train_frac)))
        n_val = max(1, int(round(n_dates * val_frac)))
        if n_train + n_val >= n_dates:
            n_train = max(1, n_dates - 2)
            n_val = 1
        train_dates = set(unique_dates[:n_train])
        val_dates = set(unique_dates[n_train : n_train + n_val])
        train = [r for r in records if _date_key(r) in train_dates]
        val = [r for r in records if _date_key(r) in val_dates]
        test = [
            r for r in records if _date_key(r) not in train_dates and _date_key(r) not in val_dates
        ]
        return train, val, test

    # Fallback when fewer than 4 distinct service dates have been collected so far:
    # sort chronologically by `observed_at` while grouping entire `(service_date, trip_id)` together.
    trip_first_seen: dict[tuple[str, str], float] = {}
    for r in records:
        key = (_date_key(r), str(r.get("trip_id") or ""))
        dt = _to_utc_datetime(r.get("observed_at"))
        ts = dt.timestamp() if dt else 0.0
        if key not in trip_first_seen or ts < trip_first_seen[key]:
            trip_first_seen[key] = ts

    ordered_trips = [k for k, _ in sorted(trip_first_seen.items(), key=lambda kv: kv[1])]
    n_t = len(ordered_trips)
    if n_t < 3:
        return list(records), [], []
    i_train = max(1, int(round(n_t * train_frac)))
    i_val = max(1, int(round(n_t * val_frac)))
    if i_train + i_val >= n_t:
        i_train = max(1, n_t - 2)
        i_val = 1
    train_trips = set(ordered_trips[:i_train])
    val_trips = set(ordered_trips[i_train : i_train + i_val])

    train, val, test = [], [], []
    for r in records:
        key = (_date_key(r), str(r.get("trip_id") or ""))
        if key in train_trips:
            train.append(r)
        elif key in val_trips:
            val.append(r)
        else:
            test.append(r)
    return train, val, test


def horizon_bucket_minutes(remaining_seconds: float | None) -> int | None:
    """Bucket actual remaining horizon into `{2, 5, 10, 15, 20}` minutes matching Gold marts."""
    if remaining_seconds is None:
        return None
    mins = remaining_seconds / 60.0
    if 0.5 <= mins < 3.5:
        return 2
    if 3.5 <= mins < 7.5:
        return 5
    if 7.5 <= mins < 12.5:
        return 10
    if 12.5 <= mins < 18.5:
        return 15
    if 18.5 <= mins <= 30.0:
        return 20
    return None


def _percentile(sorted_vals: list[float], pct: float) -> float:
    if not sorted_vals:
        return 0.0
    idx = (len(sorted_vals) - 1) * (pct / 100.0)
    lo = int(math.floor(idx))
    hi = int(math.ceil(idx))
    if lo == hi:
        return sorted_vals[lo]
    w = idx - lo
    return sorted_vals[lo] * (1.0 - w) + sorted_vals[hi] * w


@dataclass
class EtaBacktestSlice:
    split_name: str
    route_id: str
    horizon_minutes_bucket: int  # 0 = ALL horizons combined
    sample_count: int
    oba_mae_seconds: float
    gbdt_mae_seconds: float
    mae_improvement_pct: float
    oba_p50_abs_error_seconds: float
    gbdt_p50_abs_error_seconds: float
    oba_p90_abs_error_seconds: float
    gbdt_p90_abs_error_seconds: float
    oba_within_60s_rate: float
    gbdt_within_60s_rate: float
    oba_optimistic_early_rate: float
    gbdt_optimistic_early_rate: float

    def to_bq_row(self, model_version: str, evaluated_at_iso: str) -> dict[str, Any]:
        return {
            "evaluated_at": evaluated_at_iso,
            "model_version": model_version,
            "split_name": self.split_name,
            "route_id": self.route_id,
            "horizon_minutes_bucket": self.horizon_minutes_bucket,
            "sample_count": self.sample_count,
            "oba_mae_seconds": round(self.oba_mae_seconds, 3),
            "gbdt_mae_seconds": round(self.gbdt_mae_seconds, 3),
            "mae_improvement_pct": round(self.mae_improvement_pct, 3),
            "oba_p50_abs_error_seconds": round(self.oba_p50_abs_error_seconds, 3),
            "gbdt_p50_abs_error_seconds": round(self.gbdt_p50_abs_error_seconds, 3),
            "oba_p90_abs_error_seconds": round(self.oba_p90_abs_error_seconds, 3),
            "gbdt_p90_abs_error_seconds": round(self.gbdt_p90_abs_error_seconds, 3),
            "oba_within_60s_rate": round(self.oba_within_60s_rate, 4),
            "gbdt_within_60s_rate": round(self.gbdt_within_60s_rate, 4),
            "oba_optimistic_early_rate": round(self.oba_optimistic_early_rate, 4),
            "gbdt_optimistic_early_rate": round(self.gbdt_optimistic_early_rate, 4),
        }


def evaluate_eta_predictions(
    model: GBDTResidualModel,
    records: list[dict[str, Any]],
    split_name: str = "test",
) -> list[EtaBacktestSlice]:
    """Evaluate GBDT empirical ETAs vs raw OneBusAway predictions across routes and horizons."""
    # Group pairs of `(signed_oba_lag_sec, signed_gbdt_lag_sec)` where positive means train
    # arrived LATER than predicted (i.e. prediction was optimistically early!).
    grouped: dict[tuple[str, int], list[tuple[float, float]]] = {}

    for rec in records:
        y_true = _safe_float(rec.get("y_residual_seconds"))
        if y_true is None:
            continue
        pred_info = model.predict_record(rec)
        y_hat = float(pred_info["predicted_residual_seconds"])

        # Realized lag vs prediction:
        #   oba_lag  = t_actual - t_oba       = y_true
        #   gbdt_lag = t_actual - t_empirical = y_true - y_hat
        oba_lag = y_true
        gbdt_lag = y_true - y_hat

        observed_dt = _to_utc_datetime(rec.get("observed_at"))
        actual_dt = _to_utc_datetime(rec.get("actual_arrival"))
        oba_dt = _to_utc_datetime(rec.get("oba_predicted_arrival") or rec.get("predicted_arrival"))
        if actual_dt is None and oba_dt is not None:
            actual_dt = datetime.fromtimestamp(oba_dt.timestamp() + y_true, tz=timezone.utc)
        rem_sec = (
            (actual_dt - observed_dt).total_seconds()
            if (actual_dt is not None and observed_dt is not None)
            else _safe_float(rec.get("oba_remaining_sec"))
        )
        bucket = horizon_bucket_minutes(rem_sec)
        route_id = normalize_route_id(rec.get("route_id"))

        keys = [("ALL", 0), (route_id, 0)]
        if bucket is not None:
            keys.append(("ALL", bucket))
            keys.append((route_id, bucket))
        for k in keys:
            grouped.setdefault(k, []).append((oba_lag, gbdt_lag))

    slices: list[EtaBacktestSlice] = []
    for (route_id, bucket), pairs in sorted(
        grouped.items(), key=lambda kv: (0 if kv[0][0] == "ALL" else 1, kv[0][0], kv[0][1])
    ):
        n = len(pairs)
        if n == 0:
            continue
        oba_abs = sorted(abs(p[0]) for p in pairs)
        gbdt_abs = sorted(abs(p[1]) for p in pairs)
        oba_mae = sum(oba_abs) / n
        gbdt_mae = sum(gbdt_abs) / n
        imp_pct = ((oba_mae - gbdt_mae) / oba_mae * 100.0) if oba_mae > 1e-6 else 0.0

        # Optimistic early = prediction promised train > 45s BEFORE it actually arrived (lag > +45s).
        oba_opt = sum(1 for p in pairs if p[0] > 45.0) / n
        gbdt_opt = sum(1 for p in pairs if p[1] > 45.0) / n

        slices.append(
            EtaBacktestSlice(
                split_name=split_name,
                route_id=route_id,
                horizon_minutes_bucket=bucket,
                sample_count=n,
                oba_mae_seconds=oba_mae,
                gbdt_mae_seconds=gbdt_mae,
                mae_improvement_pct=imp_pct,
                oba_p50_abs_error_seconds=_percentile(oba_abs, 50.0),
                gbdt_p50_abs_error_seconds=_percentile(gbdt_abs, 50.0),
                oba_p90_abs_error_seconds=_percentile(oba_abs, 90.0),
                gbdt_p90_abs_error_seconds=_percentile(gbdt_abs, 90.0),
                oba_within_60s_rate=sum(1 for e in oba_abs if e <= 60.0) / n,
                gbdt_within_60s_rate=sum(1 for e in gbdt_abs if e <= 60.0) / n,
                oba_optimistic_early_rate=oba_opt,
                gbdt_optimistic_early_rate=gbdt_opt,
            )
        )
    return slices


def build_eta_training_examples_sql(
    dataset_ref: str,
    lookback_days: int = 60,
    max_samples: int | None = None,
) -> str:
    """Return fast, zero-leakage BigQuery SQL extracting multi-stop trajectory examples.

    Performance architecture:
      - Zero correlated subqueries and zero disjunctive (`OR`) inequality joins:
        1. `lead_train_headway_sec` is computed via a single `LAG(...)` window pass on
           `silver_stop_arrivals` hash-equi-joined on `(service_date, trip_id, stop_id)` with
           strictly causal guard `prev_train_arrival_ts <= o.observed_at`.
        2. `has_active_alert` expands per-day alerts into 5-minute hash buckets and uses pure
           hash equi-joins on `(active_date, bucket_5m, route_id)` and `(active_date, bucket_5m, stop_id)`.
      - Stratified 3-minute horizon deduplication per `(service_date, trip_id, target_stop_id, horizon_slot)`
        conditioned strictly on causal `oba_predicted_arrival - observed_at` (never on realized outcome),
        plus optional deterministic `FARM_FINGERPRINT` sampling (`max_samples`) so Python REST downloads
        complete in seconds.
    """
    obs_tbl = f"{dataset_ref}.{elt_pipeline.SILVER_OBS_TABLE}"
    arr_tbl = f"{dataset_ref}.{elt_pipeline.SILVER_ARRIVALS_TABLE}"
    alerts_tbl = f"{dataset_ref}.{elt_pipeline.SILVER_ALERTS_TABLE}"
    feed_tbl = f"{dataset_ref}.{gtfs_static.FEED_VERSIONS_TABLE}"
    st_tbl = f"{dataset_ref}.{gtfs_static.STOP_TIMES_TABLE}"
    stops_tbl = f"{dataset_ref}.{gtfs_static.STOPS_TABLE}"

    limit_clause = ""
    if max_samples is not None and int(max_samples) > 0:
        limit_clause = f"""
    ORDER BY FARM_FINGERPRINT(
      CONCAT(CAST(service_date AS STRING), '|', trip_id, '|', target_stop_id, '|', CAST(observed_at AS STRING))
    )
    LIMIT {int(max_samples)}"""

    return f"""
    WITH current_feed AS (
      SELECT feed_version_id
      FROM `{feed_tbl}`
      WHERE is_current = TRUE
      ORDER BY activated_at DESC
      LIMIT 1
    ),
    gtfs_seq AS (
      SELECT st.trip_id, st.stop_id, MIN(st.stop_sequence) AS stop_sequence
      FROM `{st_tbl}` st
      INNER JOIN current_feed cf ON cf.feed_version_id = st.feed_version_id
      GROUP BY st.trip_id, st.stop_id
    ),
    gtfs_stops AS (
      SELECT s.stop_id, ANY_VALUE(s.lat) AS lat, ANY_VALUE(s.lon) AS lon
      FROM `{stops_tbl}` s
      INNER JOIN current_feed cf ON cf.feed_version_id = s.feed_version_id
      GROUP BY s.stop_id
    ),
    arrivals_with_prev AS (
      SELECT
        service_date,
        trip_id,
        stop_id,
        stop_name,
        route_id,
        scheduled_arrival,
        predicted_arrival,
        observed_at,
        LAG(COALESCE(predicted_arrival, observed_at)) OVER (
          PARTITION BY service_date, route_id, stop_id
          ORDER BY COALESCE(predicted_arrival, observed_at)
        ) AS prev_train_arrival_ts
      FROM `{arr_tbl}`
      WHERE service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(lookback_days)} DAY)
        AND scheduled_arrival IS NOT NULL
        AND predicted_arrival IS NOT NULL
    ),
    alert_buckets AS (
      SELECT
        al.active_date,
        bucket_5m,
        al.affected_route_ids,
        al.affected_stop_ids
      FROM `{alerts_tbl}` al,
      UNNEST(
        GENERATE_TIMESTAMP_ARRAY(
          TIMESTAMP_SECONDS(300 * DIV(UNIX_SECONDS(al.first_seen_at), 300)),
          TIMESTAMP_SECONDS(
            300 * DIV(
              UNIX_SECONDS(
                LEAST(
                  TIMESTAMP_ADD(GREATEST(al.last_seen_at, al.first_seen_at), INTERVAL 5 MINUTE),
                  TIMESTAMP_ADD(al.first_seen_at, INTERVAL 30 HOUR)
                )
              ),
              300
            )
          ),
          INTERVAL 5 MINUTE
        )
      ) AS bucket_5m
      WHERE al.active_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(lookback_days)} DAY)
    ),
    route_alert_buckets AS (
      SELECT DISTINCT active_date, bucket_5m, route_id
      FROM alert_buckets,
      UNNEST(affected_route_ids) AS route_id
      WHERE route_id IS NOT NULL
    ),
    stop_alert_buckets AS (
      SELECT DISTINCT active_date, bucket_5m, stop_id
      FROM alert_buckets,
      UNNEST(affected_stop_ids) AS stop_id
      WHERE stop_id IS NOT NULL
    ),
    obs_enriched AS (
      SELECT
        o.*,
        TIMESTAMP_SECONDS(300 * DIV(UNIX_SECONDS(o.observed_at), 300)) AS bucket_5m,
        o.schedule_deviation_seconds - LAG(o.schedule_deviation_seconds) OVER (
          PARTITION BY o.service_date, o.trip_id
          ORDER BY o.observed_at
        ) AS deviation_momentum_sec
      FROM `{obs_tbl}` o
      WHERE o.service_date >= DATE_SUB(CURRENT_DATE('America/Los_Angeles'), INTERVAL {int(lookback_days)} DAY)
        AND o.schedule_deviation_seconds IS NOT NULL
    ),
    obs_with_headway_and_route_alert AS (
      SELECT
        o.*,
        IF(
          curr_arr.prev_train_arrival_ts IS NOT NULL
          AND curr_arr.prev_train_arrival_ts <= o.observed_at,
          TIMESTAMP_DIFF(o.observed_at, curr_arr.prev_train_arrival_ts, SECOND),
          NULL
        ) AS lead_train_headway_sec,
        (ra.route_id IS NOT NULL) AS has_route_alert
      FROM obs_enriched o
      LEFT JOIN arrivals_with_prev curr_arr
        ON curr_arr.service_date = o.service_date
       AND curr_arr.trip_id = o.trip_id
       AND curr_arr.stop_id = o.stop_id
      LEFT JOIN route_alert_buckets ra
        ON ra.active_date = o.service_date
       AND ra.bucket_5m = o.bucket_5m
       AND ra.route_id = o.route_id
    ),
    trajectory_pairs AS (
      SELECT
        o.service_date,
        o.observed_at,
        o.route_id,
        o.route_name,
        o.trip_id,
        o.direction_id,
        o.headsign,
        o.vehicle_id,
        o.stop_id AS current_stop_id,
        a.stop_id AS target_stop_id,
        a.stop_name AS target_stop_name,
        COALESCE(
          seq_targ.stop_sequence - seq_curr.stop_sequence,
          GREATEST(0, CAST(ROUND(TIMESTAMP_DIFF(a.scheduled_arrival, o.scheduled_arrival, SECOND) / 150.0) AS INT64))
        ) AS stops_away,
        a.scheduled_arrival,
        TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND) AS oba_predicted_arrival,
        a.predicted_arrival AS actual_arrival,
        o.schedule_deviation_seconds AS current_schedule_deviation_sec,
        o.deviation_momentum_sec,
        o.next_stop_offset_seconds AS next_stop_offset_sec,
        o.closest_stop_offset_seconds AS closest_stop_offset_sec,
        TIMESTAMP_DIFF(
          o.observed_at,
          COALESCE(o.track_location_updated_at, o.vehicle_updated_at),
          SECOND
        ) AS telemetry_age_sec,
        COALESCE(o.track_lat, o.lat) AS track_lat,
        COALESCE(o.track_lon, o.lon) AS track_lon,
        gs.lat AS target_stop_lat,
        gs.lon AS target_stop_lon,
        o.lead_train_headway_sec,
        (o.has_route_alert OR sa.stop_id IS NOT NULL) AS has_active_alert,
        TIMESTAMP_DIFF(
          a.predicted_arrival,
          TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND),
          SECOND
        ) AS y_residual_seconds
      FROM obs_with_headway_and_route_alert o
      INNER JOIN arrivals_with_prev a
        ON a.service_date = o.service_date
       AND a.trip_id = o.trip_id
      LEFT JOIN stop_alert_buckets sa
        ON sa.active_date = o.service_date
       AND sa.bucket_5m = o.bucket_5m
       AND sa.stop_id = a.stop_id
      LEFT JOIN gtfs_seq seq_curr
        ON seq_curr.trip_id = o.trip_id AND seq_curr.stop_id = o.stop_id
      LEFT JOIN gtfs_seq seq_targ
        ON seq_targ.trip_id = a.trip_id AND seq_targ.stop_id = a.stop_id
      LEFT JOIN gtfs_stops gs
        ON gs.stop_id = a.stop_id
      WHERE o.observed_at < a.observed_at
        AND TIMESTAMP_DIFF(
          TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND),
          o.observed_at,
          SECOND
        ) BETWEEN 30 AND 1800
        AND (seq_targ.stop_sequence IS NULL OR seq_curr.stop_sequence IS NULL OR seq_targ.stop_sequence >= seq_curr.stop_sequence)
        AND ABS(
          TIMESTAMP_DIFF(
            a.predicted_arrival,
            TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND),
            SECOND
          )
        ) < 1800
      QUALIFY ROW_NUMBER() OVER (
        PARTITION BY
          o.service_date,
          o.trip_id,
          a.stop_id,
          DIV(
            TIMESTAMP_DIFF(
              TIMESTAMP_ADD(a.scheduled_arrival, INTERVAL o.schedule_deviation_seconds SECOND),
              o.observed_at,
              SECOND
            ),
            180
          )
        ORDER BY FARM_FINGERPRINT(CONCAT(CAST(o.observed_at AS STRING), '|', a.stop_id))
      ) = 1
    )
    SELECT *
    FROM trajectory_pairs{limit_clause}
    """


def build_bqml_boosted_tree_sql(dataset_ref: str, lookback_days: int = 60) -> str:
    """Return optional native BigQuery ML `BOOSTED_TREE_REGRESSOR` DDL for in-warehouse benchmarking."""
    model_ref = f"{dataset_ref}.bqml_eta_residual_gbdt"
    training_query = build_eta_training_examples_sql(dataset_ref, lookback_days=lookback_days)
    return f"""
    CREATE OR REPLACE MODEL `{model_ref}`
    OPTIONS (
      model_type = 'BOOSTED_TREE_REGRESSOR',
      input_label_cols = ['y_residual_seconds'],
      data_split_method = 'SEQ',
      data_split_col = 'observed_at',
      data_split_eval_fraction = 0.2,
      max_iterations = 120,
      learn_rate = 0.07,
      max_tree_depth = 4,
      subsample = 0.85,
      colsample_bytree = 0.85,
      l2_reg = 5.0,
      early_stop = TRUE
    ) AS
    SELECT
      observed_at,
      route_id,
      COALESCE(direction_id, '0') AS direction_id,
      current_stop_id,
      target_stop_id,
      stops_away,
      TIMESTAMP_DIFF(oba_predicted_arrival, observed_at, SECOND) AS oba_remaining_sec,
      TIMESTAMP_DIFF(scheduled_arrival, observed_at, SECOND) AS scheduled_remaining_sec,
      current_schedule_deviation_sec,
      deviation_momentum_sec,
      next_stop_offset_sec,
      closest_stop_offset_sec,
      telemetry_age_sec,
      lead_train_headway_sec,
      EXTRACT(HOUR FROM DATETIME(observed_at, 'America/Los_Angeles')) AS hour_pt,
      EXTRACT(DAYOFWEEK FROM DATETIME(observed_at, 'America/Los_Angeles')) IN (1, 7) AS is_weekend,
      has_active_alert,
      y_residual_seconds
    FROM ({training_query});
    """
