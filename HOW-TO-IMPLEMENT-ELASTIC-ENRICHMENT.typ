#import "@preview/fletcher:0.5.8": diagram, node, edge

#let elastic-yellow = rgb("#FEC514")
#let elastic-blue   = rgb("#0B64A0")
#let code-bg        = rgb("#f6f8fa")
#let note-bg        = rgb("#fff8e1")

#set document(
  title: "How to Implement IP/Network Enrichment in Elasticsearch",
  author: "matthew-hollick/how-to-enrich",
)
#set page(
  paper: "a4",
  margin: (x: 1.6cm, y: 1.8cm),
  header: align(right)[#text(size: 8pt, fill: gray)[how-to-enrich — Elastic IP enrichment guide]],
  footer: context align(center)[#text(size: 8pt, fill: gray)[#counter(page).display()]],
)
#set text(size: 9.5pt, font: "DejaVu Sans")
#set par(justify: false)
#set heading(numbering: "1.1")

#show heading.where(level: 1): it => block(above: 1.4em, below: 0.7em)[
  #text(size: 13pt, fill: elastic-blue)[#it]
]
#show heading.where(level: 2): it => block(above: 1.2em, below: 0.5em)[
  #text(size: 11pt, fill: elastic-blue)[#it]
]
#show raw.where(block: true): it => block(
  fill: code-bg,
  inset: 8pt,
  radius: 3pt,
  width: 100%,
  breakable: false,
  text(size: 8pt)[#it],
)
#show raw.where(block: false): it => box(
  fill: code-bg, outset: (x: 2pt, y: 0pt), radius: 2pt,
)[#text(size: 8.5pt)[#it]]

#let note(body) = block(fill: note-bg, inset: 8pt, radius: 3pt, width: 100%)[
  #text(size: 9pt)[#body]
]

#let box-node = rect.with(stroke: 0.6pt + elastic-blue, radius: 3pt, inset: 5pt)

// extra breathing room around figures
#show figure: it => block(above: 1.6em, below: 1.6em, breakable: false)[#it]
#set figure(gap: 12pt)

// ---------------------------------------------------------------- title
#align(center)[
  #block(above: 1.5em, below: 0.4em)[
    #rect(fill: elastic-yellow, inset: (x: 18pt, y: 6pt), radius: 2pt)[
      #text(size: 10pt, weight: "bold")[HOW-TO GUIDE]
    ]
  ]
  #text(size: 17pt, weight: "bold")[
    How to Implement IP/Network Enrichment\ in Elasticsearch
  ]
  #v(4pt)
  #text(size: 9pt, fill: gray)[
    An instructional guide to implementing versioned enrichment in
    Elasticsearch — Cisco FTD syslog enrichment is the worked example
  ]
]

#v(6pt)

This is a *how-to guide*, not a product document. It teaches the general
technique — adding a versioned enrich policy to an Elastic data stream —
using one complete, working example you can run end to end: *Cisco FTD
syslog → Elastic Agent (cisco_ftd integration) → Elasticsearch → CIDR-based
IP enrichment*. §11 distils the recipe into generic, tool-agnostic steps. Every step maps to a Task target or a file in this
repo, so you can follow along against a rig that is known to work end to end.

#note[
  *Enriched output fields*

  `source.ip` → `source.network.{name, colour, contact, subnet}`

  `destination.ip` → `destination.network.{name, colour, contact, subnet}`

  IPs matching no configured CIDR get
  `*.network.{name, colour, contact, subnet}: "unknown"` via fallback `set`
  processors.
]

#note[
  *Example result*

  A doc whose `source.ip` is `10.0.226.161` comes out carrying
  `source.network = {name: "edge", colour: "orange", contact: "george",
  subnet: "10.0.192.0/18"}`, while `189.39.218.185` →
  `destination.network = {name: "unknown", colour: "unknown",
  contact: "unknown", subnet: "unknown"}`.
]

