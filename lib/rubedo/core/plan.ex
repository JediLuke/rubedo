defmodule Rubedo.Core.Plan do
  @moduledoc """
  A hierarchy of graphs laid flat, ready to run.

  Every box that is not itself a graph is an instance, named by its path:
  the ids of the boxes you open, from the outermost graph, to reach it.
  Wires join instances directly, however many graphs they crossed on the
  way.
  """

  alias Rubedo.Core.Edge

  defstruct root: nil, instances: %{}, edges: [], crossings: %{}

  @type path :: [binary]
  @type instance :: %{kind: binary, module: module, config: map}
  @typedoc """
  `crossings` remembers the points that were taken out: for each `input` or
  `output` box of a graph used as a box, by its path, the output ports of
  the boxes that really feed it. A picture of the inside of a graph uses
  this to say what is flowing along a wire that, in the plan, is part of a
  longer one.
  """
  @type t :: %__MODULE__{
          root: binary,
          instances: %{path => instance},
          edges: [Edge.t()],
          crossings: %{path => [{path, binary}]}
        }

  @doc "The wires that end on an instance."
  def edges_into(%__MODULE__{edges: edges}, path), do: for(%{to: {^path, _}} = e <- edges, do: e)

  @doc "The wires that start at an instance."
  def edges_out_of(%__MODULE__{edges: edges}, path),
    do: for(%{from: {^path, _}} = e <- edges, do: e)
end
