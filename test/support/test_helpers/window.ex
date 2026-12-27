defmodule Rubedo.TestHelpers.Window do
  @moduledoc """
  Drive Rubedo through its window.

  Clicks, drags, scrolls and keys enter through the Scenic driver, so they
  take the same road as real input. What comes back is read from Scenic's
  semantic table (what was drawn) and from `Rubedo.Semantic` (where it is).

  Nothing here sleeps for a fixed time to let things settle. `await/3` polls
  a condition until it holds or the time runs out.
  """

  alias Rubedo.{API, Semantic}

  @viewport :main_viewport
  @size {1280, 800}

  # ── starting ────────────────────────────────────────────────────────────

  @doc """
  A fresh session in a window. The window is opened once and reused; every
  call resets the session, so no scenario sees another's graphs or run.
  """
  def start(opts \\ []) do
    :ok = API.reset(opts)
    :ok = API.open_window(size: @size)

    # the window follows the session a moment later
    await(
      fn ->
        match?(%{running: false, notice: nil, tests: nil}, drawn(:rubedo_status)) and
          match?(%{path: [], dirty: false}, drawn(:rubedo_path)) and
          field() == nil and palette() == nil and page() == nil and
          drawn_boxes() ==
            Enum.sort(for(%{role: :box, label: label} <- Semantic.nodes(), do: label))
      end,
      10_000,
      fn ->
        "the window shows boxes #{inspect(drawn_boxes())}, path #{inspect(drawn(:rubedo_path))}"
      end
    )

    :ok
  end

  @doc """
  The data of a graph file, written briefly: boxes as `{name, kind}` or
  `{name, kind, config}`, wires as `{{box, port}, {box, port}}` with
  `capacity:` and `overflow:` after them if wanted.
  """
  def graph(name, boxes, wires) do
    nodes =
      Map.new(boxes, fn
        {id, kind} -> {id, %{"kind" => kind, "config" => %{}}}
        {id, kind, config} -> {id, %{"kind" => kind, "config" => config}}
      end)

    edges =
      Enum.map(wires, fn
        {{a, out}, {b, into}} ->
          %{"from" => [a, out], "to" => [b, into]}

        {{a, out}, {b, into}, opts} ->
          Enum.into(opts, %{"from" => [a, out], "to" => [b, into]}, fn {k, v} ->
            {to_string(k), v}
          end)
      end)

    %{"rubedo" => 1, "name" => name, "nodes" => nodes, "edges" => edges}
  end

  # ── input ───────────────────────────────────────────────────────────────

  def click({x, y}) do
    press({x, y})
    release({x, y})
  end

  def double_click(point) do
    click(point)
    click(point)
  end

  def press({x, y}), do: send_input({:cursor_button, {:btn_left, 1, [], {x * 1.0, y * 1.0}}})
  def release({x, y}), do: send_input({:cursor_button, {:btn_left, 0, [], {x * 1.0, y * 1.0}}})
  def move({x, y}), do: send_input({:cursor_pos, {x * 1.0, y * 1.0}})

  @doc "Press at `from`, move to `to` in a few steps, let go."
  def drag({fx, fy} = from, {tx, ty} = to) do
    press(from)
    for step <- 1..4, do: move({fx + (tx - fx) * step / 4, fy + (ty - fy) * step / 4})
    release(to)
  end

  @doc "Turn the wheel `notches` at a point: positive is away from you."
  def wheel({x, y}, notches) do
    send_input({:cursor_scroll, {{0.0, notches * 1.0}, {x * 1.0, y * 1.0}}})
  end

  @doc "Press and release a key, by Scenic's name for it (`:key_space`), with `mods` held (`[:ctrl]`)."
  def key(key, mods \\ []) do
    send_input({:key, {key, 1, mods}})
    send_input({:key, {key, 0, mods}})
  end

  @doc "Type text, as a keyboard would send it: one character at a time."
  def type(text) do
    for char <- String.graphemes(text), do: send_input({:codepoint, {char, []}})
    :ok
  end

  @doc "Click with shift held."
  def shift_click({x, y}) do
    send_input({:cursor_button, {:btn_left, 1, [:shift], {x * 1.0, y * 1.0}}})
    send_input({:cursor_button, {:btn_left, 0, [:shift], {x * 1.0, y * 1.0}}})
  end

  @doc "Drag from an output port to an input port: `wire_up({\"a\", \"out\"}, {\"b\", \"in\"})`."
  def wire_up({from, out}, {to, into}) do
    drag(port(from, :out, out), port(to, :in, into))
  end

  @doc "Where a port of a box is in the window."
  def port(box, side, name) do
    %{ports: %{^side => %{^name => point}}} = Semantic.node({:box, box})
    point
  end

  @doc "The rows of the panel at the side, or of an open editor: `[{label, text}]`."
  def rows do
    for %{id: {:row, _}, label: label, text: text} <- Semantic.nodes(), do: {label, text}
  end

  @doc "The rows as they were drawn, to check the window shows what the workspace holds."
  def drawn_rows,
    do:
      for(
        %{label: label, text: text} <- (drawn(:rubedo_panel) || %{rows: []}).rows,
        do: {label, text}
      )

  @doc "Click the row with this label."
  def click_row(label) do
    %{bounds: %{x: x, y: y, w: w, h: h}} =
      Enum.find(Semantic.nodes(), &match?(%{id: {:row, _}, role: :row, label: ^label}, &1))

    click({x + w / 2, y + h / 2})
  end

  @doc "Click a row, replace what it holds with `text`, and keep it."
  def set_row(label, text) do
    click_row(label)
    %{text: old} = await(fn -> field() end)
    for _ <- 1..String.length(old)//1, do: key(:key_backspace)
    type(text)
    key(:key_enter)

    await(fn -> field() == nil end, 2_000, fn ->
      "the field still holds #{inspect(field())}; #{inspect(status())}"
    end)
  end

  @doc "The source on a code box's page: `%{label:, text:, problem:}`, or nil."
  def code, do: drawn(:rubedo_code)

  @doc "Click the source on a code box's page, replace it with `text`, and keep it."
  def set_code(text) do
    %{bounds: %{x: x, y: y}} = Semantic.node(:code)
    click({x + 200, y + 8})
    %{text: old} = await(fn -> field() end)
    for _ <- 1..String.length(old)//1, do: key(:key_backspace)
    type(text)
    key(:key_enter, [:ctrl])
    await(fn -> field() == nil end)
  end

  @doc "The text being typed: `%{label:, text:, caret:}`, or nil."
  def field, do: drawn(:rubedo_field)

  @doc "The kinds the open palette offers, or nil when it is closed."
  def palette, do: (drawn(:rubedo_palette) || %{})[:items]

  @doc "Open the palette and click a kind in it."
  def add(kind) do
    key(:key_a)
    await(fn -> palette() end)
    %{bounds: %{x: x, y: y, w: w, h: h}} = Semantic.node({:palette, kind})
    click({x + w / 2, y + h / 2})
    await(fn -> palette() == nil end)
  end

  @doc "The middle of a wire, where a click selects it."
  def wire_middle({from, out} = a, {to, into} = b) do
    {ax, ay} = port(from, :out, out)
    {bx, by} = port(to, :in, into)
    _ = {a, b}
    # level at both ends, so the middle of the curve is the middle of the two
    {(ax + bx) / 2, (ay + by) / 2}
  end

  @doc "A box's own editor, when one is open: `%{label:, box:, plots:}`."
  def page, do: drawn(:rubedo_page)

  defp send_input(event) do
    {:ok, :sent} = ScenicMcp.Tools.send_input(event)
    settle()
  end

  defp settle do
    # the driver hands events to the viewport, the viewport to the root
    # scene, the root scene to the workspace: ask each in turn
    {:ok, driver} = ScenicMcp.Tools.driver_pid()
    :sys.get_state(driver)
    :sys.get_state(Process.whereis(@viewport))
    Process.sleep(10)
    Semantic.nodes()
    :ok
  end

  # ── what is on screen ───────────────────────────────────────────────────

  @doc "The names of the boxes drawn, sorted."
  def drawn_boxes do
    Enum.sort(for %{id: {:rubedo_box, id}} <- elements(), do: id)
  end

  @doc "What was drawn about a box: `%{label:, kind:, graph?:, selected:, restarts:}`, or nil."
  def box(id) do
    # Scenic replaces a graph's summary when the graph is pushed, and for a
    # moment between the two the box is in neither: ask until it is there
    await(fn -> drawn({:rubedo_box, id}) end, 2_000, fn ->
      "no box named #{id} is drawn: #{inspect(drawn_boxes())}"
    end)
  end

  @doc "What was drawn about the wire between two ports: `%{value:, count:}`, or nil."
  def wire(from, to), do: drawn({:rubedo_wire, from, to})

  @doc "The path of graphs shown in the bar, as one string."
  def path, do: (drawn(:rubedo_path) || %{})[:label]

  @doc "The status line: `%{running:, notice:, problems:}`."
  def status, do: drawn(:rubedo_status)

  @doc "Every string on screen, in no particular order."
  def all_text, do: ScenicMcp.Query.rendered_text_list()

  @doc "Where a box is in the window, in pixels: `%{x:, y:, w:, h:}`."
  def bounds(id) do
    %{bounds: bounds} = Semantic.node({:box, id})
    bounds
  end

  @doc "The middle of a box's title, where a click selects it and a drag moves it."
  def title_of(id) do
    %{x: x, y: y, w: w} = bounds(id)
    {x + w / 2, y + 12}
  end

  @doc "A point in the window with nothing under it."
  def empty_point, do: {600, 620}

  def size, do: @size

  defp drawn(id) do
    Enum.find_value(elements(), fn
      %{id: ^id, semantic: semantic} -> semantic
      _ -> nil
    end)
  end

  # What every graph on screen declared about its primitives. Scenic keeps
  # one summary per graph and replaces it each time the graph is pushed, so
  # this is always what is drawn now.
  defp elements do
    {:ok, %{semantic_table: table}} = Scenic.ViewPort.info(@viewport)

    for {_graph, %{elements: elements}} <- :ets.tab2list(table),
        {_id, element} <- elements,
        do: element
  end

  # ── waiting ─────────────────────────────────────────────────────────────

  @doc "Wait until `condition` returns something truthy and return it. Raises with `describe` when it does not in time."
  def await(condition, timeout \\ 5_000, describe \\ nil) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(condition, deadline, describe)
  end

  defp do_await(condition, deadline, describe) do
    case condition.() do
      falsy when falsy in [nil, false] ->
        if System.monotonic_time(:millisecond) > deadline do
          detail = if describe, do: ": " <> describe.(), else: ""
          raise "the condition did not hold in time" <> detail
        else
          Process.sleep(15)
          do_await(condition, deadline, describe)
        end

      value ->
        value
    end
  end
end