#figure(
  diagram(
    spacing: (20pt, 16pt),
    node-stroke: 0.6pt + elastic-blue,
    edge-stroke: 0.8pt,
    label-size: 7.5pt,
    node((0, -1.4), [logsim-ftd\ (uvx, host)], name: <gen>),
    node((0, 0), [elastic-agent\ cisco_ftd 3.15.0\ udp/5514], name: <agent>),
    node((2.4, 0), [data stream\ logs-cisco_ftd.log-\*], name: <ds>),
    node((4.8, -1.2), [#"@custom" pipeline\ logs-cisco_ftd.log#"@custom"], name: <cp>),
    node((4.8, 0), [enrich processor\ policy networks-vN\ + "unknown" fallback], name: <ep>),
    node((4.8, 1.2), [enrich-networks-N\ CIDR → name/colour/contact], name: <net>),
    node((0, 1.6), [fleet-server], name: <fs>),
    node((0, 3.0), [kibana\ (Fleet API)], name: <kb>),
    edge(<gen>, <agent>, "->", label: "syslog udp/5514"),
    edge(<agent>, <ds>, "->", label: "bulk index"),
    edge(<ds>, <cp>, "->"),
    edge(<cp>, <ep>, "->"),
    edge(<ep>, <net>, "->", label: "range match\ src/dst ip"),
    edge(<fs>, <agent>, "->", stroke: (dash: "dashed"), label: "Fleet mgmt"),
    edge(<kb>, <fs>, "->", stroke: (dash: "dashed"), label: "bootstrap tasks"),
  ),
  caption: [Ingestion and enrichment architecture. Dotted lines are the Fleet control plane.],
)

= Why this shape

- *Elastic Agent + cisco_ftd integration* does the hard parsing: syslog ingest,
  ECS mapping (`source.ip`, `destination.ip` as real `ip` type), dashboards.
  Don't parse FTD yourself.
- *ECS compliance is the whole point.* The Elastic Common Schema is what makes
  docs interchangeable across the platform — SIEM detection rules, ML jobs,
  and canned dashboards are written against ECS field names, so they fire on
  `source.ip`/`destination.ip` out of the box. Enrichment follows the same
  convention: custom fields live under the closest ECS entity
  (`source.network.*`, `destination.network.*`) rather than in ad-hoc
  top-level fields, so they collide with nothing and read naturally in rules
  and searches.
- *The `@custom` ingest pipeline hook* (`logs-cisco_ftd.log@custom`) runs
  automatically at the end of the integration's pipeline. You add processors
  without touching managed pipeline code — the integration can be upgraded
  without losing your enrichment.
- *The `enrich` processor + versioned policy* is how you update lookup data
  without dropping data: a new policy version (`networks-v2`) gets its own
  source index; the `@custom` pipeline is repointed to it. It's a pipeline
  _update_, not a reindex — in-flight docs keep flowing and `ignore_failure`
  keeps unmatched/erroring docs alive.
- *CIDR matching* uses an `ip_range` field in the enrich source index and a
  `range`-type enrich policy — real network semantics, including containment.

= The enrichment data model

One JSON array per policy version — `enrich/networks-v1.json` in this repo:

```json
[
  { "subnet": "10.0.0.0/18",   "name": "core",   "colour": "green",  "contact": "paul"   },
  { "subnet": "10.0.64.0/18",  "name": "london", "colour": "orange", "contact": "john"   },
  { "subnet": "10.0.128.0/18", "name": "dmz",    "colour": "red",    "contact": "ringo"  },
  { "subnet": "10.0.192.0/18", "name": "edge",   "colour": "orange", "contact": "george" },
  { "subnet": "192.168.1.0/24","name": "lab",    "colour": "orange", "contact": "george" }
]
```

Design notes:

- Ranges here tile `10.0.0.0/16` without overlap, so `max_matches: 1` is
  deterministic. *Overlapping ranges that must take priority (longest-prefix-
  wins semantics) are NOT what enrich does* — all matching docs are returned
  (up to `max_matches`). If you need overlap semantics, model it: make ranges
  non-overlapping, or accept multi-match and read the array.
- IPs that match nothing (e.g. public internet addresses) get a default:
  conditional `set` processors write `*.network.{name,colour,contact,subnet}:
  "unknown"` when the enrich produced no result (see §3.4). A catch-all `0.0.0.0/0` enrich doc is *not* the way
  to do this — range enrich returns _all_ matches, so a catch-all would add a
  second match to every internal IP.

= The API sequence

All calls below are written in *Kibana Dev Tools* console syntax — paste each
block into *Dev Tools → Console* and run it (auth is handled by your Kibana
session). In the Taskfile the same calls are available as documented httpie
targets for automation; the `desc` field states the endpoint verbatim.

== Create the enrich source index

The key decision is the `subnet` field being `ip_range`:

```json
PUT /enrich-networks-1
{
  "mappings": {
    "properties": {
      "subnet":     { "type": "ip_range" },
      "name":    { "type": "keyword"  },
      "colour":  { "type": "keyword"  },
      "contact": { "type": "keyword"  }
    }
  }
}
```

Task equivalent: `task enrich:index-create VERSION=1`

== Load the lookup docs

The task converts `enrich/networks-v1.json` to NDJSON bulk format with
`jq -c '.[] | {index:{}}, .'`. In Dev Tools the equivalent is:

```json
POST /enrich-networks-1/_bulk?refresh=true
{ "index": {} }
{ "subnet": "10.0.0.0/18",    "name": "core",   "colour": "green",  "contact": "paul"   }
{ "index": {} }
{ "subnet": "10.0.64.0/18",   "name": "london", "colour": "orange", "contact": "john"   }
{ "index": {} }
{ "subnet": "10.0.128.0/18",  "name": "dmz",    "colour": "red",    "contact": "ringo"  }
{ "index": {} }
{ "subnet": "10.0.192.0/18",  "name": "edge",   "colour": "orange", "contact": "george" }
{ "index": {} }
{ "subnet": "192.168.1.0/24", "name": "lab",    "colour": "orange", "contact": "george" }
```

Task equivalent: `task enrich:index-fill VERSION=1`

== Define + execute the enrich policy

```json
PUT /_enrich/policy/networks-v1
{
  "range": {
    "indices": "enrich-networks-1",
    "match_field": "subnet",
    "enrich_fields": ["name", "colour", "contact", "subnet"]
  }
}

POST /_enrich/policy/networks-v1/_execute
```

`enrich_fields` are the fields *copied off the matching lookup document* when
the `match_field` hits — i.e. the payload enrichment delivers. The pipeline
(§3.4) decides _where_ they land via its `target_field`: matching
`source.ip` produces `source.network = {name, colour, contact, subnet}`.

`_execute` materialises the hidden `.enrich-networks-vN-*` lookup index the
processor actually reads — *you must re-execute after changing source data*.

Tasks: `task enrich:policy-put VERSION=1`, `task enrich:policy-execute VERSION=1`

== Wire it into the data stream via `@custom`

```json
PUT /_ingest/pipeline/logs-cisco_ftd.log@custom
{
  "processors": [
    { "enrich": { "policy_name": "networks-v1", "field": "source.ip",
        "target_field": "source.network", "max_matches": 1,
        "ignore_failure": true } },
    { "enrich": { "policy_name": "networks-v1", "field": "destination.ip",
        "target_field": "destination.network", "max_matches": 1,
        "ignore_failure": true } },
    { "set": { "field": "source.network.name",    "value": "unknown",
        "if": "ctx.source?.network?.name == null" } },
    { "set": { "field": "source.network.colour",  "value": "unknown",
        "if": "ctx.source?.network?.colour == null" } },
    { "set": { "field": "source.network.contact", "value": "unknown",
        "if": "ctx.source?.network?.contact == null" } },
    { "set": { "field": "source.network.subnet",  "value": "unknown",
        "if": "ctx.source?.network?.subnet == null" } },
    { "set": { "field": "destination.network.name",    "value": "unknown",
        "if": "ctx.destination?.network?.name == null" } },
    { "set": { "field": "destination.network.colour",  "value": "unknown",
        "if": "ctx.destination?.network?.colour == null" } },
    { "set": { "field": "destination.network.contact", "value": "unknown",
        "if": "ctx.destination?.network?.contact == null" } },
    { "set": { "field": "destination.network.subnet",  "value": "unknown",
        "if": "ctx.destination?.network?.subnet == null" } }
  ]
}
```

Two enrich processors, one per ECS field. Each reads `field` (`source.ip` /
`destination.ip`), finds matching docs via the policy, and writes the
policy's `enrich_fields` as an object under `target_field` — so the result is
`source.network.{name, colour, contact, subnet}` and
`destination.network.{name, colour, contact, subnet}`.

`ignore_failure: true` is what keeps
docs flowing when an IP matches nothing or the enrich index is broken —
*this is the "don't drop data" switch*. (`ignore_missing_field` does NOT
exist on the enrich processor — `ignore_failure` covers it.)

The `set` processors then apply the unmatched-IP default: if the enrich
produced no result (public IPs, unconfigured ranges), the doc gets
`name`/`colour`/`contact: "unknown"`. The `if` guards use safe-navigation so
they fire exactly when a field is missing — never overwriting a real match.
(If a partial match should be legal, keep the per-field conditions; if you
want all-or-nothing, condition on `name == null` only.)

Task: `task pipeline:put VERSION=1`

== Before → after: what the pipeline actually does

A real document from the rig — trimmed to the fields that matter:

*Before* (what the cisco_ftd integration produces, ECS-mapped):

```json
{
  "source.ip": "10.0.119.11",
  "source.port": 1512,
  "destination.ip": "189.39.218.185",
  "destination.port": 53,
  "event.action": "connection-started",
  "cisco.ftd": {
    "source_interface": "Inside-Lab",
    "destination_interface": "Outside-ISP",
    "security_event": {
      "src_ip": "10.0.119.11",
      "dst_ip": "189.39.218.185",
      "protocol": "udp",
      "access_control_rule_action": "Allow",
      "access_control_rule_name": "Block-Countries"
    }
  }
}
```

*After* the `@custom` pipeline (additions highlighted — the only change is
the two `network` objects):

```json
{
  "source.ip": "10.0.119.11",
  "source.port": 1512,
  "destination.ip": "189.39.218.185",
  "destination.port": 53,
  "event.action": "connection-started",
  "source.network": {
    "name": "london",
    "colour": "orange",
    "contact": "john",
    "subnet": "10.0.64.0/18"
  },
  "destination.network": {
    "name": "unknown",
    "colour": "unknown",
    "contact": "unknown",
    "subnet": "unknown"
  },
  "cisco.ftd": { "...": "unchanged" }
}
```

`10.0.119.11` fell inside `10.0.64.0/18` → copied the lookup doc's fields.
`189.39.218.185` matched nothing → the `set` fallbacks filled in `"unknown"`.

== One-shot apply + versioning

`task enrich:apply VERSION=N` runs 3.1→3.4. To ship v2:

+ Edit `enrich/networks-v2.json`
+ `task enrich:apply VERSION=2`

Creates `enrich-networks-2` + `networks-v2` policy + repoints `@custom`.
Old data keeps `networks-v1` results; new docs get v2. Nothing is dropped,
nothing is reindexed.

#figure(
  diagram(
    spacing: (22pt, 18pt),
    node-stroke: 0.6pt + elastic-blue,
    edge-stroke: 0.8pt,
    label-size: 7.5pt,
    node((0, 0), [enrich-networks-1\ (source docs)], name: <i1>),
    node((1.8, 0), [policy networks-v1\ \_execute → .enrich index], name: <p1>),
    node((3.8, 0), [logs-cisco_ftd.log#"@custom"\ pipeline], name: <c>, shape: rect),
    node((0, 1.6), [enrich-networks-2\ (new source docs)], name: <i2>),
    node((1.8, 1.6), [policy networks-v2\ \_execute → .enrich index], name: <p2>),
    node((3.8, 1.2), [new docs → networks-v2], name: <new>),
    node((3.8, 2.2), [existing docs keep v1 fields\ (never reindexed)], name: <old>),
    edge(<i1>, <p1>, "->"),
    edge(<p1>, <c>, "->"),
    edge(<i2>, <p2>, "->"),
    edge(<p2>, <c>, "->", bend: 30deg, stroke: (dash: "dashed")),
    edge(<c>, <new>, "->"),
    edge(<c>, <old>, "->", stroke: (dash: "dashed")),
  ),
  caption: [Versioned policy cutover: `task pipeline:put VERSION=2` repoints `@custom` to v2; existing docs keep v1 fields.],
)

= Stack bootstrap (Fleet path)

The stack is docker-compose (single-node ES, Kibana, fleet-server, agent —
all `docker.elastic.co` images, `STACK_VERSION` is a Taskfile var exported to
compose). The Fleet wiring is API-driven, one Task per call. These are
*Kibana* APIs — in Dev Tools they run via the `kbn:` scheme
(e.g. `GET kbn:/api/fleet/setup`); the task equivalents use httpie with an
`kbn-xsrf: true` header against the Kibana port:

#figure(
  table(
    columns: (auto, auto, 1fr),
    inset: 4pt,
    align: left,
    fill: (x, y) => if y == 0 { elastic-blue.transparentize(80%) },
    stroke: 0.4pt + gray,
    [*Order*], [*Task*], [*What it does*],
    [1], [`task up`], [es01 → `es:health` → `kibana:password` → kibana],
    [2], [`task fleet:setup`], [`POST /api/fleet/setup`],
    [3], [`task fleet:settings`], [`POST /api/fleet/fleet_server_hosts` (http://fleet-server:8220, default)],
    [4], [`task fleet:output-default`], [`PUT /api/fleet/outputs/{id}` → `["http://es01:9200"]`],
    [5], [`task fleet:policy-fleet-server`], [agent policy with `has_fleet_server:true` → `.fleet.env`],
    [6], [`task fleet:service-token`], [`POST /_security/service/elastic/fleet-server/credential/token/fleet-server`],
    [7], [`task up:fleet-server`], [container start (env from `.fleet.env`)],
    [8], [`task fleet:policy-ftd`], [agent policy `ftd-policy` → `.fleet.env`],
    [9], [`task fleet:package-info`], [`GET /api/fleet/epm/packages/cisco_ftd` → version],
    [10], [`task fleet:package-install`], [`POST .../epm/packages/cisco_ftd/{ver}`],
    [11], [`task fleet:package-policy`], [`POST /api/fleet/package_policies` — UDP input on 5514],
    [12], [`task fleet:enrollment-token`], [`POST /api/fleet/enrollment_api_keys`],
    [13], [`task up:agent`], [container start, enrolls, listens udp/5514],
  ),
  caption: [Bootstrap call order. `task bootstrap` runs steps 2–13.],
)

`task bootstrap` runs 2–13 in order. Every `id`/token a call produces is
persisted to `.fleet.env` (a gitignored env file) via the `env:set` helper and
sourced by later tasks and compose.

#figure(
  diagram(
    spacing: (18pt, 15pt),
    node-stroke: 0.6pt + elastic-blue,
    edge-stroke: 0.7pt,
    label-size: 7pt,
    node((0, 0), [task (host)], name: <t>),
    node((0, 1), [es01\ + kibana\ healthy], name: <up>),
    node((0, 2), [Fleet API calls\ (steps 2–6)], name: <api>),
    node((0, 3), [fleet-server\ up + enrolled], name: <fs>),
    node((0, 4), [cisco_ftd package\ + policy (steps 8–12)], name: <pkg>),
    node((0, 5), [agent enrolled\ udp/5514 listening], name: <ag>),
    node((1.5, 2), [.fleet.env:\ policy ids\ service token\ enroll token], name: <env>, stroke: (dash: "dashed")),
    edge(<t>, <up>, "->", label: "task up"),
    edge(<up>, <api>, "->"),
    edge(<api>, <env>, "->", stroke: (dash: "dashed")),
    edge(<api>, <fs>, "->", label: "up:fleet-server"),
    edge(<fs>, <pkg>, "->"),
    edge(<pkg>, <ag>, "->", label: "up:agent"),
  ),
  caption: [Bootstrap flow: Task orchestrates every call; ids/tokens persist to .fleet.env.],
)

Idempotency rules learned the hard way:

- `POST agent_policies` 409s on re-run → the task falls back to `GET` and
  finds the policy by name.
- Service token values can't be re-read → the task `DELETE`s and recreates the
  named token, then the container gets the new one on recreate.

= Installing the cisco_ftd integration

There are two equivalent routes: point-and-click in Kibana, or the Fleet APIs
(the route this repo's tasks take). Both end at the same place — a package
policy containing the UDP input attached to an agent policy.

== Via the Kibana UI

+ *Management → Integrations* → search *Cisco FTD* → open the tile →
  *Settings → Install Cisco FTD assets*. This installs the integration's
  ingest pipelines, index templates, and dashboards (version 3.15.0 here).
+ Click *Add Cisco FTD* → *Add integration*. Give it a name, choose
  *New hosts* and create a new agent policy (e.g. `ftd-policy`), or pick an
  existing one.
+ Under *Collect logs via UDP*, set *Listen host* = `0.0.0.0`,
  *Listen port* = `5514` → *Save and continue*. The UI hides the messy parts
  — behind the scenes it creates a package policy with `udp_host`/`udp_port`
  vars (§6).
+ *Fleet → Agents → Add agent* → enroll your host (in this repo, the
  `agent` container enrolls with a token fetched via API instead).
+ Verify in *Fleet → Agents* — the agent turns *Healthy*, and its
  `log-cisco_ftd` input shows as running on `udp/5514`.

== Via Dev Tools (kbn: scheme)

```json
# 1. package metadata + install version
GET kbn:/api/fleet/epm/packages/cisco_ftd
#   -> .item.version  (e.g. "3.15.0")

# 2. install package assets (pipelines, templates, dashboards)
POST kbn:/api/fleet/epm/packages/cisco_ftd/3.15.0
{ "force": true }

# 3. create the agent policy the integration attaches to
POST kbn:/api/fleet/agent_policies
{
  "name": "ftd-policy",
  "namespace": "default",
  "monitoring_enabled": ["logs", "metrics"]
}
#   -> .item.id = the agent policy id

# 4. attach the integration as a package policy (full body in §6)
POST kbn:/api/fleet/package_policies
{ ... }

# 5. enrollment token for the agent to join that policy
POST kbn:/api/fleet/enrollment_api_keys
{ "policy_id": "<ftd-policy id>" }
#   -> .item.api_key = FLEET_ENROLLMENT_TOKEN
```

Task equivalents: `task fleet:package-info`, `task fleet:package-install`,
`task fleet:policy-ftd`, `task fleet:package-policy`,
`task fleet:enrollment-token` — all run by `task bootstrap`.

#note[
  Re-running `POST agent_policies` or `package_policies` creates *duplicates*,
  not updates — the UI and the repo's tasks both guard against this (the tasks
  fall back to `GET` and match by name on a 409).
]

= Package-policy body (the fiddly one)

Discover the package's input vars (Dev Tools, `kbn:` scheme):

```json
GET kbn:/api/fleet/epm/packages/cisco_ftd
# -> version under .item.version; input vars under
#    .item.policy_templates[].inputs[].vars and
#    .item.data_streams[].streams[].vars
```

The UDP input vars of `cisco_ftd` 3.15.0 are `udp_host`/`udp_port`, *not*
`syslog_host`/`syslog_port` — check `task fleet:package-info` output when the
package version changes. The package policy is then created with:

```json
POST kbn:/api/fleet/package_policies
{
  "name": "cisco-ftd-syslog",
  "namespace": "default",
  "policy_id": "<ftd agent policy id>",
  "package": { "name": "cisco_ftd", "version": "3.15.0" },
  "inputs": [{
    "type": "udp",
    "enabled": true,
    "streams": [{
      "enabled": true,
      "data_stream": { "type": "logs", "dataset": "cisco_ftd.log" },
      "vars": {
        "udp_host": { "value": "0.0.0.0", "type": "text" },
        "udp_port": { "value": 5514, "type": "integer" },
        "tags":     { "value": ["cisco-ftd", "forwarded"], "type": "text" },
        "preserve_original_event": { "value": false, "type": "bool" },
        "private_is_internal":     { "value": true,  "type": "bool" }
      }
    }]
  }]
}
```

Task equivalent: `task fleet:package-policy`

= Generating test data

`logsim-ftd` already exists upstream (matthew-hollick/log-simulators) — FTD 6.3+
security events (430001–430005), `--syslog-header` adds the RFC3164 prefix the
integration expects, `--output udp://` ships it straight to the agent:

```sh
uvx --from git+https://github.com/matthew-hollick/log-simulators \
  logsim-ftd --syslog-header --rate 20 --duration 90s \
  --output udp://localhost:5514
```

Task: `task gen` (overridable: `task gen RATE=50 DURATION=5m SEED=7`).
The simulator's inside IPs live in `10.0.0.0/16` + `192.168.1.0/24` — exactly
what the sample enrich map covers; outside IPs are random publics which now
get `network.{name,colour,contact,subnet}: "unknown"` rather than null fields.

= Verifying

`task verify` runs the count and a sample search; the equivalent Dev Tools
calls are:

```json
GET /logs-cisco_ftd.log-default/_count
# -> 598 for the sample run

GET /logs-cisco_ftd.log-default/_search?size=1
#   source.ip=10.0.226.161
#   source.network={name:edge, colour:orange, contact:george}

# unmatched check:
GET /logs-cisco_ftd.log-default/_search
{
  "query": { "term": { "destination.network.name": "unknown" } },
  "size": 1
}
#   destination.network={name:"unknown"}
```

= Updating enrichment data — the zero-miss cutover

Lookup data changes: networks get renumbered, contacts change, ranges split.
This section is the operational procedure for shipping a new version *without
missing enrichment on any inbound document*.

== Why updates need a new version

- An enrich policy is only a _pointer_ to a source index. `_execute` bakes a
  snapshot into the hidden `.enrich-*` index — editing source docs alone
  changes nothing until a re-execute.
- Re-executing the *same* policy in place swaps the snapshot under a live
  pipeline — acceptable for append-only data, but deleting/renaming entries
  mid-reindex can produce transient misses and inconsistent results.
- The versioned approach (new index + new policy + repoint) never mutates
  anything a running pipeline depends on.

== The ordering rule

*Build the new version completely, then repoint.* The pipeline `PUT` is
atomic: every document ingested during the cutover is processed under either
v1 or v2 — both exist and are fully materialised the whole time. There is no
window in which enrichment is absent, and `ignore_failure` keeps any stray
error from dropping the doc itself.

+ *Edit the new lookup file* — `enrich/networks-v2.json` in this repo splits
  `10.0.128.0/18` into `dmz` (`/19`) and a new `dmz-2` with contact `yoko`.
+ *Apply the new version* — `task enrich:apply VERSION=2` runs the full
  sequence (index → docs → policy → `_execute` → repoint `@custom` to
  `networks-v2`). In Dev Tools, repeat the §3 calls with `2` substituted for
  `1`.
+ *Verify* — `task gen` then `task verify`; docs indexed after the repoint
  carry v2 results (`10.0.170.x` now resolves to `dmz-2`/`yoko`), older docs
  keep whatever v1 produced at their ingest time.

#figure(
  table(
    columns: (1fr, 1fr),
    inset: 5pt,
    align: left,
    fill: (x, y) => if y == 0 { elastic-blue.transparentize(80%) },
    stroke: 0.4pt + gray,
    [*Do*], [*Don't*],
    [Create v2 index, load docs, define + execute `networks-v2`, *then* repoint the pipeline],
    [Delete `networks-v1` or `enrich-networks-1` while the pipeline still references them],
    [Keep both policies alive through the cutover window],
    [Re-execute a live policy to change existing entries],
    [Rollback by `PUT`-ing the pipeline back to `networks-v1` — it still exists],
    [Rely on catch-all ranges (`0.0.0.0/0`) for defaults — use `set` processors],
  ),
  caption: [Cutover rules of thumb.],
)

== Cleanup and rollback

*Rollback* is a single `PUT /_ingest/pipeline/logs-cisco_ftd.log@custom` with
`policy_name: networks-v1` — instant, because v1 was never torn down. This is
the primary reason to keep the previous version alive through the cutover
window: rolling back requires nothing but a pipeline pointer change.

*Cleanup* is safe only *after* the cutover is verified. Delete in policy →
index order:

```json
DELETE /_enrich/policy/networks-v1
DELETE /enrich-networks-1
```

Two subtleties worth knowing:

- Enriched fields on *existing docs* are materialised on the documents
  themselves at ingest — deleting the old policy/index can't un-enrich them.
- The processor reads the hidden `.enrich-*` index, not your source index —
  technically the *source* index can be deleted once `_execute` has run and
  enrichment keeps working. Don't do it in practice: you'd need the data
  again for any re-`_execute`, audit, or rebuild. Treat source indices as
  the durable record; `.enrich-*` is a derived cache.

== Monitoring enrich policies

```json
GET /_enrich/_stats
# -> .executing_policies:   policy executions in flight right now
# -> .coordinator_stats[]:  per-node search activity the enrich
#                           processors are generating
#                           (remote_requests_total, executed_searches_total,
#                            queue_size — watch queue growth under load)

GET /_cat/indices/.enrich-*?v&h=index,docs.count,store.size
# -> materialised lookup indices + doc counts; a stale count after a
#    re-execute means the execute didn't complete
```

Pipeline-level visibility lives in `GET /_nodes/stats/ingest` — per-pipeline
`count`/`failed`/`time_in_millis` counters, which is where you'd spot enrich
failures that `ignore_failure` is silently swallowing.

Figure 2 (§3.5) shows this same cutover as a diagram.

= Gotchas hit while building this (kernel 7.0 / Ubuntu host)

#figure(
  {
    set text(size: 8pt)
    table(
      columns: (1.2fr, 1.2fr, 1.4fr),
      inset: 4pt,
      align: left,
      fill: (x, y) => if y == 0 { elastic-blue.transparentize(80%) },
      stroke: 0.4pt + gray,
      [*Symptom*], [*Cause*], [*Fix (in repo)*],
      [ES 9.x dies: `Unable to attach entitlement agent … Permission denied`],
      [Ubuntu AppArmor stacking denies JVM self-attach],
      [`security_opt: unconfined` + `SYS_PTRACE` on es01 *and* the agent containers (fleet-server hangs at "effective capabilities" without it)],
      [`.security-7` shard never allocates],
      [Host disk >90% → high disk watermark],
      [`cluster.routing.allocation.disk.threshold_enabled=false` (dev only)],
      [Kibana refuses to start],
      [`elastic` superuser forbidden as `elasticsearch.username`],
      [`kibana:password` task sets `kibana_system` via API],
      [`POST /api/fleet/setup` 400],
      [Fleet needs encrypted saved objects],
      [`XPACK_ENCRYPTEDSAVEDOBJECTS_ENCRYPTIONKEY` (32+ chars) on kibana],
      [fleet-server sits silent forever],
      [agent container needs Kibana creds to prepare Fleet],
      [`KIBANA_FLEET_HOST/USERNAME/PASSWORD` env on fleet-server],
      [httpie "cannot mix request body and data"],
      [Non-TTY stdin under Task],
      [`--ignore-stdin` on every `http` call],
    )
  },
  caption: [Failure modes encountered and the fixes baked into this repo.],
)

