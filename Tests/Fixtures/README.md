Hand-written request/response fixtures for the six Immich endpoints the app calls (Immich 3.2.x
shapes). `FixtureTests` decodes each one with the app's own decoder, so a DTO that drifts from the
documented shape fails a test rather than a sync. No real server data, ids or photos are in here.
