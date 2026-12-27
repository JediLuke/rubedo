defmodule Rubedo.Core.ElaborateTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Edge, Elaborate, Graph, Library, Validate}

  defp library(graphs) do
    Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))
  end

  # in -> double -> out, as a box with one port each way
  defp doubler do
    Graph.new("doubler")
    |> Graph.add_node("in", "input", %{"port" => "x"})
    |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
    |> Graph.add_node("out", "output", %{"port" => "y"})
    |> Graph.connect({"in", "out"}, {"double", "in"})
    |> Graph.connect({"double", "out"}, {"out", "in"})
  end

  defp main do
    Graph.new("main")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
    |> Graph.add_node("twice", "doubler")
    |> Graph.add_node("seen", "collect")
    |> Graph.connect({"tick", "out"}, {"twice", "x"})
    |> Graph.connect({"twice", "y"}, {"seen", "in"}, capacity: 4)
  end

  test "a flat graph elaborates to itself, with one-step paths" do
    graph =
      Graph.new("flat")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("b", "collect")
      |> Graph.connect({"a", "out"}, {"b", "in"})

    assert {:ok, plan} = Elaborate.plan(library([graph]), "flat")
    assert Map.keys(plan.instances) |> Enum.sort() == [["a"], ["b"]]
    assert [%Edge{from: {["a"], "out"}, to: {["b"], "in"}}] = plan.edges
  end

  test "a wire into a box that is a graph carries on to what is inside" do
    assert {:ok, plan} = Elaborate.plan(library([doubler(), main()]), "main")

    assert Map.keys(plan.instances) |> Enum.sort() == [["seen"], ["tick"], ["twice", "double"]]

    assert [
             %Edge{from: {["tick"], "out"}, to: {["twice", "double"], "in"}},
             %Edge{from: {["twice", "double"], "out"}, to: {["seen"], "in"}, capacity: 4}
           ] = plan.edges

    assert :ok = Validate.plan(plan)
  end

  test "graphs nest as deep as you like" do
    outer =
      Graph.new("outer")
      |> Graph.add_node("in", "input", %{"port" => "x"})
      |> Graph.add_node("first", "doubler")
      |> Graph.add_node("second", "doubler")
      |> Graph.add_node("out", "output", %{"port" => "y"})
      |> Graph.connect({"in", "out"}, {"first", "x"})
      |> Graph.connect({"first", "y"}, {"second", "x"})
      |> Graph.connect({"second", "y"}, {"out", "in"})

    top =
      Graph.new("top")
      |> Graph.add_node("tick", "inject")
      |> Graph.add_node("four", "outer")
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"four", "x"})
      |> Graph.connect({"four", "y"}, {"seen", "in"})

    assert {:ok, plan} = Elaborate.plan(library([doubler(), outer, top]), "top")

    assert Enum.map(plan.edges, &{&1.from, &1.to}) == [
             {{["four", "first", "double"], "out"}, {["four", "second", "double"], "in"}},
             {{["four", "second", "double"], "out"}, {["seen"], "in"}},
             {{["tick"], "out"}, {["four", "first", "double"], "in"}}
           ]
  end

  test "the outermost graph keeps its input and output boxes" do
    assert {:ok, plan} = Elaborate.plan(library([doubler()]), "doubler")
    assert Map.keys(plan.instances) |> Enum.sort() == [["double"], ["in"], ["out"]]
    assert :ok = Validate.plan(plan)
  end

  test "an input wired to two boxes inside feeds both" do
    fork =
      Graph.new("fork")
      |> Graph.add_node("in", "input", %{"port" => "x"})
      |> Graph.add_node("a", "collect")
      |> Graph.add_node("b", "collect")
      |> Graph.connect({"in", "out"}, {"a", "in"})
      |> Graph.connect({"in", "out"}, {"b", "in"})

    top =
      Graph.new("top")
      |> Graph.add_node("tick", "inject")
      |> Graph.add_node("f", "fork")
      |> Graph.connect({"tick", "out"}, {"f", "x"})

    assert {:ok, plan} = Elaborate.plan(library([fork, top]), "top")

    assert Enum.map(plan.edges, & &1.to) |> Enum.sort() == [
             {["f", "a"], "in"},
             {["f", "b"], "in"}
           ]
  end

  test "an unknown kind, an unknown box and an unknown port are each reported" do
    graph =
      Graph.new("bad")
      |> Graph.add_node("a", "nonsense")
      |> Graph.add_node("b", "collect")
      |> Graph.add_node("d", "doubler")
      |> Graph.connect({"ghost", "out"}, {"b", "in"})
      |> Graph.connect({"b", "out"}, {"d", "nope"})

    assert {:error, problems} = Elaborate.plan(library([doubler(), graph]), "bad")

    assert Enum.map(problems, & &1.code) |> Enum.sort() == [
             :unknown_kind,
             :unknown_node,
             :unknown_port
           ]
  end

  test "a graph inside itself is refused" do
    loop = Graph.new("loop") |> Graph.add_node("again", "loop")
    assert {:error, [%{code: :graph_inside_itself}]} = Elaborate.plan(library([loop]), "loop")
  end

  test "asking for a graph that is not there is an error, not a crash" do
    assert {:error, [%{code: :unknown_graph}]} = Elaborate.plan(library([]), "nowhere")
  end
end
