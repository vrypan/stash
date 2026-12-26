# Examples

## Cache a heavy JSON fetch and build multiple views

This example uses the public USGS earthquake GeoJSON feed for magnitude 2.5+
earthquakes in the past 30 days:

```text
https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/2.5_month.geojson
```

It shows how to:
- fetch a large JSON payload once
- stash the raw response
- transform it with `jq`
- stash the reduced dataset
- create two different views from the stashed data without re-running `curl`

### 1. Fetch the raw feed and stash it

```bash
curl -s \
  'https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/2.5_month.geojson' \
  | stash -a source=usgs-earthquakes -a stage=raw
```

This creates a stash entry containing the full GeoJSON response.

If you want to confirm that it was saved:

```bash
stash ls -l -a +source -a +stage
```

### 2. Transform the raw feed and stash the reduced dataset

```bash
stash cat @1 \
  | jq '
      {
        generated: .metadata.generated,
        count: .metadata.count,
        earthquakes: [
          .features[]
          | {
              time: .properties.time,
              magnitude: .properties.mag,
              place: .properties.place,
              tsunami: .properties.tsunami,
              url: .properties.url
            }
        ]
      }
    ' \
  | stash -a source=usgs-earthquakes -a stage=reduced
```

Now you have two related entries:
- `@2` is the raw USGS feed
- `@1` is the reduced dataset

The expensive network fetch happened only once.

### 3. Create a table view from the reduced dataset

```bash
stash cat @1 \
  | jq -r '
      .earthquakes[]
      | [
          (.magnitude | tostring),
          (.time / 1000 | strftime("%Y-%m-%d %H:%M:%S")),
          .tsunami,
          .place
        ]
      | @tsv
    '
```

This produces a TSV table with:
- magnitude
- UTC time
- tsunami flag
- place

If you want headers too:

```bash
{
  printf 'mag\ttime_utc\ttsunami\tplace\n'
  stash cat @1 \
    | jq -r '
        .earthquakes[]
        | [
            (.magnitude | tostring),
            (.time / 1000 | strftime("%Y-%m-%d %H:%M:%S")),
            .tsunami,
            .place
          ]
        | @tsv
      '
} | column -t -s $'\t'
```

### 4. Create an Alaska-only table from the same reduced dataset

```bash
{
  printf 'mag\ttime_utc\ttsunami\tplace\n'
  stash cat @1 \
    | jq -r '
        .earthquakes[]
        | select(.place | test("Alaska"; "i"))
        | [
            (.magnitude | tostring),
            (.time / 1000 | strftime("%Y-%m-%d %H:%M:%S")),
            .tsunami,
            .place
          ]
        | @tsv
      '
} | column -t -s $'\t'
```

This gives you a second view, filtered to earthquakes whose `place` mentions
Alaska, without touching the network again.

### 5. After a few minutes, check whether new earthquakes were registered

Fetch the feed again and stash a new raw snapshot:

```bash
curl -s \
  'https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/2.5_month.geojson' \
  | stash -a source=usgs-earthquakes -a stage=raw
```

Transform that new raw snapshot into the same reduced shape and stash it too:

```bash
stash cat @1 \
  | jq '
      {
        generated: .metadata.generated,
        count: .metadata.count,
        earthquakes: [
          .features[]
          | {
              time: .properties.time,
              magnitude: .properties.mag,
              place: .properties.place,
              tsunami: .properties.tsunami,
              url: .properties.url
            }
        ]
      }
    ' \
  | stash -a source=usgs-earthquakes -a stage=reduced
```

At this point:
- `@1` is the new reduced snapshot
- `@2` is the new raw snapshot
- `@3` is the previous reduced snapshot
- `@4` is the previous raw snapshot

If you have stashed other data in the meantime, use `stash ls -l` to find the ids of the entries
you are interested in, and use them in place of `@1`, `@3`.

```bash
# example
stash ls -l -a +source -a +stage

g5xa4znm  412.0K  Apr  1 13:35  *  usgs-earthquakes  reduced  {"generated":1775039740000,"count":...
4p0rgpda    1.3M  Apr  1 13:35  *  usgs-earthquakes  raw      {"type":"FeatureCollection","meta...
w6sz0cbw  411.3K  Apr  1 13:12  *  usgs-earthquakes  reduced  {"generated":1775038330000,"count":...
6ya0x77f    1.3M  Apr  1 13:11  *  usgs-earthquakes  raw      {"type":"FeatureCollection","meta...
```

Now compare the two reduced snapshots and show only earthquakes that are new in
the latest fetch:

```bash
{
  printf 'mag\ttime_utc\ttsunami\tplace\n'
  jq -nr \
    --slurpfile new <(stash cat @1) \
    --slurpfile old <(stash cat @3) '
      ($old[0].earthquakes | map(.url) | INDEX(.)) as $seen
      | $new[0].earthquakes
      | map(select($seen[.url] | not))
      | .[]
      | [
          (.magnitude | tostring),
          (.time / 1000 | strftime("%Y-%m-%d %H:%M:%S")),
          .tsunami,
          .place
        ]
      | @tsv
    '
} | column -t -s $'\t'
```

This works because the reduced snapshots keep the USGS event `url`, which is a
stable identifier for each earthquake record.

## Compare test and benchmark runs

When a test or benchmark run is expensive, stash its output with a few stable
attributes (`kind`, `phase`, `commit`) so you can inspect or compare runs later
without inventing temporary filenames:

```bash
# Capture a baseline before making changes
zig build test 2>&1 | stash -a kind=test-output -a phase=before
# ... make changes ...
zig build test 2>&1 | stash -a kind=test-output -a phase=after

diff -u <(stash cat @2) <(stash cat @1)
```

For benchmarks, tagging each run with the current Git commit makes it easy to
recover a baseline even when you didn't plan a comparison ahead of time:

```bash
make bench | stash tee -a kind=bench -a commit="$(git rev-parse HEAD)"
```

Find related runs later using attribute filters:

```bash
stash attrs --count
stash ls -a ++kind -a ++commit
stash ls --attrs=list
```

## Recall entries by content with `stash grep`

When you don't remember which entry holds something, search entry contents with
`stash grep`. Attribute filters narrow the search before files are opened, so
tagged entries stay fast to scan:

```bash
stash grep -i "connection timeout" -a kind=test-output
stash grep -l "TODO" | while read id; do stash attr "$id"; done
```

`stash grep` does literal substring matching and exits non-zero when there are
no matches, so it composes cleanly in shell scripts.

## Supersede a labeled entry with `stash push --replace`

When you keep a single "current" entry under a stable label and want to update
it without accumulating stale copies, `stash push --replace` writes the new
content and removes the old entry in one step, carrying its attributes forward:

```bash
# First write
echo "prefers tabs" | stash -a name=prefs -a kind=note

# Later update: inherits name=prefs and kind=note, removes old entry
echo "prefers tabs; 4-wide" | stash push --replace @1
```

Any `-a` flag you pass on the replacement command overrides the inherited value.
