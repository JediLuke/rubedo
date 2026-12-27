defmodule Rubedo.Core.FormatTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Rubedo.Core.{Canonical, Format, Graph, Layout}

  defp sample do
    Graph.new("main")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 500})
    |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
    |> Graph.add_node("seen", "collect")
    |> Graph.connect({"tick", "out"}, {"double", "in"})
    |> Graph.connect({"double", "out"}, {"seen", "in"}, capacity: 2, overflow: :drop)
  end

  test "a graph written out and read back is the same graph" do
    graph = sample()
    assert {:ok, read} = graph |> Format.to_data() |> Format.from_data()
    assert read.name == graph.name
    assert read.nodes == graph.nodes
    assert Enum.sort(read.edges) == Enum.sort(graph.edges)
  end

  test "the text is the same whatever order the graph was built in" do
    one = sample()

    other =
      Graph.new("main")
      |> Graph.add_node("seen", "collect")
      |> Graph.add_node("double", "math", %{"arg" => 2, "op" => "mul"})
      |> Graph.add_node("tick", "inject", %{"every_ms" => 500})
      |> Graph.connect({"double", "out"}, {"seen", "in"}, overflow: :drop, capacity: 2)
      |> Graph.connect({"tick", "out"}, {"double", "in"})

    assert Canonical.encode(Format.to_data(one)) == Canonical.encode(Format.to_data(other))
  end

  test "the text is what you would write by hand" do
    graph =
      Graph.new("tiny")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("b", "collect")
      |> Graph.connect({"a", "out"}, {"b", "in"})

    assert Canonical.encode(Format.to_data(graph)) == """
           {
             "edges": [
               {
                 "from": ["a", "out"],
                 "to": ["b", "in"]
               }
             ],
             "name": "tiny",
             "nodes": {
               "a": {
                 "config": {},
                 "kind": "inject"
               },
               "b": {
                 "config": {},
                 "kind": "collect"
               }
             },
             "rubedo": 1
           }
           """
  end

  test "what is not a graph is said to be so" do
    assert {:error, [%{code: :not_a_graph}]} = Format.from_data(%{"hello" => "world"})
    assert {:error, [%{code: :unknown_format}]} = Format.from_data(%{"rubedo" => 99})

    assert {:error, [%{code: :bad_edge}, %{code: :bad_edge}]} =
             Format.from_data(%{
               "rubedo" => 1,
               "name" => "g",
               "nodes" => %{},
               "edges" => [
                 %{"from" => "a"},
                 %{"from" => ["a", "out"], "to" => ["b", "in"], "overflow" => "explode"}
               ]
             })
  end

  defp json do
    leaf = one_of([constant(nil), boolean(), integer(), string(:printable, max_length: 8)])

    tree(leaf, fn inner ->
      one_of([
        list_of(inner, max_length: 4),
        map_of(string(:alphanumeric, max_length: 6), inner, max_length: 4)
      ])
    end)
  end

  property "canonical text reads back as the data it was written from" do
    check all(data <- json()) do
      assert Jason.decode!(Canonical.encode(data)) == data
    end
  end

  property "canonical text does not depend on how a map was built" do
    check all(pairs <- list_of({string(:alphanumeric, max_length: 6), integer()}, max_length: 8)) do
      pairs = Enum.uniq_by(pairs, &elem(&1, 0))
      assert Canonical.encode(Map.new(pairs)) == Canonical.encode(Map.new(Enum.reverse(pairs)))
    end
  end

  test "control characters and quotes survive" do
    data = %{"s" => "a\"b\\c\nd\te\u0001f é 漢"}
    assert Jason.decode!(Canonical.encode(data)) == data
  end

  describe "layout" do
    test "boxes nobody placed are set out in columns, left to right along the wires" do
      layout = Layout.place(sample())
      {tick_x, _} = layout["tick"]
      {double_x, _} = layout["double"]
      {seen_x, _} = layout["seen"]
      assert tick_x < double_x and double_x < seen_x
    end

    test "a box somebody placed stays where it was put" do
      layout = Layout.place(sample(), %{"double" => {5, 7}})
      assert layout["double"] == {5, 7}
    end

    test "a layout written out and read back is the same" do
      layout = Layout.place(sample())
      assert {:ok, ^layout} = layout |> Layout.to_data() |> Layout.from_data()
      assert :error = Layout.from_data(%{"nodes" => %{}})
    end
  end
end
