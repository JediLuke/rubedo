# Rubedo implementation plan

Rubedo is a graphical programming tool. A program is a graph of boxes joined by
wires; a box opens to show what is inside it, which is another graph, code, or
a specialised editor. The runtime is Elixir on the BEAM and the window is
Scenic.

This plan follows from the research in `reports/` and `research_notes/`. The
design it implements is Part 4 of
`reports/Node graph runtime doctoral groundwork.md`; section numbers below
("capstone 4") refer to that report, and "ch. N" to the numbered chapters.
Section 7 lists what the second research pass adds.

## 1. Decisions taken

The research left ten decisions that block the first stage. They are taken
here so that work can start; each is cheap to revisit before stage 3.

| Decision | Taken | Why |
|---|---|---|
| Failure result in the node contract | `{:fail, reason, state}` | The polyglot lab found `error` forces Gleam nodes to shadow a prelude type; `fail` costs nobody. |
| Port names | Binaries everywhere | Ports are created by users at run time; atoms made from user input are never reclaimed. Binaries are also what files and foreign languages carry. |
| Elixir / OTP | 1.20 / 28 | What quillex and VimScenic build on. |
| File syntax | Canonical JSON, one file per definition, layout in a sidecar | Round-trips through any language; sorted keys give clean diffs; moving a box never changes the program file. |
| Contract failure on a wire | Crash | The let-it-crash rule. Data from outside enters through explicit validate nodes. |
| Subgraph interface | Derived from `input` / `output` marker nodes inside the graph | What every mature hierarchical tool converged on (ch. 6, 7). Pinning arrives with types in stage 3. |
| Model of computation | Asynchronous; FIFO per edge; nothing promised across edges | Maps onto BEAM per-sender ordering. Nondeterminism is only possible where a merge is drawn. |
| Flow control | Per-edge credit held by the sender | Works on cycles and needs no demand messages on the hot path (ch. 8). |
| Fan-in | Refused unless the input port is declared `merge` | Keeps every source of nondeterminism visible in the picture (ch. 1). |
| Deadlock | Fail loudly | Detection arrives in stage 2 with the wait-for graph. |

## 2. Architecture

The layout is VimScenic's, and the boundaries are enforced by Boundary at
compile time.

```
Rubedo.Core      pure, strict boundary: graphs as data and every pass over them
Rubedo.Runtime   plans realised as processes; the workspace the editor shows
Rubedo.Kinds     the node kinds that ship with the tool
Rubedo.GUI       the Scenic window: draws what is published, forwards input
Rubedo.API       the public way to drive the tool          (exported)
Rubedo.Semantic  what is on screen, described by meaning   (exported)
```

Spex compile into `Rubedo.Spex`, which may reach only `Rubedo.API`,
`Rubedo.Semantic` and `Rubedo.TestHelpers`. Unit tests run headless
(`config :rubedo, window: false`); spex open the real window.

### Core

* `Graph` — a definition: nodes, edges, a name. `Node` is an id, a kind and a
  config. `Edge` joins `{node, port}` to `{node, port}` and carries a capacity
  and an overflow policy.
* `Kind` — the contract a node kind implements: `ports/1` (a pure function of
  config), `init/1`, `handle/3` returning `{:emit, outputs, state}`,
  `{:ok, state}` or `{:fail, reason, state}`. Nothing else is accepted.
* `Library` — definitions by name; a node whose kind is a definition is a
  composite.
* `Validate` — unknown kinds and ports, fan-in without `merge`, cycles
  without a breaker, a `fail` port left unwired by a kind that declares one.
  Bad user input returns `{:error, diagnostics}`; a broken invariant raises.
* `Elaborate` — flattens the hierarchy into a `Plan`: instances keyed by
  instance path (the list of node ids from the root), edges joined straight
  through composite boundaries.
* `Format` — canonical JSON for definitions and for layout sidecars.
* `Envelope` — id, root id, parent ids, source port and sequence number,
  carried beside every payload.

### Runtime

* `Run` — realises a plan: a supervisor per run, one `Host` process per
  instance, registered under `{run, instance_path}`.
* `Host` — owns the node's state, calls the kind, matches the three result
  shapes with no fallback clause, releases outputs, accounts for credit. The
  body is not wrapped in a rescue.
