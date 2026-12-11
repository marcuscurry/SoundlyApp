declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "bronze_oba_raw_batches",
  description: "Immutable 1-minute raw OneBusAway Link 1 Line & 2 Line JSON envelopes archived to GCS Bronze."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_gtfs_feed_versions",
  description: "Activated Sound Transit static GTFS feed version metadata."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_gtfs_stop_times",
  description: "Normalized agency-40 static GTFS stop sequences and arrival offsets."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_gtfs_stops",
  description: "Normalized agency-40 static GTFS station coordinates."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_service_alerts",
  description: "Deduplicated Sound Transit service alert lifecycles."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_eta_shadow_predictions",
  description: "Live shadow-mode GBDT empirical ETA predictions logged alongside OneBusAway baselines."
});

declare({
  database: "soundly-prod-515523",
  schema: "soundly_transit_usw1",
  name: "silver_rider_arrival_feedback",
  description: "Privacy-hashed rider Watched-Train arrival accuracy ratings synced from Firestore."
});