= File map

#figure(
  table(
    columns: (auto, 1fr),
    inset: 4pt,
    align: left,
    fill: (x, y) => if y == 0 { elastic-blue.transparentize(80%) },
    stroke: 0.4pt + gray,
    [*File*], [*Role*],
    [`mise.toml`], [tool versions; `task deps` adds httpie via `uv tool`],
    [`.env`], [passwords, ports — compose defaults],
    [`.fleet.env`], [*generated*: policy ids, service token, enrollment token],
    [`docker-compose.yml`], [es01 + kibana + fleet-server + agent (no TLS, single node)],
    [`Taskfile.yml`], [`STACK_VERSION` var + every API call as a documented target],
    [`enrich/networks-v1.json`], [CIDR → name/colour/contact lookup docs (v2 variant shows an update)],
    [`enrich/index-create-body.json`], [enrich source index mapping — `subnet` as `ip_range`],
    [`enrich/policy-body.json`], [range policy body (`@VERSION@` placeholder)],
    [`enrich/pipeline-body.json`], [`@custom` pipeline: enrich + `"unknown"` fallback processors],
    [`README.md`], [generated task reference (`task readme`)],
  ),
  caption: [Repository layout.],
)

= Recap: the generic enrichment recipe

Stripped of the FTD specifics, adding an enrichment policy to any data stream
is the same sequence every time:

