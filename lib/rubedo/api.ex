defmodule Rubedo.API do
  @moduledoc """
  The way to drive Rubedo from outside: from IEx, from a script, from a
  test.

  Everything here goes through the workspace, the same as a click or a key
  does, so it obeys the same rules.
  """

  alias Rubedo.Core.{Canonical, Format, Layout, Trace}
  alias Rubedo.Runtime.{Recorder, Trial, Workspace}

  # ── the session ─────────────────────────────────────────────────────────

  @doc """
  Start afresh. With no options the demo graphs are opened. `graphs:` opens
  others, each given as the data of a graph file (see `Rubedo.Core.Format`),
  and `root:` names the outermost one. `dir:` opens the graphs saved in a
  folder, and is where saving writes.

  Returns `{:error, problems}` when something given is not a graph.
  """
  def reset(opts \\ []) do
    case Keyword.fetch(opts, :graphs) do
      :error ->
        Workspace.reset(opts)

      {:ok, data} ->
        read = Enum.map(data, &Format.from_data/1)

        case for({:error, problems} <- read, problem <- problems, do: problem) do
          [] -> Workspace.reset(Keyword.put(opts, :graphs, for({:ok, graph} <- read, do: graph)))
          problems -> {:error, problems}
        end
    end
  end

  @doc "Open the window. Does nothing when it is already open."
  def open_window(opts \\ []), do: Rubedo.GUI.Window.start(opts)

  @doc "Close the window. Rubedo carries on without it."
  def close_window, do: Rubedo.GUI.Window.stop()

  @doc "Write every graph to the session's folder, or to `dir`."
  def save, do: Workspace.command(:save)
  def save(dir), do: Workspace.command({:save, dir})

  @doc """
  The library as the text of its files: for each graph, the program and,
  apart from it, where its boxes are drawn.

      %{"main" => %{graph: "{...}", layout: "{...}"}}
  """
  def files do
    %{library: library, layouts: layouts} = Workspace.contents()

    Map.new(library.graphs, fn {name, graph} ->
      layout = Layout.place(graph, Map.get(layouts, name, %{}))

      {name,
       %{
         graph: Canonical.encode(Format.to_data(graph)),
         layout: Canonical.encode(Layout.to_data(layout))
       }}
    end)
  end

  # ── looking around ──────────────────────────────────────────────────────

  @doc "Open a box of the graph on show: the graph inside it, or its own editor."
  def open(id), do: Workspace.command({:open, id})

  @doc "Go back out one graph."
  def up, do: Workspace.command(:up)

  @doc "Show another graph of the library as the outermost one."
  def show(graph), do: Workspace.command({:show, graph})

  @doc "Select a box of the graph on show, several, or nothing (`nil`)."
  def select(id), do: Workspace.command({:select, id})

  # ── changing the graph on show ──────────────────────────────────────────

  @doc "A new, empty graph in the library."
  def new_graph(name), do: Workspace.command({:new_graph, name})

  @doc "Add a box of a kind. Returns `{:ok, name}`."
  def add(kind), do: Workspace.command({:add, kind})
  def add(kind, config), do: Workspace.command({:add, kind, config})

  @doc "Join `{box, output}` to `{box, input}`."
  def connect(from, to), do: Workspace.command({:connect, from, to})
  def disconnect(from, to), do: Workspace.command({:disconnect, from, to})

  @doc "Replace a box's config."
  def configure(id, config), do: Workspace.command({:config, id, config})

  def rename(id, name), do: Workspace.command({:rename, id, name})

  @doc "Delete what is selected."
  def delete, do: Workspace.command(:delete)

  @doc "Put the selected boxes into a new graph, and a box of it in their place."
  def group, do: Workspace.command(:group)

  @doc "Put what is inside the selected box where the box is."
  def ungroup, do: Workspace.command(:ungroup)

  @doc "Pin, or unpin, the ports of the graph on show."
  def pin, do: Workspace.command(:pin)

  def undo, do: Workspace.command(:undo)

  # ── running ─────────────────────────────────────────────────────────────

  @doc "Run the outermost graph, or say what is wrong with it."
  def run, do: Workspace.command(:run)

  @doc "Stop the run."
  def stop, do: Workspace.command(:stop)

  @doc "The state a running box holds, by its path from the outermost graph."
  def box_state(path), do: Workspace.box_state(path)

  @doc "The last messages a running box emitted on an output port, oldest first."
  def history(path, port), do: Recorder.history(run!(), path, port)

  @doc "The crashes of the run so far: which box, why, and what it had in hand."
  def crashes, do: Recorder.crashes(run!())

  # ── testing ─────────────────────────────────────────────────────────────

  @doc "Run one graph as a test. See `Rubedo.Runtime.Trial`."
  def test(name, opts \\ []), do: Trial.run(Workspace.contents().library, name, opts)

  @doc "Run every graph whose name begins `test `, and show the result in the window."
  def test_all do
    {:ok, results} = Workspace.command(:test)
    results
  end

  # ── debugging ───────────────────────────────────────────────────────────

  @doc "Run the outermost graph one step at a time: nothing moves until `step/0` or `continue/0`."
  def debug, do: Workspace.command(:debug)

  @doc """
  Play the last run again, one step at a time, through the graph as it is
  now: the boxes that touch the outside world say what they said then, and
  the rest run afresh. See `Rubedo.Runtime.Replay`.
  """
  def replay, do: Workspace.command(:replay)

  @doc "Deliver one message."
  def step, do: Workspace.command(:step)

  @doc "Run on to the next breakpoint, or for a second of the run's own time."
  def continue, do: Workspace.command(:continue)

  @doc "Put a breakpoint on a box of the graph on show, or take it off."
  def break(id), do: Workspace.command({:break, id})

  @doc """
  Why the newest message on an output port is there: the message that caused
  it, the one that caused that, back to where the chain began.
  """
  def why(path, port), do: Trace.why(Recorder.events(run!()), {path, port})

  @doc """
  Why nothing that `from_path` sent has reached the box at `to_path`: how far
  each message got, and what became of it there.
  """
  def why_not(from_path, to_path) do
    %{plan: plan} = Workspace.contents()
    Trace.why_not(Recorder.events(run!()), plan, from_path, to_path)
  end

  defp run! do
    %{run: run} = Workspace.contents()
    true = run != nil
    run
  end
end
