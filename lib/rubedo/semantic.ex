defmodule Rubedo.Semantic do
  @moduledoc """
  What is on screen, described by meaning instead of pixels.

  Every box and every wire of the graph on show is a node here, with what it
  is called, what state it is in, and where it is in the window; so are the
  rows of the panel, the entries of the palette and the text being typed.
  This is the surface for anything that needs to understand Rubedo without
  looking at a picture of it: tests, Scenic MCP, an accessibility bridge.

      Rubedo.Semantic.nodes()
      #=> [%{id: {:box, "tick"}, role: :box, label: "tick", kind: "inject",
      #      graph?: false, selected: false, bounds: %{x: 60, y: 94, ...}}, ...]

  The same facts are attached to what Scenic is given to draw, so Scenic's
  own semantic table carries them too.
  """

  alias Rubedo.Runtime.Workspace

  @type id ::
          {:box, binary}
          | {:wire, {binary, binary}, {binary, binary}}
          | {:row, non_neg_integer}
          | {:palette, binary}
          | :path
          | :status
          | :field

  @doc "Every node on screen."
  @spec nodes() :: [map]
  def nodes, do: describe(Workspace.snapshot())

  @doc "One node, or nil."
  @spec node(id) :: map | nil
  def node(id), do: Enum.find(nodes(), &(&1.id == id))

  @doc false
  # Also used by the window, which draws from a snapshot it was sent.
  def describe(snapshot) do
    [path(snapshot)] ++
      Enum.map(snapshot.boxes, &box(&1, snapshot)) ++
      Enum.map(snapshot.wires, &wire/1) ++
      rows(snapshot) ++ palette(snapshot) ++ field(snapshot) ++ [status(snapshot)]
  end

  defp path(snapshot) do
    %{
      id: :path,
      role: :path,
      label: Enum.map_join(snapshot.crumbs, " / ", & &1.label),
      graph: snapshot.graph,
      path: snapshot.path,
      pinned: snapshot.pinned,
      dirty: snapshot.dirty
    }
  end

  defp box(box, %{pan: {px, py}, zoom: zoom}) do
    top = Workspace.bar_height()
    pixel = fn {x, y} -> {x * zoom + px, y * zoom + py + top} end
    ports = fn ports -> Map.new(ports, &{&1.name, pixel.(&1.at)}) end

    %{
      id: {:box, box.id},
      role: :box,
      label: box.id,
      kind: box.kind,
      graph?: box.graph?,
      editor?: box.editor?,
      selected: box.selected,
      problem: box.problem,
      restarts: box.restarts,
      fails: box.fails,
      break: box.break,
      inputs: Enum.map(box.ins, & &1.name),
      outputs: Enum.map(box.outs, & &1.name),
      types: Map.new(box.ins ++ box.outs, &{&1.name, &1.type}),
      # where each port is, in window pixels
      ports: %{in: ports.(box.ins), out: ports.(box.outs)},
      # in window pixels
      bounds: %{x: box.x * zoom + px, y: box.y * zoom + py + top, w: box.w * zoom, h: box.h * zoom}
    }
  end

  defp wire(wire) do
    %{
      id: {:wire, wire.from, wire.to},
      role: :wire,
      from: wire.from,
      to: wire.to,
      value: wire.value,
      count: wire.count,
      capacity: wire.capacity,
      overflow: wire.overflow,
      verdict: wire.verdict,
      selected: wire.selected
    }
  end

  # the rows of the panel at the side, or of a box's own editor
  defp rows(%{page: %{rows: rows} = page}) do
    top = Workspace.bar_height() + 56

    [
      %{
        id: :page,
        role: :page,
        label: page.title,
        box: page.box,
        plots: page.plots,
        problem: page.problem
      }
      | rows(rows, 40, top, 640)
    ] ++ code(page, length(rows))
  end

  defp rows(%{panel: %{rows: rows}, size: {w, _h}}) do
    rows(rows, w - Workspace.panel_width(), Workspace.bar_height() + 8, Workspace.panel_width())
  end

  defp rows(_snapshot), do: []

  # the source of a code box, set out below the rows of its page
  defp code(%{code: nil}, _rows), do: []

  defp code(%{code: %{language: language, text: text}, problem: problem}, rows) do
    lines = length(String.split(text, "\n"))

    [
      %{
        id: :code,
        role: :code,
        label: language,
        text: text,
        problem: problem,
        bounds: %{
          x: 40,
          y: Workspace.code_top(rows),
          w: 1000,
          h: lines * Workspace.code_line_height()
        }
      }
    ]
  end

  defp rows(rows, left, top, width) do
    h = Workspace.row_height()

    for {row, index} <- Enum.with_index(rows) do
      %{
        id: {:row, index},
        role: if(row.target, do: :row, else: :heading),
        label: row.label,
        text: row.text,
        bounds: %{x: left, y: top + index * h, w: width, h: h}
      }
    end
  end

  defp palette(%{palette: %{items: items, x: x, y: y}}) do
    h = Workspace.row_height()

    for {kind, index} <- Enum.with_index(items) do
      %{
        id: {:palette, kind},
        role: :palette_item,
        label: kind,
        bounds: %{x: x, y: y + index * h, w: Workspace.palette_width(), h: h}
      }
    end
  end

  defp palette(_snapshot), do: []

  defp field(%{field: %{label: label, text: text, caret: caret}}) do
    [%{id: :field, role: :textbox, label: label, text: text, caret: caret}]
  end

  defp field(_snapshot), do: []

  defp status(snapshot) do
    %{
      id: :status,
      role: :status,
      running: snapshot.running,
      debug: snapshot.debug,
      tests: snapshot.tests,
      notice: snapshot.notice,
      problems: Enum.map(snapshot.problems, & &1.message)
    }
  end
end