#figure(
  diagram(
    spacing: (20pt, 15pt),
    node-stroke: 0.6pt + elastic-blue,
    edge-stroke: 0.8pt,
    node((0, 0), [Identify the join field\ on incoming docs], name: <a>),
    node((0, 1), [Model lookup docs\ 1 doc per match key], name: <b>),
    node((0, 2), [Choose match type\ exact → `match`\ CIDR/geo → `range`], name: <c>),
    node((0, 3), [Create source index\ correct mapping for the key], name: <d>),
    node((0, 4), [Bulk-load lookup docs], name: <e>),
    node((0, 5), [Define enrich policy\ + `_execute` it], name: <f>),
    node((0, 6), [Add enrich processor\ to an ingest pipeline], name: <g>),
    node((0, 7), [Decide the miss behaviour\ ignore_failure / defaults], name: <h>),
    node((0, 8), [Verify + version\ for future changes], name: <i>),
    edge(<a>, <b>, "->"), edge(<b>, <c>, "->"), edge(<c>, <d>, "->"),
    edge(<d>, <e>, "->"), edge(<e>, <f>, "->"), edge(<f>, <g>, "->"),
    edge(<g>, <h>, "->"), edge(<h>, <i>, "->"),
    // lifecycle loop: next source-data update repeats as vN+1
    edge(<i>, <b>, "->", bend: -110deg, stroke: (dash: "dashed"),
         label: "source data update →\nrepeat as vN+1", label-side: left),
    // rollback: on failure repoint the pipeline to the previous version
    edge(<i>, <g>, "->", bend: -50deg, stroke: (dash: "dashed")),
  ),
  caption: [The generic enrichment workflow. Dashed arcs: the long outer loop is a source-data update (repeat as vN+1); the short inner arc is rollback on failure — repoint the pipeline to vN.],
)

