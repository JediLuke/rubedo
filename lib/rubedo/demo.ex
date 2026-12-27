defmodule Rubedo.Demo do
  @moduledoc """
  The graphs a new session opens on: a counter, a box that is itself a
  graph, and a fork.

      tick --> scale --> evens --> even
                           `-----> odd

  `scale` is a graph of its own (times three, plus one), so there is
  something to open.
  """

  alias Rubedo.Core.Graph

  @spec graphs() :: [Graph.t()]
  def graphs, do: [scale(), main()]

  def root, do: "main"

  defp scale do
    Graph.new("scale")
    |> Graph.add_node("x", "input", %{"port" => "x"})
    |> Graph.add_node("triple", "math", %{"op" => "mul", "arg" => 3})
    |> Graph.add_node("plus one", "math", %{"op" => "add", "arg" => 1})
    |> Graph.add_node("y", "output", %{"port" => "y"})
    |> Graph.connect({"x", "out"}, {"triple", "in"})
    |> Graph.connect({"triple", "out"}, {"plus one", "in"})
    |> Graph.connect({"plus one", "out"}, {"y", "in"})
  end

  defp main do
    Graph.new("main")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 250})
    |> Graph.add_node("scale", "scale")
    |> Graph.add_node("evens", "filter", %{"test" => "even"})
    |> Graph.add_node("even", "collect")
    |> Graph.add_node("odd", "collect")
    |> Graph.connect({"tick", "out"}, {"scale", "x"})
    |> Graph.connect({"scale", "y"}, {"evens", "in"})
    |> Graph.connect({"evens", "out"}, {"even", "in"})
    |> Graph.connect({"evens", "rejected"}, {"odd", "in"})
  end
end
