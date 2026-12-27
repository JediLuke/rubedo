defmodule Rubedo.Runtime.UpdateTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Elaborate, Graph, Library, Validate}
  alias Rubedo.Runtime.{Host, Run, Scheduler}

  defp plan(graph) do
    library = Library.new(Rubedo.Kinds.all()) |> Library.put(graph)
    {:ok, plan} = Elaborate.plan(library, graph.name)
    :ok = Validate.plan(plan)
    plan
  end

  defp graph(arg) do
    Graph.new("g")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
    |> Graph.add_node("add", "math", %{"op" => "add", "arg" => arg})
    |> Graph.add_node("seen", "collect")
    |> Graph.connect({"tick", "out"}, {"add", "in"})
    |> Graph.connect({"add", "out"}, {"seen", "in"})
  end

  defp start(graph) do
    {:ok, run} = Run.start(plan(graph), mode: :test, watch: true)
    on_exit(fn -> Run.stop(run) end)
    run
  end

  defp seen(run, path \\ ["seen"]), do: Run.state(run, path).seen |> Enum.reverse()
  defp pids(run, paths), do: Map.new(paths, &{&1, Host.whereis(run, [&1])})

  test "a changed setting reaches a running box without restarting it or anything else" do
    run = start(graph(100))
    {:time, _} = Scheduler.advance(run, for_ms: 25)
    assert seen(run) == [100, 101, 102]
    before = pids(run, ["tick", "add", "seen"])

    assert {:ok, %{added: [], removed: [], changed: [["add"]]}} = Run.update(run, plan(graph(1000)))
    {:time, _} = Scheduler.advance(run, for_ms: 20)

    # the counter went on counting, the collector kept what it had
    assert seen(run) == [100, 101, 102, 1003, 1004]
    assert pids(run, ["tick", "add", "seen"]) == before
    refute_received {:rubedo, ^run, {:crashed, _, _, _}}
  end

  test "a box whose kind cannot carry its state over begins again, in the same process" do
    run = start(graph(0))
    {:time, _} = Scheduler.advance(run, for_ms: 25)
    assert seen(run) == [0, 1, 2]
    before = pids(run, ["tick", "add", "seen"])

    changed = graph(0) |> Map.update!(:nodes, &put_in(&1["seen"].config, %{"keep" => 2}))
    assert {:ok, %{changed: [["seen"]]}} = Run.update(run, plan(changed))
    {:time, _} = Scheduler.advance(run, for_ms: 30)

    assert seen(run) == [4, 5]
    assert pids(run, ["tick", "add", "seen"]) == before
    assert Run.state(run, ["tick"]).sent == 6
  end

  test "a box added to a running graph starts, and one taken out stops" do
    run = start(graph(0))
    {:time, _} = Scheduler.advance(run, for_ms: 15)
    before = pids(run, ["tick", "add", "seen"])

    more =
      graph(0)
      |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
      |> Graph.add_node("doubled", "collect")
      |> Graph.connect({"tick", "out"}, {"double", "in"})
      |> Graph.connect({"double", "out"}, {"doubled", "in"})

    assert {:ok, %{added: [["double"], ["doubled"]], removed: [], changed: []}} =
             Run.update(run, plan(more))

    {:time, _} = Scheduler.advance(run, for_ms: 20)
    assert seen(run) == [0, 1, 2, 3]
    # the new branch hears only what was sent after it was wired in
    assert seen(run, ["doubled"]) == [4, 6]
    assert pids(run, ["tick", "add", "seen"]) == before

    assert {:ok, %{removed: [["double"], ["doubled"]]}} = Run.update(run, plan(graph(0)))
    assert Host.whereis(run, ["double"]) == nil
    {:time, _} = Scheduler.advance(run, for_ms: 20)
    assert seen(run) == [0, 1, 2, 3, 4, 5]
  end

  test "a wire moved while messages flow loses nothing that was already sent" do
    run = start(graph(0))
    {:time, _} = Scheduler.advance(run, for_ms: 15)

    rewired =
      Graph.new("g")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
      |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 0})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"seen", "in"})

    assert {:ok, %{changed: []}} = Run.update(run, plan(rewired))
    {:time, _} = Scheduler.advance(run, for_ms: 20)
    assert seen(run) == [0, 1, 2, 3]
  end

  test "new source for a box of Elixir runs on the next message, with the state the old source left" do
    code = fn source ->
      Graph.new("code")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
      |> Graph.add_node("mine", "elixir", %{"source" => source})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"mine", "in"})
      |> Graph.connect({"mine", "out"}, {"seen", "in"})
    end

    counting = """
    def init(_config), do: 0
    def handle("in", _n, count), do: {:ok, [{:emit, "out", count + 1}], count + 1}
    """

    shouting = """
    def init(_config), do: 0
    def handle("in", _n, count), do: {:ok, [{:emit, "out", "now \#{count + 1}"}], count + 1}
    """

    run = start(code.(counting))
    {:time, _} = Scheduler.advance(run, for_ms: 15)
    assert seen(run) == [1, 2]
    pid = Host.whereis(run, ["mine"])

    {:ok, %{changed: [["mine"]]}} = Run.update(run, plan(code.(shouting)))
    {:time, _} = Scheduler.advance(run, for_ms: 20)
    assert seen(run) == [1, 2, "now 3", "now 4"]
    assert Host.whereis(run, ["mine"]) == pid
  end
end