* Wires — sender-held credit per edge, returned when the receiver has
  finished with a message. Overflow policy per edge: `block` (the sender
  stops taking input), `drop` (a push source discards and counts), `crash`.
  Sender and receiver incarnations are numbered so that credit from before a
  restart is ignored.
* `Events` — every emit, delivery, failure and restart is published per run.
  The window's live values, the tests and later the debugger read this.
* `Workspace` — what the editor is showing: the open library, the path
  drilled into, layout, selection, the active run.

### GUI

A root scene that asks for every input event and hands each to the workspace
in order, and a canvas component that draws what the workspace publishes:
boxes with ports, wires, the breadcrumb of the drill-in path, the last value
seen on each wire. Scenic metadata on every box, port and wire feeds
`Rubedo.Semantic`.

## 3. Build order

Each stage ends in something that runs and in spex that pin its behaviour.

| Stage | What is built | Done when |
|---|---|---|
| 1. Kernel | Core data model, validation, elaboration, canonical format; hosts, credit, supervision, events; kinds `inject`, `map`, `filter`, `merge`, `delay`, `collect`, `input`, `output`, `elixir` (source compiled with `Module.create` under a host-chosen name) | A hierarchical graph runs headless; back-pressure holds under a slow consumer; a crashing node restarts and its neighbours carry on |
| 1g. Window | Canvas, pan, select, move, drill in and out, breadcrumb, live wire values, run/stop | Spex open a demo graph, drill into a composite, start it and read values off the wires |
| 2. Observe and test | Per-edge ring buffers, crash records, status roll-up to collapsed boxes; tests written as graphs (stimulus, monitor, assert); quiescence; deterministic mode; virtual clock | A graph's tests run in CI without sleeping |
| 3. Editing, hierarchy, types | Add and delete nodes, wire by dragging, a palette, a parameter panel; group into a box and ungroup; pinned interfaces; port types with three verdicts (compatible, checked at run time, refused); no implicit conversion | A graph can be built from empty in the window and saved |
| 4. Live update | Plan diff and reconcile; hot swap of code bodies; state migration, crashing when absent | Editing a running graph restarts only what changed |
| 5. Box kinds | The box-kind registry; `fuzzy` first, then `decision_table`, `statechart`, `sheet`, `rule_set`, `query`; `collection` wires carrying signed changes | A box opens into its own editor |
| 6. Polyglot and debugger | Erlang, LFE and Gleam bodies; foreign workers (JavaScript, Python, WebAssembly); breakpoints at ports, stepping, why and why-not queries, replay; fusion of pure runs | The same node contract runs in five languages |
| 7. Reach | A peer node per graph; placement on other BEAM nodes; journalled runs; an MCP server for the tool | A graph spans two machines |

Quillex's text field is the editor for code bodies from stage 3 on: Rubedo
depends on it as a buffer backend instead of growing its own.

## 4. Specification-driven: the spex

Spex are written before the feature they describe, in the order of the build.

1. `01_launch` — the window opens on the demo library; boxes, ports and wires
   are where the layout says.
2. `02_select_and_move` — a click selects a box; dragging moves it; the
   program file does not change, only the sidecar.
3. `03_drill_in` — a double click on a composite shows its inside; the
   breadcrumb names the path; Escape goes back out.
4. `04_run` — starting the graph shows values arriving on the wires; stopping
   it stops them.
5. `05_back_pressure` — a slow consumer holds a fast producer at the wire's
   capacity.
6. `06_crash_and_restart` — a node that crashes is marked, restarts, and the
   rest of the graph carries on.
7. `07_pan_and_zoom` — the canvas pans and zooms about the pointer.

Unit tests cover every Core pass and the runtime headless; property tests
(StreamData) cover format round-trips and elaboration.

## 5. Quality gates

`mix precommit` compiles from scratch refusing every warning, Boundary
violations included, checks formatting and runs the tests. `scripts/spex` runs
the black-box suite against a real window; `scripts/xvfb up` gives it a
private display.

## 6. What is deliberately not built

A Node-RED compatibility layer, real-time collaborative editing, and an
in-VM sandbox: the research found the first unreachable, nobody asking for the
second in a first version, and the third impossible.

