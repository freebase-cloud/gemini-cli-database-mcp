# Examples

## settings.json

The `mcpServers` block Gemini CLI reads. Merge it into `~/.gemini/settings.json` (all directories)
or `.gemini/settings.json` (this project only). The key is `httpUrl` — see the transport table in
the main README before you change it to anything else.

If you would rather not hand-edit:

```bash
gemini mcp add --transport http sky https://freebase.cloud/api/mcp/YOUR_TOKEN
gemini mcp list
```

Then start a session and type `/mcp`. Four tools under `sky` means you are done.

## probe-mcp.sh

Curl plus jq, nothing else. Two modes.

```bash
export FREEBASE_MCP_URL="https://freebase.cloud/api/mcp/YOUR_TOKEN"
chmod +x examples/probe-mcp.sh

# handshake and list tools
./examples/probe-mcp.sh

# handshake, then run one statement through <connection>_query
./examples/probe-mcp.sh --sql "SELECT count() FROM meteor_events"
```

It prints the server identity, the negotiated protocol revision, the session id if one is issued,
and the tool names. The `--sql` mode is a convenient way to feed statements from
`meteor_events.clickhouse.sql` one at a time without leaving the shell.

Needs curl 7.76 or newer for `--fail-with-body`. If the handshake works here but Gemini reports the
server as disconnected, the endpoint is fine and the settings file is not.

## meteor_events.clickhouse.sql

A meteor radio-detection event store: `MergeTree` partitioned by month and sorted by
`(station, detected_at)`, a `SummingMergeTree` hourly rollup, and a materialized view that keeps
the rollup current as rows arrive.

The seed block generates 40,000 rows server-side with `numbers()` and `cityHash64`, so there is no
file to upload and no import step — one statement and the table is populated with three days of
plausible traffic across six stations.

The queries afterwards are deliberately ClickHouse-flavoured rather than portable SQL:

1. hourly counts per station with `ORDER BY ... WITH FILL`, so silent hours appear as gaps closed
   rather than missing rows
2. duration distribution per shower using `quantile(0.5)` and `quantile(0.99)`
3. an outlier hunt built from `groupArray`, `arrayReduce('median', ...)` and `arrayFilter`
4. the same aggregate read from the rollup table instead of the raw events, for comparison
5. a row count and time range, handy as a `--sql` argument to check the load worked

Run them one at a time. Statements 1 and 3 are the interesting ones to hand to Gemini afterwards —
ask it to explain why the rollup answer in query 4 matches query 1 and costs less.
