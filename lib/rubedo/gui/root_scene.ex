defmodule Rubedo.GUI.RootScene do
  @moduledoc """
  The window's root scene, and the only place input enters Rubedo.

  It passes every click, drag, scroll and key to the workspace in the order
  it arrived, and decides nothing itself. What it draws is the snapshot the
  workspace publishes: a bar across the top with the path of open graphs,
  and under it the canvas with the boxes and wires of the graph on show.

  The canvas is one group, panned and zoomed as a whole, so everything
  inside it is drawn in the canvas's own coordinates.

  Every box and wire carries its semantic description (see
  `Rubedo.Semantic`), so what is on screen can be read back from Scenic.
  """

  use Scenic.Scene

  import Scenic.Primitives,
    only: [rect: 3, rrect: 3, circle: 3, text: 3, path: 3, group: 3, line: 3]

  alias Rubedo.Core.{Kind, View}
  alias Rubedo.GUI.Theme
  alias Rubedo.Runtime.Workspace
  alias Scenic.Graph

  @font_size 14
  @small 12
  # the width of a letter at @font_size
  @letter_w 8.4

  @impl Scenic.Scene
  def init(scene, _args, _opts) do
    request_input(scene, [:key, :codepoint, :viewport])
    capture_input(scene, [:cursor_button, :cursor_scroll, :cursor_pos])
    Scenic.PubSub.subscribe(Workspace.source())
    Workspace.resize(scene.viewport.size)

    %{boxes: _} = snapshot = Scenic.PubSub.get(Workspace.source())
    scene = assign(scene, size: scene.viewport.size, snapshot: snapshot, down: false)
    {:ok, draw(scene)}
  end

  @impl Scenic.Scene
  def handle_input({:viewport, {:reshape, size}}, _id, scene) do
    Workspace.resize(size)
    {:noreply, scene |> assign(size: size) |> draw()}
  end

  def handle_input({:cursor_button, {:btn_left, 1, mods, position}}, _id, scene) do
    Workspace.pointer_down(position, mods)
    {:noreply, assign(scene, down: true)}
  end

  def handle_input({:cursor_button, {:btn_left, 0, _mods, position}}, _id, scene) do
    Workspace.pointer_up(position)
    {:noreply, assign(scene, down: false)}
  end

  # The pointer moves hundreds of times a second. It matters only while the
  # button is held, which is a drag.
  def handle_input({:cursor_pos, position}, _id, %{assigns: %{down: true}} = scene) do
    Workspace.pointer_move(position)
    {:noreply, scene}
  end

  def handle_input({:cursor_scroll, {{_dx, dy}, position}}, _id, scene) do
    if dy != 0, do: Workspace.scroll(position, dy)
    {:noreply, scene}
  end

  # a press, or the key held down and repeating
  def handle_input({:key, {key, state, mods}}, _id, scene) when state in [1, 2] do
    Workspace.key(key, mods)
    {:noreply, scene}
  end

  def handle_input({:codepoint, {char, _mods}}, _id, scene) do
    Workspace.codepoint(char)
    {:noreply, scene}
  end

  # key releases, other buttons, the pointer leaving
  def handle_input(_event, _id, scene), do: {:noreply, scene}

  @impl GenServer
  def handle_info({{Scenic.PubSub, :data}, {_source, snapshot, _time}}, scene) do
    {:noreply, scene |> assign(snapshot: snapshot) |> draw()}
  end

  # ── drawing ─────────────────────────────────────────────────────────────

  defp draw(scene) do
    %{size: {w, h}, snapshot: snapshot} = scene.assigns
    {px, py} = snapshot.pan
    bar = Workspace.bar_height()
    described = Rubedo.Semantic.describe(snapshot)

    graph =
      Graph.build(font: :mono, font_size: @font_size)
      |> rect({w, h}, fill: Theme.color(:bg))
      |> canvas(snapshot, {px, py + bar})
      |> page(snapshot, w, h)
      |> panel(snapshot, described, w, h)
      |> bar(snapshot, described, w)
      |> status(snapshot, described, w, h)
      |> palette(snapshot, described)
      |> field(snapshot, w, h)

    push_graph(scene, graph)
  end

  # a box's own editor is open over the canvas
  defp canvas(graph, %{page: page}, _at) when page != nil, do: graph

  defp canvas(graph, snapshot, at) do
    group(
      graph,
      fn g ->
        g = Enum.reduce(snapshot.wires, g, &wire/2)
        g = Enum.reduce(snapshot.boxes, g, &box/2)
        rubber(g, snapshot.rubber)
      end,
      translate: at,
      scale: snapshot.zoom
    )
  end

  defp rubber(graph, nil), do: graph

  defp rubber(graph, {a, b}) do
    {{ax, ay}, {c1x, c1y}, {c2x, c2y}, {bx, by}} = View.curve(a, b)

    path(graph, [:begin, {:move_to, ax, ay}, {:bezier_to, c1x, c1y, c2x, c2y, bx, by}],
      stroke: {2, Theme.color(:box_selected)}
    )
  end

  defp bar(graph, snapshot, described, w) do
    bar = Workspace.bar_height()
    last = length(snapshot.crumbs) - 1

    graph =
      graph
      |> rect({w, bar},
        fill: Theme.color(:bar),
        id: :rubedo_path,
        semantic: Enum.find(described, &(&1.id == :path))
      )
      |> line({{0, bar}, {w, bar}}, stroke: {1, Theme.color(:box_border)})

    marks =
      [snapshot.pinned && "pinned", snapshot.dirty && "unsaved"]
      |> Enum.filter(& &1)
      |> Enum.join("  ")

    graph =
      text(graph, marks,
        translate: {w - 12, 22},
        fill: Theme.color(:dim),
        font_size: @small,
        text_align: :right
      )

    snapshot.crumbs
    |> Enum.with_index()
    |> Enum.reduce(graph, fn {%{label: label, x: x, w: cw}, at}, g ->
      color = if at == last, do: Theme.color(:crumb_here), else: Theme.color(:bar_text)
      g = text(g, label, translate: {x + 8, 22}, fill: color)
      if at == last, do: g, else: text(g, "/", translate: {x + cw + 5, 22}, fill: Theme.color(:dim))
    end)
  end

  defp status(graph, snapshot, described, w, h) do
    {label, color} =
      cond do
        snapshot.notice ->
          {snapshot.notice, Theme.color(:problem)}

        snapshot.problems != [] ->
          {hd(snapshot.problems).message, Theme.color(:problem)}

        snapshot.debug ->
          {"stepping: #{snapshot.debug.at}   n: step   c: continue   b: breakpoint   d: stop",
           Theme.color(:running)}

        snapshot.running ->
          {"running   space: stop", Theme.color(:running)}

        true ->
          {"stopped   space: run   d: step   t: test   a: add   g: group   ctrl-z: undo   ctrl-s: save",
           Theme.color(:stopped)}
      end

    graph
    |> rect({w, 24},
      translate: {0, h - 24},
      fill: Theme.color(:bar),
      id: :rubedo_status,
      semantic: Enum.find(described, &(&1.id == :status))
    )
    |> text(clip(label, w - 24, 7.3), translate: {12, h - 7}, fill: color, font_size: @small)
  end

  defp clip(text, width, char_w) do
    most = max(trunc(width / char_w), 4)
    text = String.replace(text, "\n", " ")
    if String.length(text) > most, do: String.slice(text, 0, most - 1) <> "…", else: text
  end

  # ── the panel, the palette, the field ───────────────────────────────────

  defp panel(graph, %{panel: nil}, _described, _w, _h), do: graph

  defp panel(graph, %{panel: panel}, described, w, h) do
    pw = Workspace.panel_width()
    left = w - pw
    top = Workspace.bar_height()
    rows = Enum.filter(described, &match?({:row, _}, &1.id))

    graph
    |> rect({pw, h - top - 24},
      translate: {left, top},
      fill: Theme.color(:bar),
      id: :rubedo_panel,
      semantic: %{title: panel.title, rows: Enum.map(rows, &Map.take(&1, [:label, :text, :role]))}
    )
    |> line({{left, top}, {left, h - 24}}, stroke: {1, Theme.color(:box_border)})
    |> rows(rows, pw)
  end

  defp rows(graph, rows, width) do
    Enum.reduce(rows, graph, fn %{label: label, text: text, role: role, bounds: %{x: x, y: y}}, g ->
      if role == :heading do
        text(g, clip(label, width - 20, 7.3),
          translate: {x + 10, y + 15},
          fill: Theme.color(:crumb_here),
          font_size: @small
        )
      else
        g
        |> text(clip(label, 110, 7.3),
          translate: {x + 10, y + 15},
          fill: Theme.color(:dim),
          font_size: @small
        )
        |> text(clip(text, width - 140, 7.3),
          translate: {x + 130, y + 15},
          fill: Theme.color(:text),
          font_size: @small
        )
      end
    end)
  end

  defp page(graph, %{page: nil}, _w, _h), do: graph

  defp page(graph, %{page: page} = snapshot, w, _h) do
    top = Workspace.bar_height()
    described = Rubedo.Semantic.describe(snapshot)
    rows = Enum.filter(described, &match?({:row, _}, &1.id))

    graph
    |> text("#{page.box}  (#{page.title})   esc: back",
      translate: {40, top + 34},
      fill: Theme.color(:text),
      id: :rubedo_page,
      semantic: Enum.find(described, &(&1.id == :page))
    )
    |> rows(rows, 640)
    |> plots(page.plots, w - 420, top + 56)
    |> code(Enum.find(described, &(&1.id == :code)), w)
  end

  # The source of a code box: every line of it, numbered, and under it what
  # the language says is wrong with it.
  defp code(graph, nil, _w), do: graph

  defp code(graph, %{label: language, text: source, problem: problem, bounds: bounds} = node, w) do
    %{x: x, y: y, h: h} = bounds
    line_h = Workspace.code_line_height()
    lines = String.split(source, "\n")

    graph =
      graph
      |> text("source  (#{language})   click to edit",
        translate: {x + 10, y - 16},
        fill: Theme.color(:crumb_here),
        font_size: @small
      )
      |> rrect({w - 2 * x, h + 16, 4},
        translate: {x, y - 4},
        fill: Theme.color(:box),
        stroke: {1, Theme.color(:box_border)},
        id: :rubedo_code,
        semantic: Map.take(node, [:label, :text, :problem])
      )

    graph =
      lines
      |> Enum.with_index(1)
      |> Enum.reduce(graph, fn {line, n}, g ->
        at = y + (n - 1) * line_h + 14

        g
        |> text("#{n}",
          translate: {x + 34, at},
          fill: Theme.color(:dim),
          font_size: @small,
          text_align: :right
        )
        |> source_line(line, {x + 50, at})
      end)

    case problem do
      nil ->
        graph

      message ->
        text(graph, clip(message, w - 2 * x, 7.3),
          translate: {x + 10, y + h + 34},
          fill: Theme.color(:box_problem),
          font_size: @small
        )
    end
  end

  # A plot is a set of named shapes over a range: each shape a list of
  # points `[x, height]`, height from 0 to 1.
  defp plots(graph, plots, left, top) do
    plots
    |> Enum.with_index()
    |> Enum.reduce(graph, fn {%{label: label, range: {low, high}, sets: sets}, index}, g ->
      {pw, ph} = {380, 90}
      y0 = top + index * (ph + 40)

      scale = fn [x, height] ->
        {left + (x - low) / max(high - low, 1.0e-9) * pw, y0 + ph - height * ph}
      end

      g =
        g
        |> text("#{label}  #{low} to #{high}",
          translate: {left, y0 - 6},
          fill: Theme.color(:dim),
          font_size: @small
        )
        |> rect({pw, ph}, translate: {left, y0}, stroke: {1, Theme.color(:box_border)})

      sets
      |> Enum.with_index()
      |> Enum.reduce(g, fn {{name, points}, n}, g ->
        [{fx, fy} | rest] = Enum.map(points, scale)

        color =
          Enum.at([:wire_live, :running, :value, :port_fail, :crumb_here], rem(n, 5))
          |> Theme.color()

        {lx, _} = scale.(Enum.max_by(points, fn [_x, height] -> height end))

        g
        |> path([:begin, {:move_to, fx, fy} | Enum.map(rest, fn {x, y} -> {:line_to, x, y} end)],
          stroke: {2, color}
        )
        |> text(name,
          translate: {lx, y0 + ph + 14},
          fill: color,
          font_size: @small,
          text_align: :center
        )
      end)
    end)
  end

  defp palette(graph, %{palette: nil}, _described), do: graph

  defp palette(graph, %{palette: %{x: x, y: y, items: items}}, described) do
    pw = Workspace.palette_width()
    rh = Workspace.row_height()

    graph =
      rrect(graph, {pw, length(items) * rh + 8, 4},
        translate: {x, y - 4},
        fill: Theme.color(:box),
        stroke: {1, Theme.color(:box_selected)},
        id: :rubedo_palette,
        semantic: %{items: items}
      )

    described
    |> Enum.filter(&match?({:palette, _}, &1.id))
    |> Enum.reduce(graph, fn %{label: label, bounds: %{x: ix, y: iy}}, g ->
      text(g, label, translate: {ix + 10, iy + 15}, fill: Theme.color(:text), font_size: @small)
    end)
  end

  defp field(graph, %{field: nil}, _w, _h), do: graph

  defp field(graph, %{field: %{label: label, text: text, caret: caret}}, w, h) do
    lines = String.split(text, "\n")
    fw = min(w - 80, 760)
    fh = max(length(lines), 1) * 18 + 54
    {x, y} = {(w - fw) / 2, max((h - fh) / 2, 60)}

    # the caret is after `caret` characters: on which line, and how far along it
    before = String.slice(text, 0, caret)
    caret_line = length(String.split(before, "\n")) - 1
    caret_col = before |> String.split("\n") |> List.last() |> String.length()

    graph =
      graph
      |> rrect({fw, fh, 6},
        translate: {x, y},
        fill: Theme.color(:box),
        stroke: {2, Theme.color(:box_selected)},
        id: :rubedo_field,
        semantic: %{label: label, text: text, caret: caret}
      )
      |> text("#{label}   enter: keep   esc: leave as it was",
        translate: {x + 12, y + 20},
        fill: Theme.color(:dim),
        font_size: @small
      )

    lines
    |> Enum.with_index()
    |> Enum.reduce(graph, fn {line, n}, g ->
      source_line(g, line, {x + 12, y + 46 + n * 18})
    end)
    |> rect({2, 16},
      translate: {x + 12 + caret_col * @letter_w, y + 33 + caret_line * 18},
      fill: Theme.color(:box_selected)
    )
  end

  # A line of source. The spaces it begins with are not drawn as text, which
  # would drop them; the rest is moved along by as many letters instead.
  defp source_line(graph, line, {x, y}) do
    rest = String.trim_leading(line, " ")
    indent = String.length(line) - String.length(rest)
    text(graph, rest, translate: {x + indent * @letter_w, y}, fill: Theme.color(:text))
  end

  # ── wires and boxes ─────────────────────────────────────────────────────

  defp wire(%{a: a, b: b} = wire, graph) do
    live = wire.count > 0

    color =
      cond do
        wire.selected -> Theme.color(:box_selected)
        wire.verdict == :refused -> Theme.color(:port_fail)
        live -> Theme.color(:wire_live)
        true -> Theme.color(:wire)
      end

    {{ax, ay}, {c1x, c1y}, {c2x, c2y}, {bx, by}} = View.curve(a, b)

    graph =
      path(
        graph,
        [:begin, {:move_to, ax, ay}, {:bezier_to, c1x, c1y, c2x, c2y, bx, by}],
        stroke: {if(wire.selected, do: 3, else: 2), color},
        id: {:rubedo_wire, wire.from, wire.to},
        semantic: %{
          id: {:wire, wire.from, wire.to},
          role: :wire,
          value: wire.value,
          count: wire.count,
          verdict: wire.verdict,
          selected: wire.selected,
          capacity: wire.capacity,
          overflow: wire.overflow
        }
      )

    {mx, my} = View.middle(a, b)

    cond do
      # what last went down the wire, at its middle
      live ->
        label = wire.value
        lw = String.length(label) * 7.3 + 10

        graph
        |> rrect({lw, 18, 4},
          translate: {mx - lw / 2, my - 9},
          fill: Theme.color(:value_bg),
          stroke: {1, color}
        )
        |> text(label,
          translate: {mx - lw / 2 + 5, my + 4},
          fill: Theme.color(:value),
          font_size: @small
        )

      # a wire whose messages are checked as they arrive wears a mark saying so
      wire.verdict == :checked ->
        circle(graph, 4, translate: {mx, my}, fill: Theme.color(:box_problem))

      true ->
        graph
    end
  end

  defp box(%{x: x, y: y, w: w, h: h} = box, graph) do
    title_h = View.title_height()

    border =
      cond do
        box.selected -> {2, Theme.color(:box_selected)}
        box.problem -> {2, Theme.color(:box_problem)}
        true -> {1, Theme.color(:box_border)}
      end

    title = if box.graph?, do: Theme.color(:box_graph_title), else: Theme.color(:box_title)
    name = if box.graph? or box.editor?, do: box.id <> " >", else: box.id
    kind = if box.id == box.kind, do: "", else: box.kind

    graph
    |> group(
      fn g ->
        g
        |> rrect({w, h, 6},
          fill: Theme.color(:box),
          id: {:rubedo_box, box.id},
          semantic: %{
            id: {:box, box.id},
            role: :box,
            label: box.id,
            kind: box.kind,
            graph?: box.graph?,
            editor?: box.editor?,
            selected: box.selected,
            restarts: box.restarts,
            fails: box.fails,
            break: box.break,
            problem: box.problem
          }
        )
        |> rrect({w, title_h, 6}, fill: title)
        |> rrect({w, h, 6}, stroke: border)
        |> text(name, translate: {10, 19}, fill: Theme.color(:text))
        |> text(kind,
          translate: {w - 10, 19},
          fill: Theme.color(:dim),
          font_size: @small,
          text_align: :right
        )
        |> badges(box, w, h)
        |> problem(box, h)
      end,
      translate: {x, y}
    )
    |> ports(box.ins, :in)
    |> ports(box.outs, :out)
  end

  # under a box: what has gone wrong in it, or in anything inside it
  defp badges(graph, box, w, h) do
    words =
      [
        box.restarts > 0 && "restarted #{box.restarts}",
        box.fails > 0 && "failed #{box.fails}"
      ]
      |> Enum.filter(& &1)
      |> Enum.join("  ")

    graph =
      if box.break,
        do: circle(graph, 5, translate: {-2, -2}, fill: Theme.color(:port_fail)),
        else: graph

    if words == "",
      do: graph,
      else:
        text(graph, words,
          translate: {w / 2, h + 14},
          fill: Theme.color(:problem),
          font_size: @small,
          text_align: :center
        )
  end

  defp problem(graph, %{problem: nil}, _h), do: graph

  defp problem(graph, %{problem: message}, h) do
    text(graph, message, translate: {0, h + 28}, fill: Theme.color(:box_problem), font_size: @small)
  end

  defp ports(graph, ports, side) do
    r = View.port_radius()

    Enum.reduce(ports, graph, fn %{name: name, at: {x, y}} = port, g ->
      color = if name == Kind.fail_port(), do: Theme.color(:port_fail), else: Theme.color(:port)
      {dx, align} = if side == :in, do: {r + 5, :left}, else: {-(r + 5), :right}
      label = View.port_label(port)

      g
      |> circle(r, translate: {x, y}, fill: Theme.color(:bg), stroke: {2, color})
      |> text(label,
        translate: {x + dx, y + 4},
        fill: Theme.color(:dim),
        font_size: @small,
        text_align: align
      )
    end)
  end
end