== Checklist

+ *Identify the field to join on.* It must exist in the incoming docs and be
  indexed — `keyword` for IDs/names, `ip` for addresses, `geo_point` for
  locations. In this project: `source.ip` / `destination.ip`.
+ *Model the lookup data.* One document per match key in a JSON file. Fields
  beyond the key are what get copied onto matching docs (here: `name`, `colour`, `contact`,
  `subnet`).
+ *Choose the policy type.*
  - `match` — exact value equality on a `keyword`/`long`/... field
  - `range` — containment semantics; needs `ip_range`, `integer_range`,
    `date_range`, or `geo_shape` mapping on the match field
+ *Create the enrich source index* with the right mapping — the match field's
  type decides which policies can use it (`ip_range` for CIDRs).
+ *Bulk-load the lookup docs* (`POST /<index>/_bulk`).
+ *Define the enrich policy* — name the source index, `match_field`, and the
  `enrich_fields` to copy — then *execute* it. `_execute` materialises the
  hidden `.enrich-*` index the processor reads; re-run it whenever the source
  data changes.
+ *Wire an `enrich` processor into an ingest pipeline* — for managed
  integrations always use the `<data-stream>@custom` hook so package upgrades
  don't overwrite your changes. Set `ignore_failure: true` (there is no
  `ignore_missing_field`).
