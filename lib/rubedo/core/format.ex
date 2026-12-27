defmodule Rubedo.Core.Format do
  @moduledoc """
  A graph as plain data, and plain data as a graph.

  The plain data is what goes in a file: maps with binary keys, lists,
  binaries, numbers, booleans and nil. It holds the program and nothing
  else. Where the boxes are drawn is kept beside it (`Rubedo.Core.Layout`),
  so moving a box does not change the program.

      %{
        "rubedo" => 1,
        "name" => "main",
        "nodes" => %{"double" => %{"kind" => "math", "config" => %{"op" => "mul", "arg" => 2}}},
        "edges" => [%{"from" => ["tick", "out"], "to" => ["double", "in"]}]
      }

  A wire's capacity and overflow are written only when they are not the
  usual ones.
  """

  alias Rubedo.Core.{Diagnostic, Edge, Graph, Node}

  @version 1
  @usual %Edge{from: nil, to: nil}

  @spec to_data(Graph.t()) :: map
  def to_data(%Graph{name: name, nodes: nodes, edges: edges, pinned: pinned}) do
    pinned(pinned, %{
      "rubedo" => @version,
      "name" => name,
      "nodes" =>
        Map.new(nodes, fn {id, %Node{kind: kind, config: config}} ->
          {id, %{"kind" => kind, "config" => config}}
        end),
      "edges" => edges |> Enum.map(&edge_data/1) |> Enum.sort_by(&{&1["from"], &1["to"]})
    })
  end

  # written only when the graph's ports are pinned
  defp pinned(nil, data), do: data

  defp pinned(%{in: ins, out: outs}, data) do
    side = fn ports -> Map.new(ports, &{&1.name, &1.type}) end
    Map.put(data, "pinned", %{"in" => side.(ins), "out" => side.(outs)})
  end

  defp read_pinned(%{"pinned" => %{"in" => ins, "out" => outs}})
       when is_map(ins) and is_map(outs) do
    side = fn ports -> Enum.sort(for {name, type} <- ports, do: %{name: name, type: type}) end

    if Enum.all?(Map.values(ins) ++ Map.values(outs), &Rubedo.Core.Type.known?/1) do
      {:ok, %{in: side.(ins), out: side.(outs)}}
    else
      {:error,
       Diagnostic.new(
         :bad_pinned,
         "a pinned port's type is one of #{Enum.join(Rubedo.Core.Type.all(), ", ")}"
       )}
    end
  end

  defp read_pinned(%{"pinned" => _}) do
    {:error, Diagnostic.new(:bad_pinned, ~s(pinned is {"in": {port: type}, "out": {port: type}}))}
  end

  defp read_pinned(_), do: {:ok, nil}

  defp edge_data(%Edge{from: {from, out}, to: {to, into}} = edge) do
    data = %{"from" => [from, out], "to" => [to, into]}

    data =
      if edge.capacity == @usual.capacity,
        do: data,
        else: Map.put(data, "capacity", edge.capacity)

    if edge.overflow == @usual.overflow,
      do: data,
      else: Map.put(data, "overflow", Atom.to_string(edge.overflow))
  end

  @spec from_data(term) :: {:ok, Graph.t()} | {:error, [Diagnostic.t()]}
  def from_data(%{"rubedo" => @version, "name" => name, "nodes" => nodes, "edges" => edges} = data)
      when is_binary(name) and is_map(nodes) and is_list(edges) do
    {nodes, node_problems} = each(Enum.sort(nodes), &read_node/1)
    {edges, edge_problems} = each(edges, &read_edge/1)
    {pinned, pinned_problems} = each([data], &read_pinned/1)

    case node_problems ++ edge_problems ++ pinned_problems do
      [] ->
        {:ok,
         %Graph{name: name, nodes: Map.new(nodes, &{&1.id, &1}), edges: edges, pinned: hd(pinned)}}

      problems ->
        {:error, problems}
    end
  end

  def from_data(%{"rubedo" => version}) when version != @version do
    message = "this file is format #{inspect(version)}; this Rubedo reads format #{@version}"
    {:error, [Diagnostic.new(:unknown_format, message)]}
  end

  def from_data(_other) do
    message = ~s(a graph is {"rubedo": 1, "name": ..., "nodes": {...}, "edges": [...]})
    {:error, [Diagnostic.new(:not_a_graph, message)]}
  end

  defp each(items, fun) do
    Enum.reduce(items, {[], []}, fn item, {good, bad} ->
      case fun.(item) do
        {:ok, value} -> {good ++ [value], bad}
        {:error, problem} -> {good, bad ++ [problem]}
      end
    end)
  end

  defp read_node({id, %{"kind" => kind} = data}) when is_binary(id) and is_binary(kind) do
    case Map.get(data, "config", %{}) do
      config when is_map(config) -> {:ok, %Node{id: id, kind: kind, config: config}}
      _ -> {:error, Diagnostic.new(:bad_node, "a box's config is a map", [id])}
    end
  end

  defp read_node({id, _}) do
    {:error, Diagnostic.new(:bad_node, ~s(a box is {"kind": ..., "config": {...}}), [id])}
  end

  defp read_edge(%{"from" => [from, out], "to" => [to, into]} = data)
       when is_binary(from) and is_binary(out) and is_binary(to) and is_binary(into) do
    capacity = Map.get(data, "capacity", @usual.capacity)
    overflow = Map.get(data, "overflow", Atom.to_string(@usual.overflow))

    with true <- is_integer(capacity) and capacity > 0,
         {:ok, overflow} <- overflow(overflow) do
      {:ok, %Edge{from: {from, out}, to: {to, into}, capacity: capacity, overflow: overflow}}
    else
      _ ->
        message =
          "a wire's capacity is a whole number above zero and its overflow is block, drop, latest or crash"

        {:error, Diagnostic.new(:bad_edge, message, data)}
    end
  end

  defp read_edge(data) do
    message = ~s(a wire is {"from": [box, port], "to": [box, port]})
    {:error, Diagnostic.new(:bad_edge, message, data)}
  end

  defp overflow("block"), do: {:ok, :block}
  defp overflow("drop"), do: {:ok, :drop}
  defp overflow("latest"), do: {:ok, :latest}
  defp overflow("crash"), do: {:ok, :crash}
  defp overflow(_), do: :error
end
