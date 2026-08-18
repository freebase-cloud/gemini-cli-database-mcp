-- Needs a freebase.cloud account (free, no card): https://freebase.cloud
-- Meteor radio-detection event store.
--
-- Amateur radio stations listening for reflections off ionised meteor trails.
-- Each detection is one narrow row; the questions are always aggregate and
-- always over time, which is what MergeTree is built for.
--
-- Run the statements through the MCP tools:
--   ./examples/probe-mcp.sh --sql "$(cat statement)"
-- or paste them into a Gemini CLI session and let sky_query / sky_store run them.
-- ClickHouse on freebase.cloud is reached over HTTP and MCP.

-- ------------------------------------------------------------------ schema

CREATE TABLE IF NOT EXISTS meteor_events
(
    detected_at   DateTime64(3, 'UTC'),
    station       LowCardinality(String),   -- six stations, ideal for LowCardinality
    frequency_hz  UInt32,
    duration_ms   UInt32,
    peak_snr_db   Float32,
    head_echo     UInt8,                    -- 1 when a head echo was present
    shower        LowCardinality(String),   -- 'PER', 'GEM', 'ORI', 'SPO' for sporadic
    az_deg        Float32,
    el_deg        Float32
)
ENGINE = MergeTree
PARTITION BY toYYYYMM(detected_at)
ORDER BY (station, detected_at)
TTL toDateTime(detected_at) + INTERVAL 24 MONTH;

-- Hourly rollup, maintained incrementally by a materialized view.
CREATE TABLE IF NOT EXISTS meteor_hourly
(
    hour          DateTime('UTC'),
    station       LowCardinality(String),
    shower        LowCardinality(String),
    events        UInt64,
    total_ms      UInt64
)
ENGINE = SummingMergeTree((events, total_ms))
ORDER BY (station, shower, hour);

CREATE MATERIALIZED VIEW IF NOT EXISTS meteor_hourly_mv TO meteor_hourly AS
SELECT
    toStartOfHour(toDateTime(detected_at)) AS hour,
    station,
    shower,
    count()          AS events,
    sum(duration_ms) AS total_ms
FROM meteor_events
GROUP BY hour, station, shower;

-- ------------------------------------------------------------------ seed

-- Synthetic but plausible: a Perseid-weighted burst over three days across six
-- stations, generated server-side so there is nothing to upload.
INSERT INTO meteor_events
SELECT
    now64(3) - toIntervalSecond((number * 259) % 259200)                             AS detected_at,
    ['G4ZQR','OZ9TX','SM7ABC','EA3HKY','IK1WLR','PA0DEV'][1 + (number % 6)]         AS station,
    143050000 + (number % 6) * 1000                                                 AS frequency_hz,
    40 + (cityHash64(number) % 2400)                                                AS duration_ms,
    6.0 + (cityHash64(number, 'snr') % 280) / 10.0                                  AS peak_snr_db,
    if(cityHash64(number, 'head') % 9 = 0, 1, 0)                                     AS head_echo,
    ['PER','PER','PER','SPO','SPO','GEM','ORI'][1 + (cityHash64(number, 's') % 7)]  AS shower,
    (cityHash64(number, 'az') % 3600) / 10.0                                        AS az_deg,
    5.0 + (cityHash64(number, 'el') % 800) / 10.0                                   AS el_deg
FROM numbers(40000);

-- ------------------------------------------------------------------ queries

-- 1. Hourly counts per station, gaps closed with WITH FILL so a silent hour
--    reads as zero rather than vanishing from the series.
SELECT
    toStartOfHour(toDateTime(detected_at)) AS hour,
    station,
    count() AS events
FROM meteor_events
WHERE detected_at >= now() - INTERVAL 2 DAY
GROUP BY hour, station
ORDER BY hour WITH FILL STEP toIntervalHour(1), station;

-- 2. Shower composition and duration distribution.
SELECT
    shower,
    count()                                   AS events,
    round(avg(duration_ms))                   AS mean_ms,
    round(quantile(0.5)(duration_ms))         AS median_ms,
    round(quantile(0.99)(duration_ms))        AS p99_ms,
    round(max(peak_snr_db), 1)                AS best_snr_db,
    round(100 * avg(head_echo), 2)            AS head_echo_pct
FROM meteor_events
GROUP BY shower
ORDER BY events DESC;

-- 3. Which station is the outlier in any given hour? Compares each station
--    against the median of the others using groupArray + arrayFilter.
WITH hourly AS (
    SELECT toStartOfHour(toDateTime(detected_at)) AS hour, station, count() AS events
    FROM meteor_events
    WHERE detected_at >= now() - INTERVAL 2 DAY
    GROUP BY hour, station
)
SELECT
    hour,
    groupArray((station, events))                              AS per_station,
    arrayReduce('median', groupArray(events))                  AS median_events,
    arrayFilter(
        (pair) -> pair.2 > 2 * arrayReduce('median', groupArray(events)),
        groupArray((station, events))
    )                                                          AS outliers
FROM hourly
GROUP BY hour
HAVING length(outliers) > 0
ORDER BY hour;

-- 4. Read the rollup instead of the raw table. Same answer, far less work.
SELECT station, shower, sum(events) AS events, round(sum(total_ms) / 1000) AS total_s
FROM meteor_hourly
WHERE hour >= now() - INTERVAL 2 DAY
GROUP BY station, shower
ORDER BY events DESC
LIMIT 20;

-- 5. Sanity check for the probe script.
SELECT count() AS rows, min(detected_at) AS first_seen, max(detected_at) AS last_seen
FROM meteor_events;
