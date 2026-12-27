defmodule Rubedo.Core.ValidateTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Elaborate, Graph, Library, Validate}

  defp check(graph) do
    library = Library.new(Rubedo.Kinds.all()) |> Library.put(graph)
    {:ok, plan} = Elaborate.plan(library, graph.name)
    Validate.plan(plan)
  end

  defp codes({:error, problems}), do: Enum.map(problems, & &1.code)

  test "a config its kind refuses is reported with the kind's own words" do
    graph = Graph.new("g") |> Graph.add_node("m", "math", %{"op" => "div", "arg" => 0})

    assert {:error, [%{code: :bad_config, message: "cannot divide by zero", at: ["m"]}]} =
             check(graph)
  end

  test "a wire to a port the box does not have is reported" do
    graph =
      Graph.new("g")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("b", "collect")
      |> Graph.connect({"a", "sideways"}, {"b", "in"})
      |> Graph.connect({"a", "out"}, {"b", "back"})

    assert codes(check(graph)) == [:unknown_port, :unknown_port]
  end

  test "every box has a fail port" do
    graph =
      Graph.new("g")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("m", "math", %{"op" => "add", "arg" => 1})
      |> Graph.add_node("oops", "collect")
      |> Graph.connect({"a", "out"}, {"m", "in"})
      |> Graph.connect({"m", "fail"}, {"oops", "in"})

    assert :ok = check(graph)
  end

  test "two wires into one input are refused, and a merge box is the answer" do
    two =
      Graph.new("g")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("b", "inject")
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"a", "out"}, {"seen", "in"})
      |> Graph.connect({"b", "out"}, {"seen", "in"})

    assert [:fan_in] = codes(check(two))

    merged =
      Graph.new("g")
      |> Graph.add_node("a", "inject")
      |> Graph.add_node("b", "inject")
      |> Graph.add_node("both", "merge")
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"a", "out"}, {"both", "in"})
      |> Graph.connect({"b", "out"}, {"both", "in"})
      |> Graph.connect({"both", "out"}, {"seen", "in"})

    assert :ok = check(merged)
  end

  defp ring(kind, config) do
    Graph.new("ring")
    |> Graph.add_node("start", "inject")
    |> Graph.add_node("both", "merge")
    |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 1})
    |> Graph.add_node("back", kind, config)
    |> Graph.connect({"start", "out"}, {"both", "in"})
    |> Graph.connect({"both", "out"}, {"add", "in"})
    |> Graph.connect({"add", "out"}, {"back", "in"})
    |> Graph.connect({"back", "out"}, {"both", "in"})
  end

  test "a loop with nothing to break it is refused, and named" do
    assert {:error, [%{code: :loop, message: message}]} =
             check(ring("math", %{"op" => "mul", "arg" => 1}))

    assert message =~ "add -> back -> both -> add"
  end

  test "a loop through a delay is allowed" do
    assert :ok = check(ring("delay", %{"ms" => 5}))
  end
end
