defmodule Rubedo.Core.Elaborate do
  @moduledoc """
  Lay a hierarchy of graphs flat.

  A box whose kind is another graph does not run. What runs is whatever is
  inside it, all the way down, and a wire that ends on such a box really
  ends on whatever its `input` box is joined to inside. Elaboration follows
  every wire through every such boundary and leaves a `Rubedo.Core.Plan`:
  the boxes that do run, each named by its path, and wires straight between
  them.

  So putting boxes in a graph of their own, or taking them out again, moves
  nothing that runs. Only the paths change.

  The `input` and `output` boxes of the outermost graph are kept: they are
  where the world outside the graph puts messages in and takes them out.
  """

  alias Rubedo.Core.{Diagnostic, Edge, Graph, Library, Node, Plan}

  @spec plan(Library.t(), binary) :: {:ok, Plan.t()} | {:error, [Diagnostic.t()]}
  def plan(%Library{} = library, root) when is_binary(root) do
    case Library.resolve(library, root) do
      {:graph, graph} ->
        acc = %{instances: %{}, edges: [], junctions: MapSet.new(), problems: []}
        acc = flatten(library, graph, [], [root], acc)

        case acc.problems do
          [] ->
            junctions = MapSet.to_list(acc.junctions)
            edges = acc.edges |> dissolve(junctions) |> Enum.map(&plain/1)

            {:ok,
             %Plan{
               root: root,
               instances: acc.instances,
               edges: Enum.sort_by(edges, &{&1.from, &1.to}),
               crossings: Map.new(junctions, &{&1, feeders(acc.edges, {:junction, &1})})
             }}

          problems ->
            {:error, Enum.reverse(problems)}
        end

      _ ->
        {:error, [Diagnostic.new(:unknown_graph, "there is no graph named #{inspect(root)}", root)]}
    end
  end

  # ── one graph, at `path` ────────────────────────────────────────────────

  defp flatten(library, %Graph{} = graph, path, stack, acc) do
    {places, acc} =
      Enum.reduce(Enum.sort(graph.nodes), {%{}, acc}, fn {id, node}, {places, acc} ->
        {place, acc} = place(library, node, path ++ [id], stack, acc)
        {Map.put(places, id, place), acc}
      end)

    Enum.reduce(graph.edges, acc, fn %Edge{} = edge, acc ->
      with {:ok, from} <- endpoint(:from, edge.from, places, path),
           {:ok, to} <- endpoint(:to, edge.to, places, path) do
        %{acc | edges: [%{edge | from: from, to: to} | acc.edges]}
      else
        {:error, problem} -> problem(acc, problem)
      end
    end)
  end

  # What a box turns out to be: something that runs, a point where a wire
  # crosses into or out of a graph, or a graph with such points of its own.
  defp place(library, %Node{kind: kind, config: config}, at, stack, acc) do
    nested? = length(at) > 1

    case Library.resolve(library, kind) do
      :unknown ->
        {:unknown,
         problem(acc, Diagnostic.new(:unknown_kind, "there is no kind named #{inspect(kind)}", at))}

      {:kind, _module} when nested? and kind in ["input", "output"] ->
        {{:junction, at}, %{acc | junctions: MapSet.put(acc.junctions, at)}}

      {:kind, module} ->
        instance = %{kind: kind, module: module, config: config}
        {{:instance, at}, %{acc | instances: Map.put(acc.instances, at, instance)}}

      {:graph, %Graph{name: name} = inner} ->
        if name in stack do
          message = "the graph #{inspect(name)} is inside itself"
          {:unknown, problem(acc, Diagnostic.new(:graph_inside_itself, message, at))}
        else
          acc = flatten(library, inner, at, [name | stack], acc)
          {ins, acc} = markers(inner, Graph.input_kind(), at, acc)
          {outs, acc} = markers(inner, Graph.output_kind(), at, acc)
          {{:composite, at, ins, outs}, acc}
        end
    end
  end

  # The crossing point for each port of a graph used as a box.
  defp markers(%Graph{nodes: nodes, name: name}, kind, at, acc) do
    marked =
      for {id, %Node{kind: ^kind, config: %{"port" => port}}} <- Enum.sort(nodes), do: {port, id}

    Enum.reduce(marked, {%{}, acc}, fn {port, id}, {map, acc} ->
      if is_map_key(map, port) do
        message =
          "the graph #{inspect(name)} has more than one #{kind} box for port #{inspect(port)}"

        {map, problem(acc, Diagnostic.new(:duplicate_port, message, at ++ [id]))}
      else
        {Map.put(map, port, {:junction, at ++ [id]}), acc}
      end
    end)
  end

  defp endpoint(side, {id, port}, places, path) do
    case {side, places[id]} do
      {_, nil} ->
        {:error,
         Diagnostic.new(:unknown_node, "a wire names a box that is not there", path ++ [id])}

      {_, :unknown} ->
        # already reported, where the box was looked at
        {:error, nil}

      {_, {:instance, at}} ->
        {:ok, {:port, at, port}}

      {_, {:junction, at}} ->
        {:ok, {:junction, at}}

      {:to, {:composite, at, ins, _outs}} ->
        crossing(ins, port, at, "input")

      {:from, {:composite, at, _ins, outs}} ->
        crossing(outs, port, at, "output")
    end
  end

  defp crossing(map, port, at, what) do
    case map do
      %{^port => junction} ->
        {:ok, junction}

      _ ->
        message = "the box has no #{what} port named #{inspect(port)}"
        {:error, Diagnostic.new(:unknown_port, message, {at, port})}
    end
  end

  defp problem(acc, nil), do: acc
  defp problem(acc, %Diagnostic{} = problem), do: %{acc | problems: [problem | acc.problems]}

  # ── taking the crossing points out ──────────────────────────────────────

  # A wire into a crossing point and a wire out of it are one wire. With
  # several of either, every way in is joined to every way out. The wire
  # that reaches the box that runs is the one whose capacity is kept.
  defp dissolve(edges, []), do: edges

  defp dissolve(edges, [at | rest]) do
    junction = {:junction, at}
    {ins, edges} = Enum.split_with(edges, &(&1.to == junction))
    {outs, edges} = Enum.split_with(edges, &(&1.from == junction))
    joined = for i <- ins, o <- outs, do: %{o | from: i.from}
    dissolve(joined ++ edges, rest)
  end

  # The output ports that really feed a crossing point, through however many
  # other crossing points. A graph cannot be inside itself, so this ends.
  defp feeders(edges, junction) do
    edges
    |> Enum.filter(&(&1.to == junction))
    |> Enum.flat_map(fn
      %Edge{from: {:port, path, port}} -> [{path, port}]
      %Edge{from: {:junction, _} = further} -> feeders(edges, further)
    end)
    |> Enum.sort()
  end

  defp plain(%Edge{from: {:port, from, from_port}, to: {:port, to, to_port}} = edge) do
    %{edge | from: {from, from_port}, to: {to, to_port}}
  end
end