## 7. Additions from the second research pass

Source: `research_notes/Rubedo second pass research/` chapters 16 to 19, and
the report `reports/Rubedo second pass research.md`. Everything here is a
proposal drawn from those chapters. None of it is built.

### Changes that touch the kernel or the file format (decide before stage 2)

| Change | From | Why it cannot wait |
|---|---|---|
| A `value` wire kind beside the message wire: holds the latest value, recalculates pure regions in height order with early cutoff, with `latch` and `on-change` adapters at the boundary | ch. 16 §9 | The list of wire kinds is in the file format |
| Effect class on every kind: `pure`, `stateful`, `io` | ch. 18 §9 | It is the precondition table for every planner rewrite (fusion, copy, discard, reorder) |
| Declared merge grade on a `merge` input: `commutative`, `lattice`, `morphism` | ch. 17 §4, ch. 18 | The only deterministic fan-in. Lab: over 30 interleavings, lattice merges gave 1 final state, a register 3, list append 30 |
| Flattening must preserve behaviour, and say so as a tested law: grouping never changes what data does | ch. 19 (IEC 61499), ch. 18 (operads) | nxtStudio's flattening changed program behaviour. Property-test: a graph and its flattened form emit the same per-wire sequences |
| Visual groups and supervised composites are two things | ch. 18 | A composite that is also a supervisor is the one exception to the law above |
| Never decode structs, funs or unknown atoms from an untrusted peer | ch. 19 (hex.pm incident, November 2026) | Applies the moment a run talks to another node or a port program |
| Hex >= 2.8.0, rebar3 >= 3.28.1, commit `mix.lock` | ch. 19 | Supply chain |

### Changes to later stages

- **Stage 2 (debugging).** The tool's own facts (the plan, run state, the
  trace) queried with Datalog rules: lints, debugger queries, test assertions
  and impact analysis become short rules (ch. 17 §5; a 266-line engine with
  semi-naive evaluation, stratified negation, `why` and `why_not` is in
  `supplementary/datalog-lab/dl.exs`). Build it, do not adopt: every Datalog
  package on hex is young. Batch evaluation with recompute on delete first.
  Why-not debugging must cite Erebus and take a declared expectation.
- **Stage 2.** Values shown at every port with staleness marked; example
  tables on every definition; a typed viewer registry (ch. 16, ch. 18).
- **Stage 3 (editing).** Inline peek with the parent kept in view, beside
  drill-in with breadcrumbs: in-place expansion beat replace-the-view zoom,
  101.9 s against 161.2 s, in the one controlled study found (ch. 19). A
  flattened read-only view. A command log for edits.
- **Stage 3.** Parameterised structural replication (a generate-loop): a
  recurring complaint in HDL block editors, not in the first plan (ch. 19).
- **Stage 5 (box kinds).** Rule Set and Query become one `rules` kind with
  two editors (ch. 17, revising ch. 15). A `sheet` kind: named cells as
  typed ports, errors kept inside and turned into a declared failure at the
  outputs, no volatile functions, cycles only through an explicit `prev`
  (ch. 16). Parameters as a mini-sheet evaluated at elaboration. Join
  patterns as the form in which a node declares its join (ch. 18). Rank and
  leading-axis agreement for an explicit map region (ch. 18).
- **Stage 6 (live update).** Not novel as first claimed: Fries (PVLDB 2022)
  has reconfiguration as a transaction with state transformation. Restate
  around topology-changing edits on an actor runtime (ch. 19).

### Rejected, with the chapter that says why

Grid addresses, spill, volatile functions and IFERROR (16); facts and rules
as the base programming model, positional unification as user syntax, a
promise of general incremental view maintenance (17); propagators as the
core model, Reo's multi-party atomic synchrony, content hashes as module
names (18; module names stay stable per definition because each distinct
name costs an atom for ever).

## 8. Where the build stands (2026-12-25)

All seven stages are built. `mix precommit` is clean (strict compile with
the Boundary checks, format, tests): 149 unit and property tests, and 15
spex driving the real window under Xvfb (`scripts/spex`).