+ *Decide what "no match" means.* Misses produce no fields by default; add a
  conditional `set` processor if you want a sentinel like `"unknown"`.
  Never emulate a default with a catch-all range doc — `range` enrich returns
  _all_ matches, not longest-prefix-wins.
+ *Verify*: `GET <data-stream>/_search`, inspect the target field, and test
  the pipeline pre-deploy with `POST _ingest/pipeline/<name>/_simulate` using
  sample docs.
+ *Version it from day one.* Name index and policy with a version suffix
  (`<thing>-vN`). To change lookup data: new index + new policy + repoint the
  pipeline — a pipeline update, not a reindex. Old docs keep their results.

= Further reading

#show link: it => text(fill: elastic-blue, it)

== Elasticsearch features

- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/ingest-enriching-data.html")[Enrich your data] — the official enrich walkthrough
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/ingest.html")[Ingest pipelines] — pipeline concepts and processor model
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/enrich-processor.html")[Enrich processor] — `policy_name`, `field`, `target_field`, `max_matches`, `ignore_failure`
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/set-processor.html")[Set processor] — used for the `"unknown"` fallback (with `if` conditions)
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/range.html")[Range field types] — `ip_range` and friends, the mapping that makes CIDR matching work
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/data-streams.html")[Data streams] — `logs-*` naming and the `@custom` pipeline convention

