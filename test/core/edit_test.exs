defmodule Rubedo.Core.EditTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Edit, Editor, Elaborate, Format, Graph, Library, Trace, Type, Validate}
  alias Rubedo.Runtime.{Recorder, Run, Scheduler}

  defp library(graphs),
    do: Enum.reduce(graphs, Library.new(Rubedo.Kinds.all()), &Library.put(&2, &1))

  defp chain do
    Graph.new("main")
    |> Graph.add_node("give", "inject", %{"payloads" => [1, 2, 3, 4]})
    |> Graph.add_node("triple", "math", %{"op" => "mul", "arg" => 3})
    |> Graph.add_node("plus", "math", %{"op" => "add", "arg" => 1})
    |> Graph.add_node("evens", "filter", %{"test" => "even"})
    |> Graph.add_node("even", "collect")
    |> Graph.add_node("odd", "collect")
    |> Graph.connect({"give", "out"}, {"triple", "in"})
    |> Graph.connect({"triple", "out"}, {"plus", "in"}, capacity: 3)
    |> Graph.connect({"plus", "out"}, {"evens", "in"})
    |> Graph.connect({"evens", "out"}, {"even", "in"})
    |> Graph.connect({"evens", "rejected"}, {"odd", "in"})
  end

  # what every collect box of a library's graph saw, when run to the end
  defp outcome(library, root) do
    {:ok, plan} = Elaborate.plan(library, root)
    :ok = Validate.plan(plan)
    {:ok, run} = Run.start(plan, mode: :test)
    {:quiet, _} = Scheduler.advance(run)

    seen =
      for {path, %{kind: "collect"}} <- plan.instances, into: %{} do
        {List.last(path), Enum.reverse(Run.state(run, path).seen)}
      end

    Run.stop(run)
    seen
  end

  describe "adding, joining and taking away" do
    test "a new box is named for its kind, and numbered when the name is taken" do
      lib = library([Graph.new("g")])
      {:ok, lib, "math"} = Edit.add_node(lib, "g", "math", %{"op" => "add", "arg" => 1})
      {:ok, lib, "math 2"} = Edit.add_node(lib, "g", "math", %{"op" => "add", "arg" => 1})
      {:ok, _lib, "math 3"} = Edit.add_node(lib, "g", "math", %{"op" => "add", "arg" => 1})
    end

    test "a kind nobody has heard of is refused" do
      assert {:error, %{code: :unknown_kind}} =
               Edit.add_node(library([Graph.new("g")]), "g", "nonsense", %{})
    end

    test "a graph cannot be put inside itself, however far down" do
      a = Graph.new("a") |> Graph.add_node("b", "b")
      lib = library([a, Graph.new("b")])
      assert {:error, %{code: :graph_inside_itself}} = Edit.add_node(lib, "b", "a", %{})
      assert {:error, %{code: :graph_inside_itself}} = Edit.add_node(lib, "a", "a", %{})
    end

    test "deleting a box takes its wires with it" do
      {:ok, lib} = Edit.delete_nodes(library([chain()]), "main", ["evens"])
      graph = lib.graphs["main"]
      refute is_map_key(graph.nodes, "evens")
      assert length(graph.edges) == 2
    end

    test "the same wire twice, or a wire to nowhere, is refused" do
      lib = library([chain()])

      assert {:error, %{code: :duplicate_wire}} =
               Edit.connect(lib, "main", {"give", "out"}, {"triple", "in"})

      assert {:error, %{code: :unknown_node}} =
               Edit.connect(lib, "main", {"give", "out"}, {"ghost", "in"})
    end

    test "renaming a box takes its wires along" do
      {:ok, lib} = Edit.rename_node(library([chain()]), "main", "triple", "times three")
      assert outcome(lib, "main") == outcome(library([chain()]), "main")
      assert {:error, %{code: :name_taken}} = Edit.rename_node(lib, "main", "plus", "evens")
    end
  end

  describe "grouping" do
    test "the graph does exactly what it did before" do
      lib = library([chain()])
      {:ok, grouped, "scale"} = Edit.group(lib, "main", ["triple", "plus"], "scale")

      assert Map.keys(grouped.graphs["main"].nodes) |> Enum.sort() == [
               "even",
               "evens",
               "give",
               "odd",
               "scale"
             ]

      assert Graph.interface(grouped.graphs["scale"]) == %{in: ["in"], out: ["out"]}
      assert outcome(grouped, "main") == outcome(lib, "main")
      assert outcome(lib, "main") == %{"even" => [4, 10], "odd" => [7, 13]}
    end

    test "a wire's capacity survives, whichever side of the edge it ends up" do
      {:ok, grouped, _} = Edit.group(library([chain()]), "main", ["triple", "plus"], "scale")
      assert Enum.any?(grouped.graphs["scale"].edges, &(&1.capacity == 3))
    end

    test "a group with two ways out gets two output ports" do
      lib = library([chain()])
      {:ok, grouped, box} = Edit.group(lib, "main", ["plus", "evens"], "sort")
      assert Graph.interface(grouped.graphs["sort"]).out |> Enum.sort() == ["out", "rejected"]
      assert box == "sort"
      assert outcome(grouped, "main") == outcome(lib, "main")
    end

    test "ungrouping puts it back as it was" do
      lib = library([chain()])
      {:ok, grouped, box} = Edit.group(lib, "main", ["triple", "plus"], "scale")
      {:ok, back, names} = Edit.ungroup(grouped, "main", box)
      assert names == ["plus", "triple"]
      assert back.graphs["main"].nodes == lib.graphs["main"].nodes
      assert Enum.sort(back.graphs["main"].edges) == Enum.sort(lib.graphs["main"].edges)
    end

    test "ungrouping beside a box of the same name renames the newcomer" do
      inner =
        Graph.new("inner")
        |> Graph.add_node("in", "input", %{"port" => "x"})
        |> Graph.add_node("seen", "collect")
        |> Graph.connect({"in", "out"}, {"seen", "in"})

      outer =
        Graph.new("outer")
        |> Graph.add_node("give", "inject", %{"payloads" => [1]})
        |> Graph.add_node("seen", "collect")
        |> Graph.add_node("box", "inner")
        |> Graph.connect({"give", "out"}, {"box", "x"})

      {:ok, lib, ["seen 2"]} = Edit.ungroup(library([inner, outer]), "outer", "box")
      assert outcome(lib, "outer") == %{"seen" => [], "seen 2" => [1]}
    end

    test "the graph's own port boxes cannot be grouped, and a taken name is refused" do
      doubler =
        Graph.new("d")
        |> Graph.add_node("in", "input", %{"port" => "x"})
        |> Graph.add_node("m", "math", %{"op" => "mul", "arg" => 2})

      lib = library([doubler, Graph.new("other")])
      assert {:error, %{code: :cannot_group}} = Edit.group(lib, "d", ["in", "m"], "new")
      assert {:error, %{code: :name_taken}} = Edit.group(lib, "d", ["m"], "other")
      assert {:error, %{code: :name_taken}} = Edit.group(lib, "d", ["m"], "math")
    end
  end

  describe "types" do
    test "the three verdicts" do
      assert Type.verdict("number", "number") == :compatible
      assert Type.verdict("number", "any") == :compatible
      assert Type.verdict("any", "number") == :checked
      assert Type.verdict("text", "number") == :refused
    end

    defp typed(sends, takes) do
      Graph.new("typed")
      |> Graph.add_node("give", "inject", %{"payloads" => ["one"]})
      |> Graph.add_node("a", "elixir", %{
        "source" => ~s|def handle("in", p, s), do: {:ok, [{:emit, "out", p}], s}|,
        "types" => %{"out" => sends}
      })
      |> Graph.add_node("b", "elixir", %{
        "source" => ~s|def handle("in", p, s), do: {:ok, [{:emit, "out", p}], s}|,
        "types" => %{"in" => takes}
      })
      |> Graph.connect({"give", "out"}, {"a", "in"})
      |> Graph.connect({"a", "out"}, {"b", "in"})
    end

    test "a wire between ports that cannot agree is refused, by name" do
      assert {:error, [%{code: :type_mismatch, message: message}]} =
               Validate.graphs(library([typed("text", "number")]))

      assert message =~ "a.out sends text and b.in takes number"
      assert :ok = Validate.graphs(library([typed("number", "number")]))
      assert :ok = Validate.graphs(library([typed("any", "number")]))
    end

    @tag capture_log: true
    test "a checked wire crashes the box that is sent what it does not take" do
      lib = library([typed("any", "number")])
      {:ok, plan} = Elaborate.plan(lib, "typed")
      {:ok, run} = Run.start(plan, mode: :test, max_restarts: 3)
      {:quiet, _} = Scheduler.advance(run)
      assert [%{path: ["b"], reason: reason}] = Recorder.crashes(run)
      assert reason =~ ~s(takes number on in and was sent "one")
      Run.stop(run)
    end
  end

  describe "pinned ports" do
    defp doubler do
      Graph.new("doubler")
      |> Graph.add_node("in", "input", %{"port" => "x", "type" => "number"})
      |> Graph.add_node("m", "math", %{"op" => "mul", "arg" => 2})
      |> Graph.add_node("out", "output", %{"port" => "y"})
      |> Graph.connect({"in", "out"}, {"m", "in"})
      |> Graph.connect({"m", "out"}, {"out", "in"})
    end

    test "a pinned graph that still has its ports is fine, and survives the file" do
      pinned = Graph.pin(doubler())

      assert pinned.pinned == %{
               in: [%{name: "x", type: "number"}],
               out: [%{name: "y", type: "any"}]
             }

      assert :ok = Validate.graphs(library([pinned]))
      assert {:ok, ^pinned} = pinned |> Format.to_data() |> Format.from_data()
    end

    test "changing the ports of a pinned graph is refused until it is pinned again" do
      {:ok, lib} = Edit.pin(library([doubler()]), "doubler", true)
      {:ok, lib} = Edit.set_config(lib, "doubler", "out", %{"port" => "z"})
      assert {:error, [%{code: :interface_drift, message: message}]} = Validate.graphs(lib)

      assert message =~
               "promises the ports in (x: number) out (y: any) and now has in (x: number) out (z: any)"

      {:ok, lib} = Edit.pin(lib, "doubler", true)
      assert :ok = Validate.graphs(lib)
    end
  end

  describe "the editor model" do
    test "a plain kind gets a row for each setting" do
      editor = Editor.for("math", Rubedo.Kinds.Math, %{"op" => "add", "arg" => 1})
      assert [%{heading: "config", rows: rows}] = editor.sections
      assert Enum.map(rows, & &1.label) == ["arg", "op", "+"]
    end

    test "values are put and taken out by where they are" do
      config = %{"rules" => [%{"if" => 1}, %{"if" => 2}]}
      assert Editor.put(config, ["rules", 1, "if"], 9) == %{"rules" => [%{"if" => 1}, %{"if" => 9}]}
      assert Editor.put(config, ["rules", :new], 3) == %{"rules" => [%{"if" => 1}, %{"if" => 2}, 3]}
      assert Editor.put(%{}, ["a", "b"], 1) == %{"a" => %{"b" => 1}}
      assert Editor.delete(config, ["rules", 0]) == %{"rules" => [%{"if" => 2}]}
    end
  end

  describe "why and why not" do
    setup do
      {:ok, plan} = Elaborate.plan(library([chain()]), "main")
      {:ok, run} = Run.start(plan, mode: :test)
      {:quiet, _} = Scheduler.advance(run)
      events = Recorder.events(run)
      Run.stop(run)
      %{events: events, plan: plan}
    end

    test "why: the chain of causes, newest first, back to where it began", %{events: events} do
      assert [
               %{from: {["evens"], "out"}, payload: 10},
               %{from: {["plus"], "out"}, payload: 10},
               %{from: {["triple"], "out"}, payload: 9},
               %{from: {["give"], "out"}, payload: 3}
             ] = Trace.why(events, {["evens"], "out"})

      assert Trace.why(events, {["evens"], "nothing"}) == []
    end

    test "why not: which messages did not arrive, and where each one turned aside", %{
      events: events,
      plan: plan
    } do
      assert %{wired: true, of: 4, reached: 2, stopped: stopped} =
               Trace.why_not(events, plan, ["give"], ["even"])

      assert Enum.map(stopped, & &1.payload) == [2, 4]
      assert Enum.all?(stopped, &(&1.at == ["evens"] and &1.because == :went_elsewhere))
      assert hd(stopped).detail == "left on rejected, which is not wired towards it"
    end

    test "why not: when no wire leads there at all", %{events: events, plan: plan} do
      assert %{wired: false, reached: 0} = Trace.why_not(events, plan, ["even"], ["give"])
    end
  end

  describe "the store" do
    @tag :tmp_dir
    test "what is saved is what is loaded, and a second save changes no bytes", %{tmp_dir: dir} do
      graphs = [chain(), Graph.pin(doubler())]
      layouts = %{"main" => %{"give" => {10, 20}}}
      :ok = Rubedo.Store.save(dir, graphs, layouts)
      bytes = for file <- Enum.sort(File.ls!(dir)), do: {file, File.read!(Path.join(dir, file))}

      assert Enum.map(bytes, &elem(&1, 0)) == [
               "doubler.layout.json",
               "doubler.rubedo.json",
               "main.layout.json",
               "main.rubedo.json"
             ]

      assert {:ok, loaded, loaded_layouts} = Rubedo.Store.load(dir)

      assert Enum.sort_by(loaded, & &1.name) |> Enum.map(&%{&1 | edges: Enum.sort(&1.edges)}) ==
               Enum.sort_by(graphs, & &1.name) |> Enum.map(&%{&1 | edges: Enum.sort(&1.edges)})

      assert loaded_layouts["main"]["give"] == {10, 20}

      :ok = Rubedo.Store.save(dir, loaded, loaded_layouts)

      assert bytes ==
               for(file <- Enum.sort(File.ls!(dir)), do: {file, File.read!(Path.join(dir, file))})
    end

    @tag :tmp_dir
    test "a graph that is gone has its files removed, and a broken file is named", %{tmp_dir: dir} do
      :ok = Rubedo.Store.save(dir, [chain(), doubler()], %{})
      :ok = Rubedo.Store.save(dir, [chain()], %{})
      assert Enum.sort(File.ls!(dir)) == ["main.layout.json", "main.rubedo.json"]

      File.write!(Path.join(dir, "bad.rubedo.json"), "{not json")
      assert {:error, [%{code: :not_json, message: message}]} = Rubedo.Store.load(dir)
      assert message =~ "bad.rubedo.json"
    end
  end
end
