defmodule Rubedo.Core.View do
  @moduledoc """
  The picture of one graph: its boxes with their ports, and its wires.

  `path` says which graph: the boxes opened, one inside the other, starting
  from the outermost graph. Every position is in the canvas's own
  coordinates. The window pans and zooms the whole canvas; nothing in here
  knows by how much.

  This is also where a point becomes a thing: `hit/2` says what is under a
  point on the canvas.
  """

  alias Rubedo.Core.{Edge, Editor, Graph, Kind, Layout, Library, Node, Plan, Type}

  @box_w 168
  @title_h 28
  @row_h 22
  @pad 8
  @port_r 6
  # a letter of a port's label, and the least room between two labels on a row
  @letter_w 7.3
  @label_gap 14

  @type point :: {number, number}

  @type box :: %{
          id: binary,
          kind: binary,
          graph?: boolean,
          problem: binary | nil,
          x: number,
          y: number,
          w: number,
          h: number,
          ins: [%{name: binary, at: point}],
          outs: [%{name: binary, at: point}]
        }

  @type wire :: %{
          from: Edge.endpoint(),
          to: Edge.endpoint(),
          a: point,
          b: point,
          capacity: pos_integer,
          overflow: Edge.overflow()
        }

  @type t :: %{graph: binary, path: [binary], boxes: [box], wires: [wire]}

  def port_radius, do: @port_r
  def title_height, do: @title_h

  @doc "The graph reached by opening the boxes in `path`, one inside the other."
  @spec graph_at(Library.t(), binary, [binary]) :: {:ok, Graph.t()} | :error
  def graph_at(%Library{} = library, root, path) do
    with {:graph, graph} <- Library.resolve(library, root) do
      descend(library, graph, path)
    else
      _ -> :error
    end
  end

  defp descend(_library, graph, []), do: {:ok, graph}

  defp descend(library, %Graph{nodes: nodes}, [id | rest]) do
    with %{^id => %Node{kind: kind}} <- nodes,
         {:graph, inner} <- Library.resolve(library, kind) do
      descend(library, inner, rest)
    else
      _ -> :error
    end
  end

  @doc "The picture of `graph`, with its boxes where `placed` says, or where they fall."
  @spec build(Library.t(), Graph.t(), [binary], Layout.t()) :: t
  def build(%Library{} = library, %Graph{} = graph, path, placed) do
    layout = Layout.place(graph, placed)

    failing =
      for %Edge{from: {id, port}} <- graph.edges,
          port == Kind.fail_port(),
          into: MapSet.new(),
          do: id

    boxes =
      for {id, node} <- Enum.sort(graph.nodes) do
        box(library, node, Map.fetch!(layout, id), id in failing)
      end

    by_id = Map.new(boxes, &{&1.id, &1})

    wires =
      for %Edge{from: {from, out}, to: {to, into}} = edge <- graph.edges,
          %{at: a, type: sends} <- [port_at(by_id[from], :outs, out)],
          %{at: b, type: takes} <- [port_at(by_id[to], :ins, into)] do
        %{
          from: edge.from,
          to: edge.to,
          a: a,
          b: b,
          capacity: edge.capacity,
          overflow: edge.overflow,
          verdict: Type.verdict(sends, takes)
        }
      end

    %{graph: graph.name, path: path, boxes: boxes, wires: Enum.sort_by(wires, &{&1.from, &1.to})}
  end

  defp box(library, %Node{id: id, kind: kind, config: config}, {x, y}, failing?) do
    {graph?, ins, outs, problem} =
      case Library.resolve(library, kind) do
        {:graph, inner} ->
          %{in: ins, out: outs} = Graph.ports(inner)
          {true, ins, outs, nil}

        {:kind, module} ->
          case Kind.check(module, config) do
            :ok ->
              %{in: ins, out: outs} = module.ports(config)
              typed = fn ports -> Enum.map(ports, &%{name: &1.name, type: Type.of(&1)}) end
              {false, typed.(ins), typed.(outs), nil}

            {:error, message} ->
              {false, [], [], message}
          end

        :unknown ->
          {false, [], [], "there is no kind named #{inspect(kind)}"}
      end

    # the fail port is drawn only where something is wired to it
    outs = if failing?, do: outs ++ [%{name: Kind.fail_port(), type: "map"}], else: outs

    own_editor? =
      case Library.resolve(library, kind) do
        {:kind, module} -> Editor.own?(module)
        _ -> false
      end

    rows = max(max(length(ins), length(outs)), 1)
    h = @title_h + rows * @row_h + @pad
    w = width(ins, outs)

    %{
      id: id,
      kind: kind,
      graph?: graph?,
      editor?: own_editor?,
      problem: problem,
      x: x,
      y: y,
      w: w,
      h: h,
      ins: ports(ins, x, y),
      outs: ports(outs, x + w, y)
    }
  end

  @doc "What is written beside a port: its name, and its type when it has one."
  @spec port_label(%{name: binary, type: binary}) :: binary
  def port_label(%{name: name, type: type}) do
    if type == "any" or name == Kind.fail_port(), do: name, else: "#{name}: #{type}"
  end

  # wide enough that the labels of an input and the output on the same row
  # do not run into each other
  defp width(ins, outs) do
    longest = fn ports, row ->
      case Enum.at(ports, row) do
        nil -> 0
        port -> String.length(port_label(port))
      end
    end

    rows = max(length(ins), length(outs))

    Enum.reduce(0..(rows - 1)//1, @box_w, fn row, widest ->
      letters = longest.(ins, row) + longest.(outs, row)
      max(widest, ceil(letters * @letter_w) + 2 * (@port_r + 5) + @label_gap)
    end)
  end

  defp ports(specs, x, y) do
    for {%{name: name, type: type}, row} <- Enum.with_index(specs) do
      %{name: name, type: type, at: {x, y + @title_h + row * @row_h + @row_h / 2}}
    end
  end

  defp port_at(nil, _side, _name), do: nil

  defp port_at(box, side, name), do: Enum.find(Map.fetch!(box, side), &(&1.name == name))

  @doc "The points a wire from `a` to `b` is drawn through: a curve that leaves and arrives level."
  @spec curve(point, point) :: {point, point, point, point}
  def curve({ax, ay} = a, {bx, by} = b) do
    bend = max(abs(bx - ax) / 2, 40)
    {a, {ax + bend, ay}, {bx - bend, by}, b}
  end

  defp along({{ax, ay}, {c1x, c1y}, {c2x, c2y}, {bx, by}}, t) do
    u = 1 - t

    {u * u * u * ax + 3 * u * u * t * c1x + 3 * u * t * t * c2x + t * t * t * bx,
     u * u * u * ay + 3 * u * u * t * c1y + 3 * u * t * t * c2y + t * t * t * by}
  end

  @doc "A point half way along a wire."
  def middle(a, b), do: along(curve(a, b), 0.5)

  @doc """
  What is under a point: a port, the box it is on, or nothing. Ports are
  looked for first, and a little way outside the dot, since they are small.
  """
  @spec hit(t, point) ::
          {:port, binary, :in | :out, binary}
          | {:box, binary}
          | {:wire, Edge.endpoint(), Edge.endpoint()}
          | nil
  def hit(%{boxes: boxes, wires: wires}, {px, py}) do
    # the box drawn last is on top
    boxes = Enum.reverse(boxes)

    port =
      Enum.find_value(boxes, fn box ->
        Enum.find_value([in: box.ins, out: box.outs], fn {side, ports} ->
          Enum.find_value(ports, fn %{name: name, at: {x, y}} ->
            if abs(px - x) <= @port_r + 3 and abs(py - y) <= @port_r + 3,
              do: {:port, box.id, side, name}
          end)
        end)
      end)

    port ||
      Enum.find_value(boxes, fn %{id: id, x: x, y: y, w: w, h: h} ->
        if px >= x and px <= x + w and py >= y and py <= y + h, do: {:box, id}
      end) ||
      Enum.find_value(wires, fn %{a: a, b: b, from: from, to: to} ->
        curve = curve(a, b)

        near? =
          Enum.any?(0..24, fn step ->
            {x, y} = along(curve, step / 24)
            abs(px - x) <= 7 and abs(py - y) <= 7
          end)

        if near?, do: {:wire, from, to}
      end)
  end

  @doc """
  The output ports, in a running plan, whose messages travel along a wire
  that starts at `{id, port}` in the graph at `path`.

  For a box that runs it is that box's own port. For a box that is a graph,
  or for the `input` box of the graph being looked at, it is whatever feeds
  that crossing point, which may be several things a long way off.
  """
  @spec sources(Plan.t(), Graph.t(), Library.t(), [binary], Edge.endpoint()) :: [{[binary], binary}]
  def sources(%Plan{} = plan, %Graph{nodes: nodes}, %Library{} = library, path, {id, port}) do
    at = path ++ [id]

    case plan do
      %{instances: %{^at => _}} ->
        [{at, port}]

      %{crossings: %{^at => feeders}} ->
        feeders

      _ ->
        # a box that is a graph: the wire starts at the output box inside it
        with %{^id => %Node{kind: kind}} <- nodes,
             {:graph, %Graph{nodes: inner}} <- Library.resolve(library, kind),
             [marker] <-
               for({mid, %Node{kind: "output", config: %{"port" => ^port}}} <- inner, do: mid) do
          Map.fetch!(plan.crossings, at ++ [marker])
        else
          _ -> []
        end
    end
  end
end
