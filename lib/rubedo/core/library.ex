defmodule Rubedo.Core.Library do
  @moduledoc """
  Everything a box's `kind` can name: the kinds of node there are, and the
  graphs that have been defined.

  A name belongs to one or the other, never both.
  """

  alias Rubedo.Core.Graph

  defstruct kinds: %{}, graphs: %{}

  @type t :: %__MODULE__{kinds: %{binary => module}, graphs: %{binary => Graph.t()}}

  @spec new(%{binary => module}) :: t
  def new(kinds) when is_map(kinds), do: %__MODULE__{kinds: kinds}

  @doc "Add a graph. Its name must not be the name of a kind."
  @spec put(t, Graph.t()) :: t
  def put(%__MODULE__{kinds: kinds, graphs: graphs} = library, %Graph{name: name} = graph)
      when not is_map_key(kinds, name) do
    %{library | graphs: Map.put(graphs, name, graph)}
  end

  @spec resolve(t, binary) :: {:kind, module} | {:graph, Graph.t()} | :unknown
  def resolve(%__MODULE__{kinds: kinds, graphs: graphs}, name) do
    case {kinds, graphs} do
      {%{^name => module}, _} -> {:kind, module}
      {_, %{^name => graph}} -> {:graph, graph}
      _ -> :unknown
    end
  end
end
