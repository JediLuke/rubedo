# Rubedo

A graphical programming tool for the BEAM. You draw a program as boxes and
wires; Rubedo runs every box as its own Erlang process and every wire as
messages between them. Written in Elixir, drawn with the
[Scenic](https://github.com/ScenicFramework/scenic) GUI framework.

![Rubedo demo](assets/demo.gif)

The gif is a real session, played with a real pointer and real keys: the
graph is run, a box is opened while it runs, a fuzzy controller is wired onto
the end without stopping anything, its editor is opened, a box of Elixir is
added and opened onto its source, and then the program is walked one message
at a time.

> "To make it come alive it must have 'blood', it must have what the
> alchemists called the rubedo, the 'redness' of life." — Carl Jung

## What it does

**Boxes are processes.** A running graph is a supervision tree: one process
per box, restarted on its own when it crashes. Wires carry back-pressure, so
a slow box slows what feeds it instead of filling a mailbox; each wire can
instead be told to drop, keep only the latest, or crash when it is full.

**A box can be a graph.** Double-click a box and you are inside it. Graphs
nest to any depth, a graph can be used in many places, and selecting some
boxes and pressing `g` turns them into one. `esc` comes back out.

**Change it while it runs.** Editing a running graph touches only the boxes
that changed. The rest keep their state and carry on. A change that would
leave the graph unable to run is held back, and the run carries on with the
last version that could.

**See what it is doing.** Each wire shows the last value that went down it.
Step mode (`d`) stops the clock and delivers one message per keypress, with
breakpoints on boxes. From the API, any message can be asked why it exists,
and any box why nothing reached it. After a run, `r` replays what the outside world said
through the graph as it is now, so you can fix a bug and watch the same
inputs go through the fix.

**Tests are graphs.** A graph whose name begins `test ` is a test: it feeds
another graph and says what it expects out. `t` runs them all on a virtual
clock, so a test about an hour-long timeout takes milliseconds.

**Not every box is a flowchart.** Some problems are better said another way,
and a box of these kinds opens into its own editor instead of a graph:

| Kind | What you write |
|---|---|
| `fuzzy` | membership sets and rules, plotted as you edit them |
| `decision_table` | rows of conditions and what follows |
| `statechart` | states, events and transitions |
| `sheet` | spreadsheet formulas, recomputed in dependency order |
| `rules` | Datalog, with negation, over collections that change |

**Seven languages in one graph.** A code box can be written in Elixir,
Erlang, LFE or Gleam, compiled into the running VM, or in JavaScript, Python
or WebAssembly, run in a worker beside it. They all look the same from the
outside: ports in, ports out. Double-click one and it opens onto its source,
with whatever the language says is wrong with it written underneath.

**Typed where it helps.** Ports can say what they carry (`number`, `text`,
`list`, ...). A wire between ports that cannot agree is marked before the
graph runs. Ports that say nothing accept anything.

**Plain files.** A project is a folder of JSON files, one per graph, written
in a fixed order so they diff cleanly. Where the boxes are drawn is kept in
a separate file, because moving a box does not change the program.

**Beyond one window.** Boxes, or a whole graph, can be placed on another
Erlang node. Everything the window can do is also in `Rubedo.API`, and
`scripts/mcp` serves the same thing as a Model Context Protocol server over
standard input and output.

## Quick start

You need Elixir 1.20 on OTP 28 (see `.tool-versions`) and the libraries
Scenic draws through:

```bash
# Debian and Ubuntu
sudo apt-get install build-essential pkg-config libglfw3-dev libglew-dev
# macOS
brew install glfw glew pkg-config
```

Then:

```bash
git clone https://github.com/JediLuke/rubedo.git
cd rubedo
mix deps.get
iex -S mix
```

A window opens on a small demo graph. Press `space`.

| Key | What it does |
|---|---|
| `space` | run or stop |
| `a` | the palette: add a box |
| double-click, `enter` | open a box |
| `esc` | back out |
| drag a port to a port | wire them |
| `delete` | remove what is selected |
| `g` / `u` | group into a graph / ungroup |
| `p` | pin a graph's ports, so its interface cannot change by accident |
| `ctrl-z`, `ctrl-s` | undo, save |
| `t` | run the tests |
| `d`, `n`, `c`, `b` | step mode, step, continue, breakpoint |
| `r` | replay the last run |

To keep your work, give it a folder from the `iex` prompt; `ctrl-s` saves
there afterwards:

```elixir
Rubedo.API.save("/path/to/my_project")
```

JavaScript, Python and WebAssembly boxes need `node` and `python3` on the
PATH. Gleam boxes need the `gleam` compiler, or `RUBEDO_GLEAM` pointing at
one. A box whose language is missing says so on the box.

## Where it stands

This is version 0.1: everything above works and is tested, and a good deal
is still rough.

- Text is entered in a plain field with no selection, search or
  highlighting. A code box's page is a good place to read its source and
  change a few lines, not yet to write a program in.
- Running fused, and placing boxes on other nodes, are options of the API
  and not yet offered in the window.
- `rules` recomputes after each change and sends the difference. It is not
  yet incremental.
- `statechart` is flat: no nested or parallel states.
- A box that crashes in a live run loses the message it had in hand.

[docs/PLAN.md](docs/PLAN.md) has the design, the reasoning behind it, and
what is deliberately not built.

## Working on it

```bash
mix precommit                         # compile, boundaries, format, unit tests
scripts/xvfb up                       # a private display, off your desktop
RUBEDO_DISPLAY=:79 scripts/spex       # the spex: stories played in the real window
scripts/xvfb down
scripts/make_readme_gif               # re-record the gif above
```

The code is in three layers, and
[Boundary](https://github.com/sasa1977/boundary) fails the build if one
reaches into another the wrong way. `Rubedo.Core` is the graphs themselves:
pure data and functions, no processes. `Rubedo.Runtime` runs them.
`Rubedo.GUI` draws them. The spex in `test/spex` are written with
[spex](https://github.com/JediLuke/spex) and drive the window the way a
person would. The tour in the gif (`scripts/demo.exs`) does the same and
stops with an error if the window does not show what a step was for.

## License

MIT. See [LICENSE](LICENSE).
