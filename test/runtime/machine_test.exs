defmodule Rubedo.Runtime.MachineTest do
  # starts other Erlang machines, and gives this one a name
  use ExUnit.Case, async: false

  alias Rubedo.Core.{Elaborate, Graph, Library, Validate}
  alias Rubedo.Runtime.{Host, Machine, Recorder, Run}

  @moduletag capture_log: true

  setup_all do
    {_, 0} = System.cmd("epmd", ["-daemon"])

    {:ok, _} =
      :net_kernel.start(:"rubedo-test-#{System.pid()}@127.0.0.1", %{name_domain: :longnames})

    {:ok, machine} = Machine.start()

    on_exit(fn ->
      :net_kernel.stop()
    end)

    {:ok, machine: machine}
  end

  defp plan(graph) do
    library = Library.new(Rubedo.Kinds.all()) |> Library.put(graph)
    {:ok, plan} = Elaborate.plan(library, graph.name)
    :ok = Validate.plan(plan)
    plan
  end

  defp graph do
    Graph.new("g")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
    |> Graph.add_node("work", "math", %{"op" => "mul", "arg" => 2})
    |> Graph.add_node("seen", "collect")
    |> Graph.connect({"tick", "out"}, {"work", "in"})
    |> Graph.connect({"work", "out"}, {"seen", "in"})
  end

  defp await(fun, left \\ 300) do
    cond do
      fun.() -> :ok
      left == 0 -> flunk("the condition did not hold in time")
      true -> Process.sleep(10) && await(fun, left - 1)
    end
  end

  test "a graph spans two machines: a box on the other one takes from here and gives back", %{
    machine: %{node: far}
  } do
    {:ok, run} = Run.start(plan(graph()), place: %{["work"] => far}, watch: true)
    on_exit(fn -> Run.stop(run) end)

    assert node(Host.whereis(run, ["work"])) == far
    assert node(Host.whereis(run, ["tick"])) == node()

    await(fn -> length(Run.state(run, ["seen"]).seen) >= 5 end)
    seen = Enum.reverse(Run.state(run, ["seen"]).seen)
    assert Enum.take(seen, 5) == [0, 2, 4, 6, 8]

    # what the far box does is told here, to whoever watches the run
    assert_receive {:rubedo, ^run, {:deliver, ["work"], "in", _, 0}}, 1_000
    assert_receive {:rubedo, ^run, {:emit, %{from: {["work"], "out"}}, 0}}, 1_000
    assert Enum.take(Recorder.history(run, ["work"], "out"), 3) == [0, 2, 4]
  end

  test "a box that crashes on the other machine is started again there", %{machine: %{node: far}} do
    graph =
      Graph.new("g")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
      |> Graph.add_node("fragile", "fragile", %{"crash_on" => 3})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"fragile", "in"})
      |> Graph.connect({"fragile", "out"}, {"seen", "in"})

    {:ok, run} = Run.start(plan(graph), place: %{["fragile"] => far}, watch: true)
    on_exit(fn -> Run.stop(run) end)

    assert_receive {:rubedo, ^run, {:crashed, ["fragile"], _reason, _in_hand}}, 2_000
    await(fn -> Enum.any?(Run.state(run, ["seen"]).seen, &(&1 > 3)) end)

    seen = Run.state(run, ["seen"]).seen
    refute 3 in seen
    assert node(Host.whereis(run, ["fragile"])) == far
  end

  test "the whole of a graph runs on a machine of its own, and is watched from here", %{
    machine: %{node: far}
  } do
    plan = plan(graph())
    {:ok, run} = Run.start(plan, place: Machine.everything(plan, far), watch: true)

    for n <- [0, 2, 4],
        do: assert_receive({:rubedo, ^run, {:deliver, ["seen"], "in", _, ^n}}, 2_000)

    for path <- Map.keys(plan.instances), do: assert(node(Host.whereis(run, path)) == far)
    assert Enum.take(Enum.reverse(Run.state(run, ["seen"]).seen), 3) == [0, 2, 4]

    :ok = Run.stop(run)
    assert Host.whereis(run, ["seen"]) == nil
    assert :erpc.call(far, Run, :alive?, [run]) == false
  end

  test "when the other machine dies, the boxes here go on, and what they send is lost and said to be",
       %{machine: _} do
    {:ok, doomed} = Machine.start()
    {:ok, run} = Run.start(plan(graph()), place: %{["work"] => doomed.node}, watch: true)
    on_exit(fn -> Run.stop(run) end)
    assert_receive {:rubedo, ^run, {:deliver, ["seen"], "in", _, 0}}, 2_000

    :ok = Machine.stop(doomed)
    assert_receive {:rubedo, ^run, {:lost, {{["tick"], "out"}, {["work"], "in"}}, _}}, 3_000
    assert Process.alive?(Host.whereis(run, ["tick"]))
    assert Process.alive?(Host.whereis(run, ["seen"]))
  end
end
