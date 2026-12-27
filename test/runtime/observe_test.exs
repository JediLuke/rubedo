defmodule Rubedo.Runtime.ObserveTest do
  use ExUnit.Case, async: true

  @moduletag capture_log: true

  alias Rubedo.Core.{Elaborate, Graph, Library, Validate}
  alias Rubedo.Runtime.{Journal, Recorder, Run, Scheduler, Trial}

  defp library(graphs),
    do: Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))

  defp start(graph, opts) do
    {:ok, plan} = Elaborate.plan(library([graph]), graph.name)
    :ok = Validate.plan(plan)
    {:ok, run} = Run.start(plan, opts)
    on_exit(fn -> Run.stop(run) end)
    run
  end

  defp seen(run, path), do: Run.state(run, path).seen |> Enum.reverse()

  defp hour_graph do
    Graph.new("slow clock")
    |> Graph.add_node("tick", "inject", %{"every_ms" => 3_600_000, "count" => 3})
    |> Graph.add_node("wait", "delay", %{"ms" => 60_000})
    |> Graph.add_node("seen", "collect")
    |> Graph.connect({"tick", "out"}, {"wait", "in"})
    |> Graph.connect({"wait", "out"}, {"seen", "in"})
  end

  describe "a test run" do
    test "does nothing until it is advanced" do
      run = start(hour_graph(), mode: :test)
      Process.sleep(20)
      assert seen(run, ["seen"]) == []
      assert {:quiet, _} = Scheduler.advance(run)
      assert seen(run, ["seen"]) == [0, 1, 2]
    end

    test "hours pass on its clock in no time on ours" do
      run = start(hour_graph(), mode: :test)
      began = System.monotonic_time(:millisecond)
      assert {:quiet, now} = Scheduler.advance(run)
      # three ticks an hour apart, starting at 0, each held a minute
      assert now == 2 * 3_600_000 + 60_000
      assert System.monotonic_time(:millisecond) - began < 1_000
    end

    test "the clock goes only as far as it is told" do
      run = start(hour_graph(), mode: :test)
      assert {:time, 90_000} = Scheduler.advance(run, for_ms: 90_000)
      assert seen(run, ["seen"]) == [0]
      assert {:time, 3_690_000} = Scheduler.advance(run, for_ms: 3_600_000)
      assert seen(run, ["seen"]) == [0, 1]
    end

    test "two sources into a merge arrive in the same order every time" do
      graph =
        Graph.new("race")
        |> Graph.add_node("a", "inject", %{"payloads" => ["a1", "a2", "a3"], "every_ms" => 2})
        |> Graph.add_node("b", "inject", %{"payloads" => ["b1", "b2", "b3"], "every_ms" => 3})
        |> Graph.add_node("both", "merge")
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"a", "out"}, {"both", "in"})
        |> Graph.connect({"b", "out"}, {"both", "in"})
        |> Graph.connect({"both", "out"}, {"seen", "in"})

      orders =
        for _ <- 1..25 do
          run = start(graph, mode: :test)
          {:quiet, _} = Scheduler.advance(run)
          order = seen(run, ["seen"])
          Run.stop(run)
          order
        end

      assert Enum.uniq(orders) == [["a1", "b1", "a2", "b2", "a3", "b3"]]
    end

    test "can be stepped one message at a time" do
      graph =
        Graph.new("chain")
        |> Graph.add_node("tick", "inject", %{"payloads" => [5]})
        |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 1})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"tick", "out"}, {"add", "in"})
        |> Graph.connect({"add", "out"}, {"seen", "in"})

      run = start(graph, mode: :test)
      assert {:stepped, %{what: :timer, path: ["tick"]}} = Scheduler.advance(run, step: true)

      assert {:stepped, %{what: :message, path: ["add"], payload: 5}} =
               Scheduler.advance(run, step: true)

      assert seen(run, ["seen"]) == []

      assert {:stepped, %{what: :message, path: ["seen"], payload: 6}} =
               Scheduler.advance(run, step: true)

      assert seen(run, ["seen"]) == [6]
      assert {:quiet, _} = Scheduler.advance(run, step: true)
    end

    test "stops before a port with a breakpoint, and goes on when told" do
      graph =
        Graph.new("chain")
        |> Graph.add_node("tick", "inject", %{"payloads" => [1, 2]})
        |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 10})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"tick", "out"}, {"add", "in"})
        |> Graph.connect({"add", "out"}, {"seen", "in"})

      run = start(graph, mode: :test)
      :ok = Scheduler.set_breaks(run, [{["seen"], "in"}])

      assert {:break, %{path: ["seen"], port: "in", payload: 11, from: {["add"], "out"}}} =
               Scheduler.advance(run)

      assert seen(run, ["seen"]) == []
      assert {:break, %{payload: 12}} = Scheduler.advance(run)
      assert seen(run, ["seen"]) == [11]
      assert {:quiet, _} = Scheduler.advance(run)
      assert seen(run, ["seen"]) == [11, 12]
    end

    test "waits for a box that crashes, so nothing sent after is lost" do
      graph =
        Graph.new("crashy")
        |> Graph.add_node("tick", "inject", %{"payloads" => [0, 1, 2, 3, 4, 5]})
        |> Graph.add_node("fragile", "fragile", %{"crash_on" => 3})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"tick", "out"}, {"fragile", "in"})
        |> Graph.connect({"fragile", "out"}, {"seen", "in"})

      for _ <- 1..5 do
        run = start(graph, mode: :test)
        assert {:quiet, _} = Scheduler.advance(run)
        assert seen(run, ["seen"]) == [0, 1, 2, 4, 5]
        Run.stop(run)
      end
    end

    test "takes messages from outside in their turn" do
      graph =
        Graph.new("doubler")
        |> Graph.add_node("in", "input", %{"port" => "x"})
        |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"in", "out"}, {"double", "in"})
        |> Graph.connect({"double", "out"}, {"seen", "in"})

      run = start(graph, mode: :test)
      for n <- [1, 2, 3], do: Run.inject(run, ["in"], "in", n)
      assert {:quiet, _} = Scheduler.advance(run)
      assert seen(run, ["seen"]) == [2, 4, 6]
    end
  end

  describe "the recorder" do
    test "keeps the last messages of every output port" do
      graph =
        Graph.new("chain")
        |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 50})
        |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 100})
        |> Graph.connect({"tick", "out"}, {"add", "in"})

      run = start(graph, mode: :test)
      {:quiet, _} = Scheduler.advance(run)
      assert Recorder.history(run, ["add"], "out") == Enum.to_list(118..149)
      assert Recorder.history(run, ["add"], "nothing") == []
    end

    test "keeps what a box had in hand when it crashed" do
      graph =
        Graph.new("crashy")
        |> Graph.add_node("tick", "inject", %{"payloads" => [1, 3]})
        |> Graph.add_node("fragile", "fragile", %{"crash_on" => 3})
        |> Graph.connect({"tick", "out"}, {"fragile", "in"})

      run = start(graph, mode: :test)
      {:quiet, _} = Scheduler.advance(run)

      assert [%{path: ["fragile"], reason: reason, in_hand: {:data, _, _, _, "in", _, 3}}] =
               Recorder.crashes(run)

      assert reason =~ "no function clause"
    end

    @tag :tmp_dir
    test "writes a journal that reads back as the same events", %{tmp_dir: dir} do
      graph =
        Graph.new("chain")
        |> Graph.add_node("tick", "inject", %{"payloads" => [1, 2]})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"tick", "out"}, {"seen", "in"})

      path = Path.join(dir, "run.journal")
      run = start(graph, mode: :test, journal: path)
      {:quiet, _} = Scheduler.advance(run)
      events = Recorder.events(run)
      Run.stop(run)

      assert Journal.read(path) == events
      assert [1, 2] == for({_at, {:emit, _envelope, payload}} <- events, do: payload)
    end
  end

  describe "a wire whose overflow is latest" do
    test "keeps the newest message that did not fit and delivers it when there is room" do
      graph =
        Graph.new("latest")
        |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 30})
        |> Graph.add_node("slow", "sleep", %{"ms" => 15})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"tick", "out"}, {"slow", "in"}, capacity: 1, overflow: :latest)
        |> Graph.connect({"slow", "out"}, {"seen", "in"})

      run = start(graph, watch: true)
      assert_receive {:rubedo, ^run, {:dropped, _, _}}, 1_000
      assert_receive {:rubedo, ^run, {:deliver, ["seen"], "in", _, 29}}, 2_000
      arrived = seen(run, ["seen"])
      assert arrived == Enum.sort(arrived)
      assert length(arrived) < 30
    end
  end

  describe "a graph that is a test" do
    defp doubler do
      Graph.new("doubler")
      |> Graph.add_node("in", "input", %{"port" => "x"})
      |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
      |> Graph.add_node("out", "output", %{"port" => "y"})
      |> Graph.connect({"in", "out"}, {"double", "in"})
      |> Graph.connect({"double", "out"}, {"out", "in"})
    end

    defp test_graph(wanted) do
      Graph.new("test doubler")
      |> Graph.add_node("give", "inject", %{"payloads" => [1, 2, 3], "every_ms" => 1_000})
      |> Graph.add_node("it", "doubler")
      |> Graph.add_node("doubles", "expect", %{"equals" => wanted})
      |> Graph.connect({"give", "out"}, {"it", "x"})
      |> Graph.connect({"it", "y"}, {"doubles", "in"})
    end

    test "passes when every expectation is met" do
      assert %{passed: true, outcome: {:quiet, 2_000}, verdicts: [%{path: ["doubles"], ok: true}]} =
               Trial.run(library([doubler(), test_graph([2, 4, 6])]), "test doubler")
    end

    test "fails and says what was seen" do
      assert %{passed: false, verdicts: [%{ok: false, message: message}]} =
               Trial.run(library([doubler(), test_graph([2, 4, 7])]), "test doubler")

      assert message == "expected [2, 4, 7], saw [2, 4, 6]"
    end

    test "fails when a box crashed, whatever the expectations say" do
      graph =
        Graph.new("test crash")
        |> Graph.add_node("give", "inject", %{"payloads" => [1, 3]})
        |> Graph.add_node("fragile", "fragile", %{"crash_on" => 3})
        |> Graph.add_node("one", "expect", %{"count" => 1})
        |> Graph.connect({"give", "out"}, {"fragile", "in"})
        |> Graph.connect({"fragile", "out"}, {"one", "in"})

      assert %{passed: false, verdicts: [%{ok: true}], crashes: [%{path: ["fragile"]}]} =
               Trial.run(library([graph]), "test crash")
    end

    test "fails with the reason when the graph cannot run" do
      graph = Graph.new("test bad") |> Graph.add_node("m", "math", %{"op" => "div", "arg" => 0})

      assert %{passed: false, problems: [%{code: :bad_config}]} =
               Trial.run(library([graph]), "test bad")
    end

    test "a graph that never goes quiet fails, unless it is told how long to go on" do
      graph =
        Graph.new("test forever")
        |> Graph.add_node("tick", "inject", %{"every_ms" => 10_000})
        |> Graph.add_node("six", "expect", %{"count" => 7, "each" => %{"test" => "lt", "arg" => 7}})
        |> Graph.connect({"tick", "out"}, {"six", "in"})

      assert %{passed: true, outcome: {:time, 60_000}} =
               Trial.run(library([graph]), "test forever", for_ms: 60_000)

      assert %{passed: false, outcome: {:budget, _}} = Trial.run(library([graph]), "test forever")
    end

    test "run_all runs the graphs whose names begin with test" do
      results = Trial.run_all(library([doubler(), test_graph([2, 4, 6])]))
      assert Map.keys(results) == ["test doubler"]
    end
  end

  describe "a box of Elixir" do
    defp code(source, extra \\ %{}) do
      Graph.new("code")
      |> Graph.add_node("give", "inject", %{"payloads" => [1, 2, 3]})
      |> Graph.add_node("mine", "elixir", Map.merge(%{"source" => source}, extra))
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"give", "out"}, {"mine", "in"})
      |> Graph.connect({"mine", "out"}, {"seen", "in"})
    end

    test "runs the handle it defines, with state from its init" do
      source = """
      def init(config), do: config["start"]

      def handle("in", n, total) do
        {:ok, [{:emit, "out", total + n}], total + n}
      end
      """

      run = start(code(source, %{"start" => 100}), mode: :test)
      {:quiet, _} = Scheduler.advance(run)
      assert seen(run, ["seen"]) == [101, 103, 106]
    end

    test "source that does not parse is refused before anything runs" do
      {:ok, plan} = Elaborate.plan(library([code("def handle(")]), "code")
      assert {:error, [%{code: :bad_config, at: ["mine"], message: message}]} = Validate.plan(plan)
      assert message =~ "line 1"
    end

    test "source may not define a module of its own" do
      source = "defmodule Elixir.Enum do\nend\ndef handle(_, _, s), do: {:ok, [], s}"
      {:ok, plan} = Elaborate.plan(library([code(source)]), "code")
      assert {:error, [%{code: :bad_config, message: message}]} = Validate.plan(plan)
      assert message =~ "may not define another"
    end
  end
end