| Stage | What is there | Where it is tested |
|---|---|---|
| 1. Kernel and window | Core passes, one process per box, credit per wire, envelopes, `fail` port, restart with life numbers; canvas, drill in and out, run and stop, live values | `test/core`, `test/runtime/run_test.exs`, spex 01 to 07 |
| 2. Observe and test | Scheduler on a virtual clock (deterministic order, quiescence, stepping, breakpoints), recorder, journal, tests as graphs (`expect`, `Trial`), crashes shown on closed boxes, `elixir` code kind | `observe_test.exs`, spex 08 |
| 3. Editing, hierarchy, types | Pure edits with undo, palette, side panel, text field, wiring by drag, group and ungroup, port types with three verdicts, pinned interfaces, save and load of a folder | `edit_test.exs`, spex 09 |
| 4. Live update | `Run.update/2`: only what changed is touched; `migrate/3` keeps state, otherwise a new life in the same process; a graph that cannot run is held back | `update_test.exs`, spex 10 |
| 5. Box kinds | `fuzzy`, `decision_table`, `statechart`, `sheet`, `rules` (Datalog with stratified negation), the `changes` wire type for collections with `to_changes` and `gather`; each kind's own editor, opened like a graph | `kinds_test.exs`, spex 11 |
| 6. Polyglot and debugger | `erlang`, `lfe`, `gleam` compiled into the machine; `javascript`, `python`, `wasm` in worker programs; why and why-not; replay of a recording through a changed graph (`r`); fusion of pure runs | `polyglot_test.exs`, `fuse_replay_test.exs`, spex 12 |
| 7. Reach | Boxes placed on other Erlang machines, a whole graph on a machine of its own (`Rubedo.Runtime.Machine`), replay from a journal, an MCP server (`scripts/mcp`) | `machine_test.exs`, `mcp_test.exs` |

Keys in the window: space run or stop, `a` palette, enter open, esc up,
delete, `g` group, `u` ungroup, `p` pin, ctrl-z, ctrl-s, `t` tests, `d` step
mode, `n` step, `c` continue, `b` breakpoint, `r` replay.

### Where the build departs from the plan

- **Text entry** is a plain field in the workspace, not quillex's buffer.
  Source for a code box is edited there, a line at a time with the arrow
  keys; it is enough to change a formula, not to write a program in.
- **Gleam** needs the `gleam` program, which is not installed on this
  computer. The kind was run against the compiler binary the polyglot lab
  left in the scratch folder (`RUBEDO_GLEAM=/path/to/gleam`). Without it the
  Gleam tests pass over themselves and a Gleam box says the compiler is
  missing. A box has the language and not its standard library.
- **LFE** is a dependency of the project (`lfe` 2.2.2 from Hex).
- **WebAssembly** runs in Node's own engine, in the worker. There is no
  `wasmtime` here and no native runtime was added.
- **Fusion** is asked for when a run is started (`fuse: true`) and is not
  offered in the window: a fused run cannot be watched wire by wire.
- **Placement** on other machines is likewise an option of `Run.start/2`;
  the window always runs a graph on its own machine. A run under the
  scheduler (tests, stepping, replay) cannot span machines.
- **`rules`** works its conclusions out afresh after each change and sends
  the difference. One kind does for both rule sets and queries. It is not
  Rete and not incremental.
- **`statechart`** states are flat; **`sheet`** cells have names, not a grid.
- **The MCP server** speaks over standard input and output only.
- Of the kernel revisions the second research pass recommended (section 7),
  `latest` overflow and collections on wires are built. Wire kinds `value`
  and `cell`, join patterns, the graph version in the envelope and the
  ingress rule are not: each changes what a wire means and is the owner's
  call.

### What the tests taught

- A box that crashes in a live run loses the message in its hands and
  anything sent to it while it was down. Under the scheduler only the fatal
  message is lost, because nothing is delivered until the box is back.
  Whether a restarted box should be handed its mailbox again is undecided;
  redelivery makes a poison message crash it for ever unless the fatal one
  is set aside.
- Across machines a box is found by a name every machine knows. A box that
  starts again must take the name over rather than wait for the old one to
  be forgotten, and a machine must not be given boxes until it has the
  names there already are. Both were bugs first.
- A journal is cut off where the run was: its last events may be missing.
  A replay plays what the journal has.
- None of the code kinds is a sandbox, except `wasm`, which is given
  nothing to import.
