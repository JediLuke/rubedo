defmodule Rubedo.FuseReplayTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Rubedo.Core.{Elaborate, Fuse, Graph, Library, Validate}
  alias Rubedo.Runtime.{Journal, Recorder, Replay, Run, Scheduler}

  @moduletag capture_log: true

  defp plan(graph) do
    library = Library.new(Rubedo.Kinds.all()) |> Library.put(graph)
    {:ok, plan} = Elaborate.plan(library, graph.name)
    :ok = Validate.plan(plan)
    plan
  end

  # what every collect box of the graph saw by the time the run went quiet
  defp outcome(plan, opts) do
    {:ok, run} = Run.start(plan, [mode: :test] ++ opts)
    {:quiet, _} = Scheduler.advance(run)

    seen =
      for {[id], %{kind: "collect"}} <- plan.instances, into: %{} do
        {id, Enum.reverse(Run.state(run, [id]).seen)}
      end

    hosts = map_size(Rubedo.Runtime.Host.settings(run).plan.instances)
    Run.stop(run)
    {seen, hosts}
  end

  # give -> s1 -> s2 -> ... -> end, with a collector on every port that leads nowhere else
  defp chain(steps, payloads) do
    graph =
      Graph.new("chain")
      |> Graph.add_node("give", "inject", %{"payloads" => payloads, "every_ms" => 5})
      |> Graph.add_node("end", "collect")
      |> Graph.add_node("fails", "collect", %{})

    ids = for n <- 1..length(steps), do: "s#{n}"

    graph =
      Enum.zip(ids, steps)
      |> Enum.reduce(graph, fn {id, {kind, config}}, g ->
        g =
          g
          |> Graph.add_node(id, kind, config)
          |> Graph.add_node(id <> " fail", "collect")
          |> Graph.connect({id, "fail"}, {id <> " fail", "in"})

        if kind == "filter",
          do:
            g
            |> Graph.add_node(id <> " no", "collect")
            |> Graph.connect({id, "rejected"}, {id <> " no", "in"}),
          else: g
      end)

    [first | _] = ids

    Enum.chunk_every(ids, 2, 1, :discard)
    |> Enum.reduce(Graph.connect(graph, {"give", "out"}, {first, "in"}), fn [a, b], g ->
      Graph.connect(g, {a, "out"}, {b, "in"})
    end)
    |> Graph.connect({List.last(ids), "out"}, {"end", "in"})
  end

  defp step do
    one_of([
      tuple(
        {constant("math"),
         fixed_map(%{"op" => member_of(~w(add sub mul)), "arg" => integer(-5..5)})}
      ),
      tuple(
        {constant("filter"), fixed_map(%{"test" => member_of(~w(even odd)), "arg" => constant(0)})}
      ),
      tuple(
        {constant("filter"),
         fixed_map(%{"test" => member_of(~w(gt lt)), "arg" => integer(-20..20)})}
      )
    ])
  end

  describe "fusing" do
    test "a run of pure boxes becomes one box, and does what the run did" do
      steps = [
        {"math", %{"op" => "mul", "arg" => 3}},
        {"filter", %{"test" => "even"}},
        {"math", %{"op" => "add", "arg" => 1}}
      ]

      plan = plan(chain(steps, [1, 2, "three", 4]))

      assert Fuse.chains(plan) == [[["s1"], ["s2"], ["s3"]]]

      {plain, plain_hosts} = outcome(plan, [])
      {fused, fused_hosts} = outcome(plan, fuse: true)

      assert plain == fused
      assert plain["end"] == [7, 13]
      assert plain["s2 no"] == [3]
      assert [%{"reason" => "not a number", "payload" => "three"}] = plain["s1 fail"]
      assert fused_hosts == plain_hosts - 2
    end

    test "boxes that keep state, or share a wire, are left as they are" do
      graph =
        Graph.new("g")
        |> Graph.add_node("give", "inject", %{"payloads" => [1], "every_ms" => 5})
        |> Graph.add_node("a", "math", %{"op" => "add", "arg" => 1})
        |> Graph.add_node("b", "math", %{"op" => "add", "arg" => 1})
        |> Graph.add_node("c", "math", %{"op" => "add", "arg" => 1})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"give", "out"}, {"a", "in"})
        # a's output goes two ways, so neither way can be folded into a
        |> Graph.connect({"a", "out"}, {"b", "in"})
        |> Graph.connect({"a", "out"}, {"c", "in"})
        |> Graph.connect({"b", "out"}, {"seen", "in"})

      assert Fuse.chains(plan(graph)) == []
      assert Fuse.plan(plan(graph), Rubedo.Kinds.Fused) == plan(graph)
    end

    test "a failure nobody is listening for crashes the fused box, as it would the box alone" do
      graph =
        Graph.new("g")
        |> Graph.add_node("give", "inject", %{"payloads" => [1, "x", 3], "every_ms" => 5})
        |> Graph.add_node("a", "math", %{"op" => "add", "arg" => 1})
        |> Graph.add_node("b", "math", %{"op" => "mul", "arg" => 2})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"give", "out"}, {"a", "in"})
        |> Graph.connect({"a", "out"}, {"b", "in"})
        |> Graph.connect({"b", "out"}, {"seen", "in"})

      {:ok, run} = Run.start(plan(graph), mode: :test, fuse: true, watch: true)
      {:quiet, _} = Scheduler.advance(run)
      assert Enum.reverse(Run.state(run, ["seen"]).seen) == [4, 8]
      assert_received {:rubedo, ^run, {:crashed, ["a"], reason, _}}
      assert reason =~ ~s|a failed ("not a number") and nothing is wired to its fail port|
      Run.stop(run)
    end

    property "any chain of pure boxes gives the same on every port, fused or not" do
      check all(
              steps <- list_of(step(), min_length: 1, max_length: 6),
              payloads <- list_of(one_of([integer(-30..30), constant("x")]), max_length: 8),
              max_runs: 40
            ) do
        plan = plan(chain(steps, payloads))
        {plain, _} = outcome(plan, [])
        {fused, hosts} = outcome(plan, fuse: true)
        assert plain == fused
        # give, end, fails, and a collector for each side port: the chain itself is one box
        assert hosts == map_size(plan.instances) - (length(steps) - 1)
      end
    end
  end

  describe "replay" do
    defp counting(arg) do
      Graph.new("g")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 10})
      |> Graph.add_node("work", "math", %{"op" => "mul", "arg" => arg})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"work", "in"})
      |> Graph.connect({"work", "out"}, {"seen", "in"})
    end

    test "a recording played again gives the same, and its source is not run" do
      {:ok, run} = Run.start(plan(counting(2)), mode: :test)
      {:time, _} = Scheduler.advance(run, for_ms: 35)
      was = Enum.reverse(Run.state(run, ["seen"]).seen)
      events = Recorder.events(run)
      Run.stop(run)
      assert was == [0, 2, 4, 6]

      assert Replay.io(plan(counting(2))) == [["tick"]]
      {:ok, again} = Replay.start(plan(counting(2)), events)
      # the counter has no clock of its own now: when the recording ends, so does the run
      {:quiet, _} = Scheduler.advance(again)
      assert Enum.reverse(Run.state(again, ["seen"]).seen) == was
      Run.stop(again)
    end

    test "the recording played through a changed graph shows what the change would have done" do
      {:ok, run} = Run.start(plan(counting(2)), mode: :test)
      {:time, _} = Scheduler.advance(run, for_ms: 35)
      events = Recorder.events(run)
      Run.stop(run)

      {:ok, again} = Replay.start(plan(counting(10)), events)
      {:quiet, _} = Scheduler.advance(again)
      assert Enum.reverse(Run.state(again, ["seen"]).seen) == [0, 10, 20, 30]
      Run.stop(again)
    end

    test "a live run's journal is enough to play it again after it is gone" do
      path = Path.join(System.tmp_dir!(), "rubedo-journal-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(path) end)

      {:ok, run} = Run.start(plan(counting(3)), journal: path, watch: true)

      for n <- [0, 3, 6, 9],
          do: assert_receive({:rubedo, ^run, {:deliver, ["seen"], "in", _, ^n}}, 2_000)

      Run.stop(run)

      events = Journal.read(path)

      # the journal is cut off where the run was; what the counter is on record as saying is what is replayed
      said = for {_, {:emit, %{from: {["tick"], "out"}}, payload}} <- events, do: payload
      assert Enum.take(said, 4) == [0, 1, 2, 3]
      live = Enum.map(said, &(&1 * 3))

      {:ok, again} = Replay.start(plan(counting(3)), events)
      {:quiet, _} = Scheduler.advance(again)
      assert Enum.reverse(Run.state(again, ["seen"]).seen) == live
      Run.stop(again)
    end

    test "a replay can be stepped through and stopped at a breakpoint" do
      {:ok, run} = Run.start(plan(counting(2)), mode: :test)
      {:time, _} = Scheduler.advance(run, for_ms: 35)
      events = Recorder.events(run)
      Run.stop(run)

      {:ok, again} = Replay.start(plan(counting(2)), events)
      :ok = Scheduler.set_breaks(again, [{["seen"], "in"}])
      assert {:break, %{path: ["seen"], port: "in", payload: 0}} = Scheduler.advance(again)
      assert {:stepped, %{path: ["seen"], payload: 0}} = Scheduler.advance(again, step: true)
      Run.stop(again)
    end
  end
end