== Elasticsearch APIs

- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/put-enrich-policy-api.html")[Create/Update enrich policy] — `PUT /_enrich/policy/{name}`
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/execute-enrich-policy-api.html")[Execute enrich policy] — `POST /_enrich/policy/{name}/_execute`
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/put-pipeline-api.html")[Create/Update pipeline] — `PUT /_ingest/pipeline/{name}`
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/simulate-pipeline-api.html")[Simulate pipeline] — `POST /_ingest/pipeline/{name}/_simulate`, for testing before deploy
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/docs-bulk.html")[Bulk API] — `POST /<index>/_bulk`, loading lookup docs
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/search-search.html")[Search API] — verifying enriched docs
- #link("https://www.elastic.co/guide/en/elasticsearch/reference/current/security-api-put-user.html")[Set user password] — `POST /_security/user/{name}/_password` (`kibana_system` bootstrap)

== Kibana + Fleet APIs

All under #link("https://www.elastic.co/docs/api/doc/kibana")[the Kibana API reference] (Fleet group; `kbn:` scheme in Dev Tools):

- `POST /api/fleet/setup` — initialise Fleet
- `POST /api/fleet/fleet_server_hosts` — register the Fleet Server URL
- `PUT /api/fleet/outputs/{id}` — point the default output at Elasticsearch
- `POST /api/fleet/agent_policies` — create the `ftd-policy` / Fleet Server policies
- `GET|POST /api/fleet/epm/packages/{pkg}[/{ver}]` — package metadata + install
- `POST /api/fleet/package_policies` — attach the integration's UDP input to the agent policy
- `POST /api/fleet/enrollment_api_keys` — enrollment tokens for agents

- #link("https://www.elastic.co/guide/en/fleet/current/index.html")[Fleet & Elastic Agent docs] — concepts behind the API calls above
- #link("https://www.elastic.co/guide/en/kibana/current/console-kibana.html")[Dev Tools console] — the UI the snippets in this guide run in

== Integrations, tooling, and this rig

- #link("https://www.elastic.co/docs/reference/integrations/cisco_ftd")[Cisco FTD integration docs] — inputs, fields (`cisco.ftd.*`), and dashboards for package 3.15.0
- #link("https://www.elastic.co/docs/deploy-manage/deploy/self-managed/install-elasticsearch-docker-basic")[Install Elasticsearch with Docker] — the official compose pattern this repo follows
- #link("https://github.com/matthew-hollick/log-simulators")[matthew-hollick/log-simulators] — `logsim-ftd`, the test-data generator
- #link("https://typst.app/docs/")[Typst docs] — source format of this guide (`task doc` → PDF)
