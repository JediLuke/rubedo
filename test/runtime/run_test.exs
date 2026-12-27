defmodule Rubedo.Runtime.RunTest do
  use ExUnit.Case, async: true

  # boxes crash on purpose here, and each crash is logged
  @moduletag capture_log: true

  alias Rubedo.Core.{Elaborate, Graph, Library, Validate}
  alias Rubedo.Runtime.{Host, Run}

  defp start(graphs, root, opts \\ []) do
    library = Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))
    {:ok, plan} = Elaborate.plan(library, root)
    :ok = Validate.plan(plan)
    {:ok, run} = Run.start(plan, [watch: true] ++ opts)
    on_exit(fn -> Run.stop(run) end)
    run
  end

  defp seen(run, path), do: Run.state(run, path).seen |> Enum.reverse()

  # Wait until `condition` holds; the runtime is asynchronous, so a test
  # asks until it is so, and never sleeps for a guessed time.
  defp await(condition, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(condition, deadline)
  end

  defp do_await(condition, deadline) do
    case condition.() do
      falsy when falsy in [nil, false] ->
        if System.monotonic_time(:millisecond) > deadline,
          do: flunk("the condition did not hold in time")

        Process.sleep(5)
        do_await(condition, deadline)

      value ->
        value
    end
  end

  defp doubler do
    Graph.new("doubler")
    |> Graph.add_node("in", "input", %{"port" => "x"})
    |> Graph.add_node("double", "math", %{"op" => "mul", "arg" => 2})
    |> Graph.add_node("out", "output", %{"port" => "y"})
    |> Graph.connect({"in", "out"}, {"double", "in"})
    |> Graph.connect({"double", "out"}, {"out", "in"})
  end

  test "messages flow down a chain, in order" do
    graph =
      Graph.new("chain")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 20})
      |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 100})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"add", "in"})
      |> Graph.connect({"add", "out"}, {"seen", "in"})

    run = start([graph], "chain")
    await(fn -> length(seen(run, ["seen"])) == 20 end)
    assert seen(run, ["seen"]) == Enum.to_list(100..119)
  end

  test "a graph used as a box runs as whatever is inside it" do
    main =
      Graph.new("main")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 5})
      |> Graph.add_node("twice", "doubler")
      |> Graph.add_node("again", "doubler")
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"twice", "x"})
      |> Graph.connect({"twice", "y"}, {"again", "x"})
      |> Graph.connect({"again", "y"}, {"seen", "in"})

    run = start([doubler(), main], "main")
    await(fn -> length(seen(run, ["seen"])) == 5 end)
    assert seen(run, ["seen"]) == [0, 4, 8, 12, 16]
    assert Host.whereis(run, ["twice", "double"]) != nil
    assert Host.whereis(run, ["twice"]) == nil
  end

  test "the outermost graph takes messages from outside and shows what leaves" do
    run = start([doubler()], "doubler")
    Run.inject(run, ["in"], "in", 21)
    assert_receive {:rubedo, ^run, {:deliver, ["out"], "in", envelope, 42}}
    # the message that left was caused by the one the doubler emitted
    assert envelope.from == {["double"], "out"}
    assert Run.state(run, ["out"]) == {:last, 42}
  end

  test "every message knows what caused it and what began the chain" do
    graph =
      Graph.new("chain")
      |> Graph.add_node("tick", "inject", %{"payload" => 1})
      |> Graph.add_node("a", "math", %{"op" => "add", "arg" => 1})
      |> Graph.add_node("b", "math", %{"op" => "add", "arg" => 1})
      |> Graph.connect({"tick", "out"}, {"a", "in"})
      |> Graph.connect({"a", "out"}, {"b", "in"})

    run = start([graph], "chain")
    assert_receive {:rubedo, ^run, {:emit, %{from: {["tick"], "out"}} = first, 1}}
    assert_receive {:rubedo, ^run, {:emit, %{from: {["a"], "out"}} = second, 2}}
    assert_receive {:rubedo, ^run, {:emit, %{from: {["b"], "out"}} = third, 3}}

    assert first.parents == [] and first.root == first.id
    assert first.id == {["tick"], {0, 0}}
    assert second.parents == [first.id] and second.root == first.id
    assert third.parents == [second.id] and third.root == first.id
  end

  test "a slow box holds a fast one back at the wire's capacity" do
    graph =
      Graph.new("slow")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1})
      |> Graph.add_node("slow", "sleep", %{"ms" => 40})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"slow", "in"}, capacity: 3)
      |> Graph.connect({"slow", "out"}, {"seen", "in"})

    run = start([graph], "slow")
    assert_receive {:rubedo, ^run, {:blocked, ["tick"]}}, 1_000

    # However long this goes on, the fast box is never more than the wire's
    # capacity, and the one message it is holding, ahead of the slow one.
    for _ <- 1..5 do
      Process.sleep(50)
      sent = Run.state(run, ["tick"]).sent
      arrived = length(seen(run, ["seen"]))
      assert sent - arrived <= 3 + 1 + 1
      # the slow box's own mailbox stays short: what the wire holds, and the
      # credit coming back from the box after it
      assert {:message_queue_len, queued} =
               Process.info(Host.whereis(run, ["slow"]), :message_queue_len)

      assert queued <= 8
    end

    # and nothing is lost or reordered
    arrived = seen(run, ["seen"])
    assert arrived == Enum.to_list(0..(length(arrived) - 1))
  end

  test "a wire whose overflow is to drop throws away what does not fit, and says so" do
    graph =
      Graph.new("lossy")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 40})
      |> Graph.add_node("slow", "sleep", %{"ms" => 20})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"slow", "in"}, capacity: 2, overflow: :drop)
      |> Graph.connect({"slow", "out"}, {"seen", "in"})

    run = start([graph], "lossy")

    assert_receive {:rubedo, ^run, {:dropped, {{["tick"], "out"}, {["slow"], "in"}}, _envelope}},
                   1_000

    await(fn -> Run.state(run, ["tick"]).sent == 40 end)
    refute Run.status(run, ["tick"]).blocked
    arrived = await(fn -> (s = seen(run, ["seen"])) != [] and s end)
    assert arrived == Enum.sort(arrived)
  end

  test "a box that crashes starts again, and the rest carry on" do
    graph =
      Graph.new("crashy")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 2, "count" => 10})
      |> Graph.add_node("fragile", "fragile", %{"crash_on" => 3})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"fragile", "in"})
      |> Graph.connect({"fragile", "out"}, {"seen", "in"})

    run = start([graph], "crashy")
    first = Host.whereis(run, ["fragile"])
    assert_receive {:rubedo, ^run, {:started, ["fragile"]}}
    # ...and once more, after the message it cannot survive
    assert_receive {:rubedo, ^run, {:started, ["fragile"]}}, 1_000

    await(fn -> 9 in seen(run, ["seen"]) end)
    arrived = seen(run, ["seen"])
    refute 3 in arrived
    assert arrived == Enum.sort(arrived)
    assert Enum.take(arrived, 3) == [0, 1, 2]
    assert Host.whereis(run, ["fragile"]) != first
    assert Run.alive?(run)
  end

  test "a crash does not leave the box upstream waiting for credit for ever" do
    graph =
      Graph.new("crashy")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "count" => 30})
      |> Graph.add_node("fragile", "fragile", %{"crash_on" => 5})
      |> Graph.add_node("slow", "sleep", %{"ms" => 3})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"tick", "out"}, {"fragile", "in"}, capacity: 1)
      |> Graph.connect({"fragile", "out"}, {"slow", "in"}, capacity: 1)
      |> Graph.connect({"slow", "out"}, {"seen", "in"})

    run = start([graph], "crashy")
    await(fn -> 29 in seen(run, ["seen"]) end, 5_000)
    refute Run.status(run, ["tick"]).blocked
  end

  test "a failure the box expects leaves on its fail port" do
    graph =
      Graph.new("failing")
      |> Graph.add_node("in", "input", %{"port" => "x"})
      |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 1})
      |> Graph.add_node("good", "collect")
      |> Graph.add_node("bad", "collect")
      |> Graph.connect({"in", "out"}, {"add", "in"})
      |> Graph.connect({"add", "out"}, {"good", "in"})
      |> Graph.connect({"add", "fail"}, {"bad", "in"})

    run = start([graph], "failing")
    host = Host.whereis(run, ["add"])
    Run.inject(run, ["in"], "in", 1)
    Run.inject(run, ["in"], "in", "one")
    Run.inject(run, ["in"], "in", 2)

    await(fn -> seen(run, ["good"]) == [2, 3] end)
    assert seen(run, ["bad"]) == [%{"reason" => "not a number", "port" => "in", "payload" => "one"}]
    # it did not crash to do it
    assert Host.whereis(run, ["add"]) == host
  end

  test "the same failure with nothing wired to the fail port is a crash" do
    graph =
      Graph.new("failing")
      |> Graph.add_node("in", "input", %{"port" => "x"})
      |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 1})
      |> Graph.add_node("good", "collect")
      |> Graph.connect({"in", "out"}, {"add", "in"})
      |> Graph.connect({"add", "out"}, {"good", "in"})

    run = start([graph], "failing")
    host = Host.whereis(run, ["add"])
    ref = Process.monitor(host)
    Run.inject(run, ["in"], "in", "one")
    assert_receive {:DOWN, ^ref, :process, ^host, {%RuntimeError{message: message}, _}}
    assert message =~ "nothing is wired to its fail port"

    # a message sent to a box while it is down is lost, so wait for it to be back
    await(fn -> Host.whereis(run, ["add"]) not in [nil, host] end)
    Run.inject(run, ["in"], "in", 2)
    await(fn -> seen(run, ["good"]) == [3] end)
  end

  test "a loop through a delay goes round" do
    graph =
      Graph.new("ring")
      |> Graph.add_node("start", "inject", %{"payload" => 0})
      |> Graph.add_node("both", "merge")
      |> Graph.add_node("add", "math", %{"op" => "add", "arg" => 1})
      |> Graph.add_node("small", "filter", %{"test" => "lt", "arg" => 10})
      |> Graph.add_node("back", "delay", %{"ms" => 1})
      |> Graph.add_node("seen", "collect")
      |> Graph.connect({"start", "out"}, {"both", "in"})
      |> Graph.connect({"both", "out"}, {"add", "in"})
      |> Graph.connect({"add", "out"}, {"small", "in"})
      |> Graph.connect({"small", "out"}, {"back", "in"})
      |> Graph.connect({"back", "out"}, {"both", "in"})
      |> Graph.connect({"small", "rejected"}, {"seen", "in"})

    run = start([graph], "ring")
    await(fn -> seen(run, ["seen"]) == [10] end)
  end

  test "boxes that crash too fast take the whole run down" do
    graph =
      Graph.new("doomed")
      |> Graph.add_node("tick", "inject", %{"every_ms" => 1, "payload" => "boom"})
      |> Graph.add_node("fragile", "fragile", %{"crash_on" => "boom"})
      |> Graph.connect({"tick", "out"}, {"fragile", "in"})

    run = start([graph], "doomed", max_restarts: 3, max_seconds: 5)
    await(fn -> not Run.alive?(run) end)
  end

  test "stopping a run stops every box in it" do
    graph = Graph.new("g") |> Graph.add_node("tick", "inject", %{"every_ms" => 1})
    run = start([graph], "g")
    host = Host.whereis(run, ["tick"])
    assert Process.alive?(host)
    :ok = Run.stop(run)
    refute Process.alive?(host)
    refute Run.alive?(run)
    assert :ok = Run.stop(run)
  end
end
