defmodule Rubedo.Runtime.Workspace do
  @moduledoc """
  What the editor is showing, and the one place that decides what input
  means.

  It holds the library of graphs, which graph is open (the path of boxes
  opened to reach it), where the boxes are drawn, what is selected, how the
  canvas is panned and zoomed, and the run, if the graph is running. The
  window holds none of this. It draws the snapshot published here and hands
  every click and key back.

  Every change to a graph goes through `Rubedo.Core.Edit`, is kept for undo,
  and, when the graph is running, is carried into the run: only the boxes
  the change touched are restarted or re-wired.

  Pointer positions arrive in window pixels. The canvas is under a bar
  `bar_height/0` pixels tall, panned and zoomed:

      pixel = canvas * zoom + pan
  """

  use GenServer

  alias Rubedo.Core.{Diagnostic, Edit, Editor, Elaborate, Graph, Layout, Library, Validate, View}
  alias Rubedo.Runtime.{Events, Host, Recorder, Replay, Run, Scheduler, Trial}

  @source :rubedo_workspace
  @bar_h 34
  @status_h 24
  @panel_w 320
  @row_h 22
  @palette_w 200
  @char_w 8.5
  @double_click_ms 400
  @zoom_range {0.3, 3.0}
  # the window is told of changes at most this often
  @publish_ms 33
  @undo 100

  def source, do: @source
  def bar_height, do: @bar_h
  def panel_width, do: @panel_w
  def row_height, do: @row_h

  @code_line_h 18

  @doc "Where the source on a code box's page begins, below `rows` rows of config."
  def code_top(rows), do: @bar_h + 56 + rows * @row_h + 44
  def code_line_height, do: @code_line_h
  def palette_width, do: @palette_w

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  # ── what callers may ask ────────────────────────────────────────────────

  @doc """
  Start afresh on `graphs:` (the demo's, unless given) with `root:` open.
  `dir:` opens the graphs saved in a folder instead.
  """
  def reset(opts \\ []), do: GenServer.call(__MODULE__, {:reset, opts})

  @doc "What is on show now."
  def snapshot, do: GenServer.call(__MODULE__, :snapshot)

  def resize(size), do: GenServer.cast(__MODULE__, {:resize, size})
  def pointer_down(point, mods \\ []), do: GenServer.cast(__MODULE__, {:pointer_down, point, mods})
  def pointer_move(point), do: GenServer.cast(__MODULE__, {:pointer_move, point})
  def pointer_up(point), do: GenServer.cast(__MODULE__, {:pointer_up, point})
  def scroll(point, dy), do: GenServer.cast(__MODULE__, {:scroll, point, dy})
  def key(key, mods \\ []), do: GenServer.cast(__MODULE__, {:key, key, mods})
  def codepoint(char), do: GenServer.cast(__MODULE__, {:codepoint, char})

  @doc """
  Do something by name, as a key or a click would: `:run`, `:stop`, `:up`,
  `:undo`, `:save`, `:debug`, `:replay`, `:step`, `:continue`, `:group`, `:ungroup`,
  `:delete`, `:pin`, `{:open, box}`, `{:select, box | [box] | nil}`,
  `{:add, kind}`, `{:add, kind, config}`, `{:connect, from, to}`,
  `{:disconnect, from, to}`, `{:config, box, config}`, `{:rename, box, name}`,
  `{:break, box}`, `{:save, dir}`, `{:show, graph}`, `{:new_graph, name}`.
  """
  def command(command), do: GenServer.call(__MODULE__, {:command, command}, 60_000)

  @doc "The state held by the running box at `path`."
  def box_state(path), do: GenServer.call(__MODULE__, {:box_state, path})

  @doc "The library and the layouts, as they stand, and the run if there is one."
  def contents, do: GenServer.call(__MODULE__, :contents)

  # ── state ───────────────────────────────────────────────────────────────

  @impl true
  def init(_opts) do
    Scenic.PubSub.register(@source)

    opts =
      case Application.get_env(:rubedo, :project) do
        nil -> []
        dir -> [dir: dir]
      end

    {:ok, state} = fresh(opts, {1280, 800})
    {:ok, publish(state)}
  end

  defp fresh(opts, size) do
    with {:ok, graphs, layouts, root} <- source(opts) do
      library = Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))
      {:graph, _} = Library.resolve(library, root)

      {:ok,
       %{
         library: library,
         root: root,
         # where the boxes of each graph are drawn, by the graph's name
         layouts: layouts,
         dir: Keyword.get(opts, :dir),
         dirty: false,
         undo: [],
         path: [],
         # a box whose own editor is open over the canvas
         opened: nil,
         selected: MapSet.new(),
         wire: nil,
         pan: {0, 0},
         zoom: 1.0,
         size: size,
         drag: nil,
         last_click: nil,
         palette: nil,
         field: nil,
         run: nil,
         plan: nil,
         debug: nil,
         # what the last run did, to play again
         recording: nil,
         # the last message each output port emitted, and how many it has
         values: %{},
         # how many times each box has started, and has failed
         starts: %{},
         fails: %{},
         tests: nil,
         problems: [],
         notice: nil,
         publish_due: false
       }}
    end
  end

  # the graphs to open: those given, those in a folder, or the demo's
  defp source(opts) do
    case {Keyword.fetch(opts, :graphs), Keyword.fetch(opts, :dir)} do
      {{:ok, graphs}, _} ->
        {:ok, graphs, Keyword.get(opts, :layouts, %{}), Keyword.get(opts, :root, hd(graphs).name)}

      {:error, {:ok, dir}} ->
        with true <- File.dir?(dir) || {:ok, [Graph.new("main")], %{}, "main"},
             {:ok, graphs, layouts} <- Rubedo.Store.load(dir) do
          graphs = if graphs == [], do: [Graph.new("main")], else: graphs
          names = Enum.map(graphs, & &1.name)
          root = Keyword.get(opts, :root, if("main" in names, do: "main", else: hd(names)))
          {:ok, graphs, layouts, root}
        end

      {:error, :error} ->
        {:ok, Rubedo.Demo.graphs(), %{}, Rubedo.Demo.root()}
    end
  end

  # ── calls ───────────────────────────────────────────────────────────────

  @impl true
  def handle_call({:reset, opts}, _from, state) do
    case fresh(opts, state.size) do
      {:ok, new} ->
        halt(state)
        {:reply, :ok, publish(new)}

      {:error, problems} ->
        {:reply, {:error, problems}, state}
    end
  end

  def handle_call(:snapshot, _from, state), do: {:reply, snapshot(state), state}

  def handle_call({:command, command}, _from, state) do
    {reply, state} = perform(state, command)
    {:reply, reply, publish(state)}
  end

  def handle_call({:box_state, path}, _from, %{run: run} = state) when run != nil do
    {:reply, Run.state(run, path), state}
  end

  def handle_call(:contents, _from, state) do
    contents = Map.take(state, [:library, :root, :layouts, :run, :plan, :dir, :dirty])
    {:reply, contents, state}
  end

  # ── commands ────────────────────────────────────────────────────────────

  defp perform(state, :run), do: start_run(state, :live)
  defp perform(state, :debug), do: start_run(state, :debug)

  defp perform(%{run: run} = state, :stop) when run != nil do
    {:ok, halt(%{state | recording: Recorder.events(run)})}
  end

  defp perform(state, :stop), do: {:ok, state}

  # Play the last run again, one step at a time, through the graph as it is now.
  defp perform(state, :replay) do
    {:ok, state} = perform(state, :stop)

    case state.recording do
      nil ->
        {{:error, :nothing_recorded},
         %{state | notice: "nothing has run yet, so there is nothing to play again"}}

      events ->
        start_run(state, {:replay, events})
    end
  end

  defp perform(state, :up), do: {:ok, go_up(state)}
  defp perform(state, {:open, id}), do: open_box(state, id)
  defp perform(state, :step), do: advance(state, step: true)
  defp perform(state, :continue), do: advance(state, for_ms: 1_000, budget: 5_000)

  defp perform(state, {:select, nil}), do: {:ok, %{state | selected: MapSet.new(), wire: nil}}

  defp perform(state, {:select, ids}) do
    ids = List.wrap(ids)
    %{nodes: nodes} = graph(state)

    if Enum.all?(ids, &is_map_key(nodes, &1)),
      do: {:ok, %{state | selected: MapSet.new(ids), wire: nil}},
      else: {{:error, :no_such_box}, state}
  end

  defp perform(state, {:show, name}) do
    case Library.resolve(state.library, name) do
      {:graph, _} when state.run == nil ->
        {:ok, leave(%{state | root: name, path: []})}

      {:graph, _} ->
        {{:error, :running}, %{state | notice: "stop the run before showing another graph"}}

      _ ->
        {{:error, :no_such_graph}, state}
    end
  end

  defp perform(state, {:new_graph, name}) do
    edit(state, &Edit.new_graph(&1, name))
  end

  defp perform(state, {:add, kind}), do: perform(state, {:add, kind, default(kind)})

  defp perform(state, {:add, kind, config}) do
    name = graph(state).name
    at = (state.palette && state.palette.at) || free_spot(state)

    case edit(state, &Edit.add_node(&1, name, kind, config)) do
      {{:ok, id}, state} ->
        {{:ok, id},
         %{place(state, name, id, at) | selected: MapSet.new([id]), wire: nil, palette: nil}}

      other ->
        other
    end
  end

  defp perform(state, {:connect, from, to}) do
    name = graph(state).name
    edit(state, &Edit.connect(&1, name, from, to))
  end

  defp perform(state, {:disconnect, from, to}) do
    name = graph(state).name
    edit(%{state | wire: nil}, &Edit.disconnect(&1, name, from, to))
  end

  defp perform(state, {:config, id, config}) do
    name = graph(state).name
    edit(state, &Edit.set_config(&1, name, id, config))
  end

  defp perform(state, {:wire, from, to, opts}) do
    name = graph(state).name
    edit(state, &Edit.set_wire(&1, name, from, to, opts))
  end

  defp perform(state, {:rename, id, new}) do
    name = graph(state).name

    case edit(state, &Edit.rename_node(&1, name, id, new)) do
      {:ok, state} ->
        layout = Map.get(state.layouts, name, %{})

        layout =
          case Map.pop(layout, id) do
            {nil, layout} -> layout
            {at, layout} -> Map.put(layout, new, at)
          end

        {:ok, %{state | layouts: Map.put(state.layouts, name, layout), selected: MapSet.new([new])}}

      other ->
        other
    end
  end

  defp perform(%{wire: {from, to}} = state, :delete), do: perform(state, {:disconnect, from, to})

  defp perform(state, :delete) do
    name = graph(state).name
    ids = MapSet.to_list(state.selected)

    if ids == [],
      do: {:ok, state},
      else: edit(%{state | selected: MapSet.new()}, &Edit.delete_nodes(&1, name, ids))
  end

  defp perform(state, :group) do
    name = graph(state).name
    ids = Enum.sort(state.selected)
    taken = Map.keys(state.library.graphs) ++ Map.keys(state.library.kinds)
    new = Edit.fresh("group", taken)

    spots =
      for id <- ids, {:ok, at} <- [Map.fetch(Layout.place(graph(state), layout(state)), id)], do: at

    case edit(state, &Edit.group(&1, name, ids, new)) do
      {{:ok, box}, state} ->
        {xs, ys} = Enum.unzip(spots)
        at = {Enum.sum(xs) / length(xs), Enum.sum(ys) / length(ys)}
        {{:ok, box}, %{place(state, name, box, at) | selected: MapSet.new([box])}}

      other ->
        other
    end
  end

  defp perform(state, :ungroup) do
    name = graph(state).name

    case MapSet.to_list(state.selected) do
      [id] ->
        case edit(state, &Edit.ungroup(&1, name, id)) do
          {{:ok, ids}, state} -> {{:ok, ids}, %{state | selected: MapSet.new(ids)}}
          other -> other
        end

      _ ->
        {{:error, :select_one}, %{state | notice: "select the one box to ungroup"}}
    end
  end

  defp perform(state, :pin) do
    %Graph{name: name, pinned: pinned} = graph(state)
    edit(state, &Edit.pin(&1, name, pinned == nil))
  end

  defp perform(%{undo: []} = state, :undo), do: {:ok, %{state | notice: "nothing to undo"}}

  defp perform(%{undo: [{library, layouts} | undo]} = state, :undo) do
    state = %{state | library: library, layouts: layouts, undo: undo, dirty: true, field: nil}

    state =
      if View.graph_at(library, state.root, state.path) == :error,
        do: %{state | path: []},
        else: state

    {:ok, state |> forget_missing() |> reconcile()}
  end

  defp perform(%{dir: nil} = state, :save) do
    {{:error, :no_folder}, %{state | notice: "nowhere to save: no project folder was given"}}
  end

  defp perform(%{dir: dir} = state, :save), do: perform(state, {:save, dir})

  defp perform(state, {:save, dir}) do
    :ok = Rubedo.Store.save(dir, Map.values(state.library.graphs), state.layouts)
    {:ok, %{state | dir: dir, dirty: false, notice: "saved to #{dir}"}}
  end

  defp perform(state, :test) do
    results = Trial.run_all(state.library)
    {{:ok, results}, tested(state, results)}
  end

  defp perform(state, {:break, id}) do
    at = state.path ++ [id]
    breaks = (state.debug && state.debug.breaks) || MapSet.new()
    breaks = if at in breaks, do: MapSet.delete(breaks, at), else: MapSet.put(breaks, at)
    state = %{state | debug: Map.put(state.debug || %{at: nil, on: false}, :breaks, breaks)}
    if state.debug.on, do: set_breaks(state)
    {:ok, state}
  end

  # A change to the library: remembered for undo, and carried into the run.
  defp edit(state, change) do
    before = {state.library, state.layouts}
    state = settle(state)

    case change.(state.library) do
      {:ok, library} ->
        {:ok, edited(state, library, before)}

      {:ok, library, extra} ->
        {{:ok, extra}, edited(state, library, before)}

      {:error, %Diagnostic{message: message} = problem} ->
        {{:error, problem}, %{state | notice: message}}
    end
  end

  # A change leaves the boxes on show where they are. Without this a box
  # nobody has moved is placed afresh from the wiring, and jumps when a wire
  # is added somewhere else.
  defp settle(state) do
    shown = graph(state)
    %{state | layouts: Map.put(state.layouts, shown.name, Layout.place(shown, layout(state)))}
  end

  defp edited(state, library, before) do
    %{
      state
      | library: library,
        undo: Enum.take([before | state.undo], @undo),
        dirty: true,
        notice: nil
    }
    |> forget_missing()
    |> reconcile()
  end

  # after a change, nothing that is gone stays selected
  defp forget_missing(state) do
    %{nodes: nodes, edges: edges} = graph(state)
    selected = MapSet.filter(state.selected, &is_map_key(nodes, &1))

    wire =
      case state.wire do
        {from, to} -> if Enum.any?(edges, &(&1.from == from and &1.to == to)), do: {from, to}
        nil -> nil
      end

    opened = if is_map_key(nodes, state.opened), do: state.opened
    %{state | selected: selected, wire: wire, opened: opened}
  end

  defp place(state, graph, id, at) do
    layouts = Map.update(state.layouts, graph, %{id => at}, &Map.put(&1, id, at))
    %{state | layouts: layouts}
  end

  defp default(kind), do: Map.get(Rubedo.Kinds.defaults(), kind, %{})

  # somewhere on the canvas, in view, that no box is on
  defp free_spot(state) do
    {w, h} = state.size
    {cx, cy} = canvas(state, {(w - @panel_w) / 2, (h + @bar_h) / 2})
    taken = Map.values(Layout.place(graph(state), layout(state)))

    Stream.iterate({cx - 84, cy - 30}, fn {x, y} -> {x + 30, y + 30} end)
    |> Enum.find(fn {x, y} ->
      not Enum.any?(taken, fn {tx, ty} -> abs(tx - x) < 20 and abs(ty - y) < 20 end)
    end)
  end

  # ── input ───────────────────────────────────────────────────────────────

  @impl true
  def handle_cast({:resize, size}, state), do: {:noreply, publish(%{state | size: size})}

  # a text field is open: a click anywhere else does nothing
  def handle_cast({:pointer_down, _point, _mods}, %{field: field} = state) when field != nil do
    {:noreply, state}
  end

  def handle_cast({:pointer_down, {x, y} = point, mods}, state) do
    {w, h} = state.size

    state =
      cond do
        state.palette != nil ->
          palette_click(state, point)

        y < @bar_h ->
          bar_click(state, x)

        y > h - @status_h ->
          state

        state.opened != nil ->
          page_click(state, point)

        panel(state) != nil and x >= w - @panel_w ->
          row_click(state, panel(state).rows, w - @panel_w, @bar_h + 8, point)

        true ->
          canvas_click(state, point, mods)
      end

    {:noreply, publish(state)}
  end

  def handle_cast({:pointer_move, {x, y}}, %{drag: {:boxes, {x0, y0}, originals}} = state) do
    name = graph(state).name

    moved =
      Map.new(originals, fn {id, {bx, by}} ->
        {id, {bx + (x - x0) / state.zoom, by + (y - y0) / state.zoom}}
      end)

    layouts = Map.update(state.layouts, name, moved, &Map.merge(&1, moved))
    {:noreply, publish_soon(%{state | layouts: layouts, dirty: true})}
  end

  def handle_cast({:pointer_move, {x, y}}, %{drag: {:pan, {x0, y0}, {px, py}}} = state) do
    {:noreply, publish_soon(%{state | pan: {px + x - x0, py + y - y0}})}
  end

  def handle_cast({:pointer_move, point}, %{drag: {:wire, from, _}} = state) do
    {:noreply, publish_soon(%{state | drag: {:wire, from, canvas(state, point)}})}
  end

  def handle_cast({:pointer_move, _point}, state), do: {:noreply, state}

  # a wire let go over an input port, or over a box with only one, joins them
  def handle_cast({:pointer_up, point}, %{drag: {:wire, from, _}} = state) do
    view = view(state)

    target =
      case View.hit(view, canvas(state, point)) do
        {:port, id, :in, port} ->
          {id, port}

        {:box, id} ->
          case Enum.find(view.boxes, &(&1.id == id)) do
            %{ins: [%{name: port}]} -> {id, port}
            _ -> nil
          end

        _ ->
          nil
      end

    state = %{state | drag: nil}

    state =
      if target do
        {_reply, state} = perform(state, {:connect, from, target})
        state
      else
        state
      end

    {:noreply, publish(state)}
  end

  def handle_cast({:pointer_up, _point}, state), do: {:noreply, publish(%{state | drag: nil})}

  # Zoom about the pointer: whatever is under it stays under it.
  def handle_cast({:scroll, {x, y}, dy}, %{zoom: zoom, pan: {px, py}} = state) do
    {least, most} = @zoom_range
    new = (zoom * (1 + 0.1 * dy)) |> max(least) |> min(most)
    scale = new / zoom
    # the canvas starts under the bar
    y = y - @bar_h
    pan = {x - (x - px) * scale, y - (y - py) * scale}
    {:noreply, publish_soon(%{state | zoom: new, pan: pan})}
  end

  def handle_cast({:codepoint, char}, %{field: field} = state) when field != nil do
    {before, later} = String.split_at(field.text, field.caret)
    field = %{field | text: before <> char <> later, caret: field.caret + String.length(char)}
    {:noreply, publish(%{state | field: field})}
  end

  # nothing is being typed into
  def handle_cast({:codepoint, _char}, state), do: {:noreply, state}

  def handle_cast({:key, key, mods}, %{field: field} = state) when field != nil do
    {:noreply, publish(field_key(%{state | last_click: nil}, key, mods))}
  end

  # two clicks with a key between them are not a double click
  def handle_cast({:key, key, mods}, %{last_click: click} = state) when click != nil do
    handle_cast({:key, key, mods}, %{state | last_click: nil})
  end

  def handle_cast({:key, key, mods}, state) do
    ctrl? = Enum.any?(mods, &(&1 in [:ctrl, :meta]))

    command =
      case {key, ctrl?} do
        {:key_esc, _} -> :escape
        {:key_enter, _} -> :enter
        {:key_space, _} -> if state.run, do: :stop, else: :run
        {:key_home, _} -> :home
        {:key_a, false} -> :palette
        {:key_delete, _} -> :delete
        {:key_backspace, _} -> :delete
        {:key_g, false} -> :group
        {:key_u, false} -> :ungroup
        {:key_p, false} -> :pin
        {:key_z, true} -> :undo
        {:key_s, true} -> :save
        {:key_t, false} -> :test_soon
        {:key_d, false} -> if state.run, do: :stop, else: :debug
        {:key_r, false} -> :replay
        {:key_n, false} -> :step
        {:key_c, false} -> :continue
        {:key_b, false} -> :break_selected
        _ -> nil
      end

    {:noreply, publish(keyed(state, command))}
  end

  defp keyed(state, nil), do: state
  defp keyed(%{palette: palette} = state, :escape) when palette != nil, do: %{state | palette: nil}
  defp keyed(%{opened: opened} = state, :escape) when opened != nil, do: %{state | opened: nil}
  defp keyed(state, :escape), do: go_up(state)
  defp keyed(state, :home), do: %{state | pan: {0, 0}, zoom: 1.0}

  defp keyed(state, :enter) do
    case MapSet.to_list(state.selected) do
      [id] -> state |> open_box(id) |> elem(1)
      _ -> state
    end
  end

  defp keyed(%{palette: nil} = state, :palette) do
    {w, h} = state.size
    spot = free_spot(state)
    %{state | palette: %{at: spot, x: 12, y: @bar_h + 10, w: w, h: h}}
  end

  defp keyed(state, :palette), do: %{state | palette: nil}

  defp keyed(state, :break_selected) do
    Enum.reduce(state.selected, state, fn id, state -> state |> perform({:break, id}) |> elem(1) end)
  end

  # Tests are run off to one side, so the window stays alive while they do.
  defp keyed(state, :test_soon) do
    workspace = self()
    library = state.library
    {:ok, _} = Task.start(fn -> send(workspace, {:tested, Trial.run_all(library)}) end)
    %{state | tests: :running, notice: "running tests..."}
  end

  defp keyed(state, command), do: state |> perform(command) |> elem(1)

  # ── clicks ──────────────────────────────────────────────────────────────

  defp bar_click(state, x) do
    case Enum.find(crumbs(state), fn %{x: cx, w: cw} -> x >= cx and x <= cx + cw end) do
      %{path: path} -> leave(%{state | path: path})
      nil -> state
    end
  end

  defp canvas_click(state, point, mods) do
    now = System.monotonic_time(:millisecond)
    shift? = :shift in mods

    case View.hit(view(state), canvas(state, point)) do
      nil ->
        %{
          state
          | selected: MapSet.new(),
            wire: nil,
            drag: {:pan, point, state.pan},
            last_click: nil
        }

      {:wire, from, to} ->
        %{state | selected: MapSet.new(), wire: {from, to}, last_click: nil}

      {:port, id, :out, port} ->
        %{state | drag: {:wire, {id, port}, canvas(state, point)}, last_click: nil}

      hit ->
        id = elem(hit, 1)

        case state.last_click do
          {^id, at} when now - at <= @double_click_ms ->
            {_reply, state} = open_box(%{state | last_click: nil, drag: nil}, id)
            state

          _ ->
            selected =
              cond do
                shift? and id in state.selected -> MapSet.delete(state.selected, id)
                shift? -> MapSet.put(state.selected, id)
                id in state.selected -> state.selected
                true -> MapSet.new([id])
              end

            placed = Layout.place(graph(state), layout(state))
            originals = Map.take(placed, MapSet.to_list(selected))

            %{
              state
              | selected: selected,
                wire: nil,
                drag: {:boxes, point, originals},
                last_click: {id, now}
            }
        end
    end
  end

  defp palette_click(%{palette: %{x: px, y: py}} = state, {x, y}) do
    row = trunc((y - py) / @row_h)
    items = palette_items(state)

    if x >= px and x <= px + @palette_w and y >= py and row < length(items) do
      {_reply, state} = perform(state, {:add, Enum.at(items, row)})
      state
    else
      %{state | palette: nil}
    end
  end

  # the kinds of box, then the other graphs of the library
  defp palette_items(state) do
    here = graph(state).name
    kinds = state.library.kinds |> Map.keys() |> Enum.sort()
    graphs = state.library.graphs |> Map.keys() |> Enum.reject(&(&1 == here)) |> Enum.sort()
    kinds ++ graphs
  end

  defp row_click(state, rows, left, top, {x, y}) do
    index = trunc((y - top) / @row_h)

    case Enum.at(rows, index) do
      %{target: target, text: text} when y >= top and x >= left and target != nil ->
        %{
          state
          | field: %{
              target: target,
              label: Enum.at(rows, index).label,
              text: text,
              caret: String.length(text)
            }
        }

      _ ->
        state
    end
  end

  # ── the text field ──────────────────────────────────────────────────────

  defp field_key(%{field: field} = state, key, mods) do
    ctrl? = Enum.any?(mods, &(&1 in [:ctrl, :meta]))
    multiline? = match?({:config, _, _, :code}, field.target)
    length = String.length(field.text)

    case key do
      :key_esc ->
        %{state | field: nil}

      :key_enter when multiline? and not ctrl? ->
        {before, later} = String.split_at(field.text, field.caret)
        %{state | field: %{field | text: before <> "\n" <> later, caret: field.caret + 1}}

      :key_enter ->
        commit(state)

      :key_s when ctrl? ->
        commit(state)

      :key_backspace when field.caret > 0 ->
        {before, later} = String.split_at(field.text, field.caret)

        %{
          state
          | field: %{field | text: String.slice(before, 0..-2//1) <> later, caret: field.caret - 1}
        }

      :key_delete when field.caret < length ->
        {before, later} = String.split_at(field.text, field.caret)
        %{state | field: %{field | text: before <> String.slice(later, 1..-1//1)}}

      :key_left ->
        %{state | field: %{field | caret: max(field.caret - 1, 0)}}

      :key_right ->
        %{state | field: %{field | caret: min(field.caret + 1, length)}}

      :key_home ->
        %{state | field: %{field | caret: 0}}

      :key_end ->
        %{state | field: %{field | caret: length}}

      _ ->
        state
    end
  end

  # What was typed becomes a change to the graph. Text that cannot be read
  # stays in the field with the reason shown.
  defp commit(%{field: %{target: target, text: text}} = state) do
    result =
      case target do
        {:rename, id} ->
          perform(state, {:rename, id, String.trim(text)})

        {:config, id, at, as} ->
          %Graph{nodes: %{^id => node}} = graph(state)

          with {:ok, config} <- typed(node.config, at, as, text) do
            perform(state, {:config, id, config})
          end

        {:wire, from, to, :capacity} ->
          case Integer.parse(String.trim(text)) do
            {n, ""} when n > 0 -> perform(state, {:wire, from, to, [capacity: n]})
            _ -> {:error, "a wire's capacity is a whole number above zero"}
          end

        {:wire, from, to, :overflow} ->
          case Enum.find(Rubedo.Core.Edge.overflows(), &(Atom.to_string(&1) == String.trim(text))) do
            nil -> {:error, "overflow is block, drop, latest or crash"}
            overflow -> perform(state, {:wire, from, to, [overflow: overflow]})
          end
      end

    case result do
      {:error, message} when is_binary(message) -> %{state | notice: message}
      {{:error, _}, state} -> state
      {_ok, state} -> %{state | field: nil}
    end
  end

  defp typed(config, at, as, text) when as in [:text, :code],
    do: {:ok, Editor.put(config, at, text)}

  # a new key is typed as `key: value`
  defp typed(config, [:new_key], :json, text) do
    case String.split(text, ":", parts: 2) do
      [key, value] ->
        with {:ok, value} <- json(value), do: {:ok, Map.put(config, String.trim(key), value)}

      _ ->
        {:error, "a new setting is written key: value"}
    end
  end

  defp typed(config, at, :json, text) do
    if String.trim(text) == "" do
      {:ok, Editor.delete(config, at)}
    else
      with {:ok, value} <- json(text), do: {:ok, Editor.put(config, at, value)}
    end
  end

  # what a person typed, which may not be JSON
  defp json(text) do
    case Jason.decode(String.trim(text)) do
      {:ok, value} -> {:ok, value}
      {:error, error} -> {:error, "that is not JSON: #{Exception.message(error)}"}
    end
  end

  # ── the run ─────────────────────────────────────────────────────────────

  @impl true
  def handle_info({:rubedo, run, event}, %{run: run} = state) do
    state =
      case event do
        {:emit, %{from: from}, payload} ->
          count = match?(%{^from => _}, state.values) && state.values[from].count
          values = Map.put(state.values, from, %{payload: payload, count: (count || 0) + 1})
          %{state | values: values}

        {:started, path} ->
          %{state | starts: Map.update(state.starts, path, 1, &(&1 + 1))}

        {:fail, path, _reason} ->
          %{state | fails: Map.update(state.fails, path, 1, &(&1 + 1))}

        _ ->
          state
      end

    {:noreply, publish_soon(state)}
  end

  # from a run that has been stopped
  def handle_info({:rubedo, _old, _event}, state), do: {:noreply, state}

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, %{run: run} = state) when run != nil do
    if Run.alive?(run) do
      {:noreply, state}
    else
      notice = "the run stopped: boxes were crashing faster than they could be restarted"
      {:noreply, publish(%{halt(state) | notice: notice})}
    end
  end

  def handle_info({:DOWN, _ref, :process, _pid, _reason}, state), do: {:noreply, state}

  def handle_info({:tested, results}, state), do: {:noreply, publish(tested(state, results))}

  def handle_info(:publish, state), do: {:noreply, publish(state)}

  defp tested(state, results) do
    failed =
      for {name, %{passed: false} = result} <- Enum.sort(results), do: {name, why_failed(result)}

    notice =
      case {map_size(results), failed} do
        {0, _} ->
          "no tests: a test is a graph whose name begins with \"test \""

        {n, []} ->
          "tests: #{n} passed"

        {n, [{name, why} | _]} ->
          "tests: #{n - length(failed)} passed, #{length(failed)} failed. #{name}: #{why}"
      end

    %{state | tests: results, notice: notice}
  end

  defp why_failed(%{problems: [problem | _]}), do: problem.message

  defp why_failed(%{crashes: [crash | _]}),
    do: "#{Enum.join(crash.path, "/")} crashed: #{crash.reason}"

  defp why_failed(%{verdicts: verdicts, outcome: outcome}) do
    case Enum.find(verdicts, &(not &1.ok)) do
      %{path: path, message: message} -> "#{Enum.join(path, "/")}: #{message}"
      nil when elem(outcome, 0) == :budget -> "it never went quiet"
      nil -> "the run ended with #{inspect(outcome)}"
    end
  end

  defp plan(state) do
    with {:ok, plan} <- Elaborate.plan(state.library, state.root),
         :ok <- Validate.plan(plan),
         :ok <- Validate.graphs(state.library) do
      {:ok, plan}
    end
  end

  defp start_run(%{run: run} = state, _mode) when run != nil, do: {:ok, state}

  defp start_run(state, mode) do
    case plan(state) do
      {:ok, plan} ->
        {:ok, run} =
          case mode do
            :live -> Run.start(plan, watch: true)
            :debug -> Run.start(plan, watch: true, mode: :test)
            {:replay, events} -> Replay.start(plan, events, watch: true)
          end

        Process.monitor(Host.whereis(run, :supervisor))
        breaks = (state.debug && state.debug.breaks) || MapSet.new()

        state = %{
          state
          | run: run,
            plan: plan,
            values: %{},
            starts: %{},
            fails: %{},
            problems: [],
            notice: nil,
            debug: %{on: mode != :live, at: nil, breaks: breaks}
        }

        if mode != :live, do: set_breaks(state)
        {:ok, state}

      {:error, problems} ->
        {{:error, problems}, %{state | problems: problems}}
    end
  end

  # a breakpoint on a box is a breakpoint on each of its inputs
  defp set_breaks(%{run: run, plan: plan, debug: %{breaks: breaks}}) do
    ports =
      for edge <- plan.edges,
          {path, _port} = to = edge.to,
          Enum.any?(breaks, &List.starts_with?(path, &1)),
          do: to

    :ok = Scheduler.set_breaks(run, ports)
  end

  defp advance(%{run: run, debug: %{on: true} = debug} = state, opts) do
    result = Scheduler.advance(run, opts)
    {{:ok, result}, %{state | debug: %{debug | at: result}}}
  end

  defp advance(state, _opts) do
    {{:error, :not_debugging}, %{state | notice: "press d to run one step at a time"}}
  end

  defp halt(%{run: nil} = state), do: state

  defp halt(%{run: run} = state) do
    Events.unwatch(run)
    :ok = Run.stop(run)
    debug = state.debug && %{state.debug | on: false, at: nil}
    %{state | run: nil, plan: nil, debug: debug}
  end

  # The graph changed under a run: carry the change in, touching only what
  # differs. A change that leaves the graph unable to run is not carried in;
  # the run goes on as it was until the graph is whole again.
  defp reconcile(%{run: nil} = state), do: %{state | problems: []}

  defp reconcile(%{run: run} = state) do
    case plan(state) do
      {:ok, plan} ->
        {:ok, _changes} = Run.update(run, plan)
        state = %{state | plan: plan, problems: []}
        if state.debug.on, do: set_breaks(state)
        state

      {:error, problems} ->
        %{
          state
          | problems: problems,
            notice: "still running the graph as it was before this change"
        }
    end
  end

  # ── moving between graphs ───────────────────────────────────────────────

  defp open_box(state, id) do
    %Graph{nodes: nodes} = graph(state)

    case nodes do
      %{^id => node} ->
        case Library.resolve(state.library, node.kind) do
          {:graph, _inner} ->
            {:ok, leave(%{state | path: state.path ++ [id]})}

          {:kind, module} ->
            if Editor.own?(module),
              do: {:ok, %{state | opened: id, selected: MapSet.new([id]), wire: nil}},
              else: {{:error, :not_a_graph}, state}

          :unknown ->
            {{:error, :not_a_graph}, state}
        end

      _ ->
        {{:error, :no_such_box}, state}
    end
  end

  defp go_up(%{path: []} = state), do: state

  defp go_up(%{path: path} = state) do
    {outer, [was_in]} = Enum.split(path, -1)
    %{leave(%{state | path: outer}) | selected: MapSet.new([was_in])}
  end

  # going to another graph: the view starts over
  defp leave(state) do
    %{
      state
      | selected: MapSet.new(),
        wire: nil,
        opened: nil,
        palette: nil,
        pan: {0, 0},
        zoom: 1.0,
        drag: nil
    }
  end

  # ── the snapshot ────────────────────────────────────────────────────────

  defp graph(state) do
    {:ok, graph} = View.graph_at(state.library, state.root, state.path)
    graph
  end

  defp layout(state), do: Map.get(state.layouts, graph(state).name, %{})

  defp view(state), do: View.build(state.library, graph(state), state.path, layout(state))

  defp canvas(%{pan: {px, py}, zoom: zoom}, {x, y}), do: {(x - px) / zoom, (y - @bar_h - py) / zoom}

  # The path as a row of names across the bar, each a place to click.
  defp crumbs(state) do
    names = [state.root | state.path]

    {crumbs, _x} =
      names
      |> Enum.with_index()
      |> Enum.map_reduce(12, fn {name, depth}, x ->
        w = String.length(name) * @char_w + 16
        {%{label: name, path: Enum.take(state.path, depth), x: x, w: w}, x + w + 18}
      end)

    crumbs
  end

  # The rows of the panel at the side: how the one selected box, or wire, is set up.
  defp panel(%{wire: {from, to}} = state) do
    edge = Enum.find(graph(state).edges, &(&1.from == from and &1.to == to))

    edge &&
      %{
        title: "wire",
        rows: [
          heading("#{elem(from, 0)}.#{elem(from, 1)} -> #{elem(to, 0)}.#{elem(to, 1)}"),
          %{label: "capacity", text: "#{edge.capacity}", target: {:wire, from, to, :capacity}},
          %{label: "overflow", text: "#{edge.overflow}", target: {:wire, from, to, :overflow}}
        ]
      }
  end

  defp panel(state) do
    with [id] <- MapSet.to_list(state.selected),
         %Graph{nodes: %{^id => node}} <- graph(state) do
      rows =
        case Library.resolve(state.library, node.kind) do
          {:kind, module} -> editor_rows(id, Editor.for(node.kind, module, node.config))
          _ -> []
        end

      %{title: node.kind, rows: [%{label: "name", text: id, target: {:rename, id}} | rows]}
    else
      _ -> nil
    end
  end

  defp heading(text), do: %{label: text, text: "", target: nil}

  defp editor_rows(id, %{sections: sections}) do
    Enum.flat_map(sections, fn %{heading: heading, rows: rows} ->
      [heading(heading) | Enum.map(rows, &editor_row(id, &1))]
    end)
  end

  defp editor_row(id, %{label: label, at: at, value: value, as: as}) do
    text =
      cond do
        at == [:new_key] -> ""
        List.last(at) == :new -> ""
        as in [:text, :code] -> value
        true -> Jason.encode!(value)
      end

    %{label: label, text: text, target: {:config, id, at, as}}
  end

  # the rows of a box's own editor, open over the canvas
  # On a code box's page the source is not a row: it is set out below them.
  defp page_parts(%{opened: id} = state) do
    %Graph{nodes: %{^id => node}} = graph(state)
    {:kind, module} = Library.resolve(state.library, node.kind)
    editor = Editor.for(node.kind, module, node.config)
    rows = editor_rows(id, editor)

    case editor.code do
      nil -> {editor, rows}
      %{at: at} -> {editor, Enum.reject(rows, &match?(%{target: {:config, _, ^at, _}}, &1))}
    end
  end

  defp page(%{opened: nil}), do: nil

  defp page(%{opened: id} = state) do
    {editor, rows} = page_parts(state)

    code =
      case editor.code do
        nil -> nil
        %{language: language, source: source} -> %{language: language, text: source}
      end

    %{
      box: id,
      title: editor.title,
      rows: rows,
      plots: editor.plots,
      code: code,
      problem: editor.problem
    }
  end

  # a click on the source opens it in the field; anywhere else is a row's
  defp page_click(%{opened: id} = state, {_x, y} = point) do
    {editor, rows} = page_parts(state)

    case editor.code do
      %{source: source, at: at} ->
        top = code_top(length(rows))
        bottom = top + length(String.split(source, "\n")) * @code_line_h

        if y >= top - @code_line_h and y <= bottom + @code_line_h do
          field = %{
            target: {:config, id, at, :code},
            label: "source",
            text: source,
            caret: String.length(source)
          }

          %{state | field: field}
        else
          row_click(state, rows, 40, @bar_h + 56, point)
        end

      nil ->
        row_click(state, rows, 40, @bar_h + 56, point)
    end
  end

  defp snapshot(state) do
    graph = graph(state)
    view = view(state)
    breaks = (state.debug && state.debug.breaks) || MapSet.new()

    wires =
      for wire <- view.wires do
        wire
        |> Map.merge(flowing(state, graph, wire.from))
        |> Map.put(:selected, state.wire == {wire.from, wire.to})
      end

    boxes =
      for box <- view.boxes do
        at = state.path ++ [box.id]

        Map.merge(box, %{
          selected: box.id in state.selected,
          restarts: count_under(state.starts, at) - boxes_under(state.starts, at),
          fails: count_under(state.fails, at),
          break: at in breaks
        })
      end

    rubber =
      case state.drag do
        {:wire, {id, port}, to} ->
          %{outs: outs} = Enum.find(view.boxes, &(&1.id == id))
          %{at: from} = Enum.find(outs, &(&1.name == port))
          {from, to}

        _ ->
          nil
      end

    %{
      graph: view.graph,
      pinned: graph.pinned != nil,
      path: state.path,
      crumbs: crumbs(state),
      boxes: boxes,
      wires: wires,
      rubber: rubber,
      selected: Enum.sort(state.selected),
      pan: state.pan,
      zoom: state.zoom,
      size: state.size,
      panel: if(state.opened, do: nil, else: panel(state)),
      page: page(state),
      palette: state.palette && Map.put(state.palette, :items, palette_items(state)),
      field: state.field,
      running: state.run != nil,
      debug: debug(state),
      dirty: state.dirty,
      dir: state.dir,
      tests: tests(state.tests),
      problems: state.problems,
      notice: state.notice
    }
  end

  defp debug(%{debug: %{on: true, at: at}}), do: %{at: brief_result(at)}
  defp debug(_state), do: nil

  defp brief_result(nil), do: "paused before the first message"
  defp brief_result({:quiet, now}), do: "nothing left to do at #{now} ms"
  defp brief_result({:time, now}), do: "at #{now} ms"
  defp brief_result({:budget, now}), do: "at #{now} ms, still busy"

  defp brief_result({kind, %{what: :message, path: path, port: port, payload: payload}}) do
    verb = if kind == :break, do: "stopped before", else: "delivered"
    "#{verb} #{brief(payload)} at #{Enum.join(path, "/")}.#{port}"
  end

  defp brief_result({_kind, %{what: :replay, path: path, port: port, payload: payload}}) do
    "#{Enum.join(path, "/")}.#{port} said #{brief(payload)} again"
  end

  defp brief_result({_kind, %{what: what, path: path}}), do: "#{what} at #{Enum.join(path, "/")}"

  defp tests(nil), do: nil
  defp tests(:running), do: :running
  defp tests(results), do: Map.new(results, fn {name, result} -> {name, result.passed} end)

  # What has last gone down a wire, and how many messages in all.
  defp flowing(%{plan: nil}, _graph, _from), do: %{value: nil, count: 0}

  defp flowing(state, graph, from) do
    seen =
      for source <- View.sources(state.plan, graph, state.library, state.path, from),
          %{^source => seen} <- [state.values],
          do: seen

    case seen do
      [] ->
        %{value: nil, count: 0}

      seen ->
        # with several feeders, show the one that has said most; it is a
        # summary, and the count is exact
        %{payload: payload} = Enum.max_by(seen, & &1.count)
        %{value: brief(payload), count: seen |> Enum.map(& &1.count) |> Enum.sum()}
    end
  end

  defp brief(payload) do
    text = inspect(payload, limit: 4, printable_limit: 16)
    if String.length(text) > 18, do: String.slice(text, 0, 17) <> "…", else: text
  end

  # A count for a box and everything inside it: what a closed box shows is
  # the sum of what its inside would.
  defp count_under(counts, at) do
    for {path, n} <- counts, List.starts_with?(path, at), reduce: 0, do: (total -> total + n)
  end

  defp boxes_under(counts, at),
    do: Enum.count(counts, fn {path, _} -> List.starts_with?(path, at) end)

  defp publish(state) do
    Scenic.PubSub.publish(@source, snapshot(state))
    %{state | publish_due: false}
  end

  # For things that change many times a second: tell the window soon, once.
  defp publish_soon(%{publish_due: true} = state), do: state

  defp publish_soon(state) do
    Process.send_after(self(), :publish, @publish_ms)
    %{state | publish_due: true}
  end

  @doc false
  def recorder(run), do: Recorder.events(run)
end
