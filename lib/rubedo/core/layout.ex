defmodule Rubedo.Core.Layout do
  @moduledoc """
  Where the boxes of a graph are drawn.

  This is kept apart from the graph. Moving a box changes the picture and
  not the program, so it should not change the program's file either.

  A box nobody has placed is given a place: boxes are set out in columns
  from left to right, each one column further on than the furthest of the
  boxes that feed it.
  """

  alias Rubedo.Core.{Edge, Graph}

  @type t :: %{binary => {number, number}}

  @column 240
  @row 120
  @origin {60, 60}

  @doc "A place for every box: the one given in `placed`, or else one worked out."
  @spec place(Graph.t(), t) :: t
  def place(%Graph{nodes: nodes} = graph, placed \\ %{}) do
    auto = auto(graph)
    Map.new(nodes, fn {id, _} -> {id, Map.get(placed, id) || Map.fetch!(auto, id)} end)
  end

  @spec auto(Graph.t()) :: t
  def auto(%Graph{nodes: nodes, edges: edges}) do
    ids = nodes |> Map.keys() |> Enum.sort()
    feeds = for %Edge{from: {from, _}, to: {to, _}} <- edges, from != to, do: {from, to}
    columns = columns(ids, feeds)
    {ox, oy} = @origin

    ids
    |> Enum.group_by(&Map.fetch!(columns, &1))
    |> Enum.flat_map(fn {column, members} ->
      for {id, row} <- Enum.with_index(members), do: {id, {ox + column * @column, oy + row * @row}}
    end)
    |> Map.new()
  end

  # Push each box one column past whatever feeds it, as many times as there
  # are boxes. On a graph without loops that settles; on a loop it stops
  # there, which is as good a place as any.
  defp columns(ids, feeds) do
    start = Map.new(ids, &{&1, 0})

    Enum.reduce(1..max(length(ids), 1), start, fn _, columns ->
      Enum.reduce(feeds, columns, fn {from, to}, columns ->
        wanted = min(Map.fetch!(columns, from) + 1, length(ids) - 1)
        Map.update!(columns, to, &max(&1, wanted))
      end)
    end)
  end

  @spec to_data(t) :: map
  def to_data(layout) do
    %{"rubedo_layout" => 1, "nodes" => Map.new(layout, fn {id, {x, y}} -> {id, [x, y]} end)}
  end

  @spec from_data(term) :: {:ok, t} | :error
  def from_data(%{"rubedo_layout" => 1, "nodes" => nodes}) when is_map(nodes) do
    if Enum.all?(
         nodes,
         &match?({id, [x, y]} when is_binary(id) and is_number(x) and is_number(y), &1)
       ) do
      {:ok, Map.new(nodes, fn {id, [x, y]} -> {id, {x, y}} end)}
    else
      :error
    end
  end

  def from_data(_), do: :error
end
