defmodule Rubedo.KindsTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Editor, Elaborate, Graph, Kind, Library, Validate}
  alias Rubedo.Kinds.{Fuzzy, Rules.Datalog, Sheet.Formula}
  alias Rubedo.Runtime.{Run, Scheduler}

  defp library(graphs),
    do: Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))

  # Run a graph to the end and say what its collect boxes saw.
  defp outcome(graph) do
    {:ok, plan} = Elaborate.plan(library([graph]), graph.name)
    :ok = Validate.plan(plan)
    :ok = Validate.graphs(library([graph]))
    {:ok, run} = Run.start(plan, mode: :test)
    {:quiet, _} = Scheduler.advance(run)

    seen =
      for {[id], %{kind: "collect"}} <- plan.instances,
          into: %{},
          do: {id, Enum.reverse(Run.state(run, [id]).seen)}

    Run.stop(run)
    seen
  end

  # one box under test: `feeds` is `%{port => [payloads]}`, `outs` the output ports to collect
  defp try_box(kind, config, feeds, outs) do
    graph = Graph.new("try") |> Graph.add_node("box", kind, config)

    graph =
      Enum.reduce(feeds, graph, fn {port, payloads}, g ->
        g
        |> Graph.add_node("give " <> port, "inject", %{"payloads" => payloads, "every_ms" => 10})
        |> Graph.connect({"give " <> port, "out"}, {"box", port})
      end)

    graph =
      Enum.reduce(outs, graph, fn port, g ->
        g |> Graph.add_node(port, "collect") |> Graph.connect({"box", port}, {port, "in"})
      end)

    outcome(graph)
  end

  test "every kind that comes with the tool accepts the config it is first given" do
    defaults = Rubedo.Kinds.defaults()

    for {name, module} <- Rubedo.Kinds.all() do
      # a language whose compiler is not on this computer says so, and that is all it can say
      if name == "gleam" and Rubedo.Kinds.Gleam.compiler() == nil do
        assert {:error, "Gleam is not installed" <> _} =
                 Kind.check(module, Map.fetch!(defaults, name))
      else
        assert Kind.check(module, Map.fetch!(defaults, name)) == :ok,
               "#{name} refuses its own default"
      end

      assert %{in: _, out: _} = module.ports(defaults[name])
      assert %{sections: [_ | _]} = Editor.for(name, module, defaults[name])
    end
  end

  describe "fuzzy" do
    @fan Rubedo.Kinds.defaults()["fuzzy"]

    test "membership of a triangle and of a shoulder" do
      assert Fuzzy.membership(15, [10, 20, 30]) == 0.5
      assert Fuzzy.membership(20, [10, 20, 30]) == 1.0
      assert Fuzzy.membership(35, [10, 20, 30]) == 0.0
      # a peak at the end stays full beyond it
      assert Fuzzy.membership(-5, [0, 0, 20]) == 1.0
      assert Fuzzy.membership(45, [20, 40, 40]) == 1.0
    end

    test "cold gives a low answer, hot a high one, and in between it slides" do
      assert %{"fan" => [cold, mild, hot]} =
               try_box("fuzzy", @fan, %{"temp" => [2, 20.5, 38]}, ["fan"])

      assert cold < 25 and hot > 75
      assert cold < mild and mild < hot
    end

    test "when no rule fires the message leaves on fail, with the reason" do
      only_cold = put_in(@fan["rules"], [%{"if" => %{"temp" => "cold"}, "then" => "low"}])

      assert %{"fail" => [%{"reason" => "no rule fired", "payload" => 30}], "fan" => []} =
               try_box("fuzzy", only_cold, %{"temp" => [30]}, ["fan", "fail"])
    end

    test "with two inputs it waits to hear from both, and a rule is as strong as its weakest condition" do
      config = %{
        "inputs" => %{
          "temp" => %{"range" => [0, 40], "sets" => %{"hot" => [20, 40, 40]}},
          "humid" => %{"range" => [0, 100], "sets" => %{"wet" => [50, 100, 100]}}
        },
        "output" => %{"name" => "fan", "range" => [0, 100], "sets" => %{"high" => [50, 100, 100]}},
        "rules" => [%{"if" => %{"temp" => "hot", "humid" => "wet"}, "then" => "high"}]
      }

      assert Fuzzy.infer(config, %{"temp" => 40, "humid" => 100}) ==
               Fuzzy.infer(config, %{"temp" => 40, "humid" => 100})

      {:ok, strong} = Fuzzy.infer(config, %{"temp" => 40, "humid" => 100})
      {:ok, weak} = Fuzzy.infer(config, %{"temp" => 40, "humid" => 55})
      assert weak < strong
      assert Fuzzy.infer(config, %{"temp" => 10, "humid" => 100}) == :none

      # one input alone says nothing
      assert %{"fan" => []} = try_box("fuzzy", config, %{"temp" => [40]}, ["fan"])
    end

    test "a rule about a set that is not there is refused, by number" do
      bad = put_in(@fan["rules"], [%{"if" => %{"temp" => "tepid"}, "then" => "low"}])
      assert Fuzzy.check(bad) == {:error, ~s(rule 1: there is no temp that is "tepid")}
    end

    test "its editor has a row for every set and a picture of every variable" do
      editor = Editor.for("fuzzy", Fuzzy, @fan)
      assert Enum.map(editor.sections, & &1.heading) == ["input temp", "output fan", "rules"]
      assert [%{label: "temp", range: {0, 40}, sets: sets}, %{label: "fan"}] = editor.plots
      assert {"warm", [[0, 0], [10, 0], [20, 1], [30, 0], [40, 0]]} in sets
      assert {"cold", [[0, 1], [0, 1], [20, 0], [40, 0]]} in sets
    end
  end

  describe "decision table" do
    @table %{
      "rules" => [
        %{"when" => %{"age" => %{"gte" => 65}}, "then" => %{"discount" => 20}},
        %{
          "when" => %{"member" => true, "age" => %{"gte" => 18, "lt" => 65}},
          "then" => %{"discount" => 10}
        }
      ]
    }

    test "the first row that holds answers" do
      people = [%{"age" => 70, "member" => true}, %{"age" => 30, "member" => true}]

      assert %{"out" => [%{"discount" => 20}, %{"discount" => 10}]} =
               try_box("decision_table", @table, %{"in" => people}, ["out"])
    end

    test "nothing matching is a failure, unless there is a default" do
      nobody = [%{"age" => 30, "member" => false}]

      assert %{"fail" => [%{"reason" => "no rule matched"}]} =
               try_box("decision_table", @table, %{"in" => nobody}, ["out", "fail"])

      with_default = Map.put(@table, "default", %{"discount" => 0})

      assert %{"out" => [%{"discount" => 0}]} =
               try_box("decision_table", with_default, %{"in" => nobody}, ["out"])
    end

    test "a test it does not know is refused" do
      bad = %{"rules" => [%{"when" => %{"age" => %{"about" => 3}}, "then" => %{}}]}
      assert {:error, "rule 1" <> _} = Rubedo.Kinds.DecisionTable.check(bad)
    end
  end

  describe "statechart" do
    @door %{
      "initial" => "closed",
      "transitions" => [
        %{"from" => "closed", "on" => "open", "to" => "opened"},
        %{"from" => "opened", "on" => "close", "to" => "closed"},
        %{"from" => "closed", "on" => "lock", "to" => "locked"},
        %{"from" => "locked", "on" => "unlock", "to" => "closed"}
      ]
    }

    test "says where it begins, moves on events, and says which events it had no move for" do
      events = ["open", "lock", "close", %{"event" => "lock"}, "open"]

      assert %{"state" => ["closed", "opened", "closed", "locked"], "ignored" => ignored} =
               try_box("statechart", @door, %{"event" => events}, ["state", "ignored"])

      assert ignored == [
               %{"event" => "lock", "state" => "opened"},
               %{"event" => "open", "state" => "locked"}
             ]
    end

    test "two moves from one state on one event is refused" do
      twice =
        update_in(
          @door["transitions"],
          &(&1 ++ [%{"from" => "closed", "on" => "open", "to" => "locked"}])
        )

      assert Rubedo.Kinds.Statechart.check(twice) == {:error, "closed has two moves on open"}
    end
  end

  describe "sheet" do
    @bill %{
      "inputs" => ["price", "qty"],
      "cells" => %{
        "net" => "=price * qty",
        "tax" => "=net * 0.2",
        "total" => "=net + tax",
        "big" => "=if(total > 100, 1, 0)"
      },
      "outputs" => ["total", "big"]
    }

    test "formulas read as arithmetic does" do
      assert {:ok, ast} = Formula.parse("1 + 2 * (3 - 1) / 4")
      assert Formula.eval(ast, %{}) == {:ok, 2.0}
      assert {:ok, ast} = Formula.parse("-max(a, 3) + abs(b)")
      assert Formula.eval(ast, %{"a" => 5, "b" => -2}) == {:ok, -3}
      assert Formula.refs(ast) == ["a", "b"]
      assert Formula.eval(ast, %{"a" => 5}) == :unknown
      assert {:error, "there is no function named sum"} = Formula.parse("sum(a)")
      assert {:error, _} = Formula.parse("1 +")
      assert {:error, _} = Formula.parse("(1 + 2")
    end

    test "nothing leaves until every input a cell reads has arrived, then outputs follow the inputs" do
      assert %{"total" => [24.0, 120.0], "big" => [0, 1]} =
               try_box("sheet", @bill, %{"price" => [10, 10, 50], "qty" => [2]}, ["total", "big"])
    end

    test "an output is sent only when its value changes" do
      # big stays 0 while total moves, and a repeated input changes nothing
      assert %{"total" => [12.0, 24.0], "big" => [0]} =
               try_box("sheet", @bill, %{"price" => [10, 10], "qty" => [1, 1, 2]}, ["total", "big"])
    end

    test "a formula that goes wrong is a failure, not a blank" do
      config = %{"inputs" => ["x"], "cells" => %{"inv" => "=1 / x"}, "outputs" => ["inv"]}

      assert %{"inv" => [0.5], "fail" => [%{"reason" => "inv: division by zero", "payload" => 0}]} =
               try_box("sheet", config, %{"x" => [2, 0]}, ["inv", "fail"])
    end

    test "cells that read each other in a loop are refused, and the loop is named" do
      config = %{
        "inputs" => [],
        "cells" => %{"a" => "=b + 1", "b" => "=c", "c" => "=a"},
        "outputs" => []
      }

      assert {:error, "the cells go round in a loop: a -> b -> c -> a"} =
               Rubedo.Kinds.Sheet.check(config)

      unknown = %{"inputs" => ["x"], "cells" => %{"a" => "=y"}, "outputs" => []}
      assert {:error, "a reads y, which is not a cell"} = Rubedo.Kinds.Sheet.check(unknown)
    end
  end

  describe "rules" do
    @reach ["path(X, Y) :- edge(X, Y).", "path(X, Z) :- edge(X, Y), path(Y, Z)."]

    defp derive(rules, facts) do
      {:ok, program} = Datalog.program(rules)
      Datalog.run(program, MapSet.new(facts)) |> MapSet.difference(MapSet.new(facts)) |> Enum.sort()
    end

    test "conclusions follow through as many steps as it takes" do
      edges = [["edge", "a", "b"], ["edge", "b", "c"], ["edge", "c", "d"]]

      assert derive(@reach, edges) ==
               for(
                 {x, y} <- [{"a", "b"}, {"a", "c"}, {"a", "d"}, {"b", "c"}, {"b", "d"}, {"c", "d"}],
                 do: ["path", x, y]
               )
    end

    test "a loop in the facts ends" do
      edges = [["edge", 1, 2], ["edge", 2, 3], ["edge", 3, 1]]
      assert length(derive(@reach, edges)) == 9
    end

    test "a long chain is worked out in reasonable time" do
      edges = for n <- 1..120, do: ["edge", n, n + 1]
      {time, derived} = :timer.tc(fn -> derive(@reach, edges) end)
      assert length(derived) == div(121 * 120, 2)
      assert time < 5_000_000
    end

    test "negation, comparison and constants" do
      rules = [
        "leaves(X) :- edge(X, Y).",
        "dead_end(X) :- node(X), not leaves(X).",
        "uphill(X, Y) :- edge(X, Y), X < Y.",
        "from_one(Y) :- edge(1, Y)."
      ]

      facts = [
        ["node", 1],
        ["node", 2],
        ["node", 3],
        ["edge", 1, 2],
        ["edge", 2, 1],
        ["edge", 1, 3]
      ]

      assert derive(rules, facts) == [
               ["dead_end", 3],
               ["from_one", 2],
               ["from_one", 3],
               ["leaves", 1],
               ["leaves", 2],
               ["uphill", 1, 2],
               ["uphill", 1, 3]
             ]
    end

    test "what cannot be worked out is refused, with the reason" do
      assert Datalog.program(["p(X) :- q(Y)."]) ==
               {:error, "rule 1: X appears nowhere in the body that would give it a value"}

      assert Datalog.program(["p(X) :- not q(X)."]) ==
               {:error, "rule 1: X appears nowhere in the body that would give it a value"}

      assert Datalog.program(["p(X) :- r(X), not q(X).", "q(X) :- r(X), not p(X)."]) ==
               {:error, "a relation depends on its own negation"}

      assert {:error, "rule 2: " <> _} = Datalog.program(["p(X) :- q(X).", "nonsense"])

      assert Rubedo.Kinds.Rules.check(%{"rules" => @reach, "output" => ["reach"]}) ==
               {:error, "no rule concludes reach"}
    end

    test "as a box: changes to the facts go in, changes to the conclusions come out" do
      changes = [
        %{"assert" => [["edge", "a", "b"]], "retract" => []},
        %{"assert" => [["edge", "b", "c"]], "retract" => []},
        # nothing new follows from a fact it already has
        %{"assert" => [["edge", "a", "b"]], "retract" => []},
        %{"assert" => [], "retract" => [["edge", "a", "b"]]}
      ]

      assert %{"derived" => derived} =
               try_box("rules", %{"rules" => @reach, "output" => ["path"]}, %{"facts" => changes}, [
                 "derived"
               ])

      assert derived == [
               %{"assert" => [["path", "a", "b"]], "retract" => []},
               %{"assert" => [["path", "a", "c"], ["path", "b", "c"]], "retract" => []},
               %{"assert" => [], "retract" => [["path", "a", "b"], ["path", "a", "c"]]}
             ]
    end

    test "messages become a collection, rules run over it, and the collection is gathered again" do
      graph =
        Graph.new("pipeline")
        |> Graph.add_node("give", "inject", %{
          "payloads" => [["a", "b"], ["b", "c"]],
          "every_ms" => 5
        })
        |> Graph.add_node("edges", "to_changes", %{"relation" => "edge"})
        |> Graph.add_node("reach", "rules", %{"rules" => @reach, "output" => ["path"]})
        |> Graph.add_node("all", "gather")
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"give", "out"}, {"edges", "in"})
        |> Graph.connect({"edges", "out"}, {"reach", "facts"})
        |> Graph.connect({"reach", "derived"}, {"all", "in"})
        |> Graph.connect({"all", "out"}, {"seen", "in"})

      assert %{"seen" => [_first, last]} = outcome(graph)
      assert last == [["path", "a", "b"], ["path", "a", "c"], ["path", "b", "c"]]
    end

    test "a wire that carries a collection cannot be joined to a port that takes numbers" do
      graph =
        Graph.new("wrong")
        |> Graph.add_node("reach", "rules", %{"rules" => @reach, "output" => ["path"]})
        |> Graph.add_node("fan", "fuzzy", Rubedo.Kinds.defaults()["fuzzy"])
        |> Graph.connect({"reach", "derived"}, {"fan", "temp"})

      assert {:error, [%{code: :type_mismatch, message: message}]} =
               Validate.graphs(library([graph]))

      assert message =~ "reach.derived sends changes and fan.temp takes number"
    end
  end
end
