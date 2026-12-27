defmodule Rubedo.PolyglotTest do
  use ExUnit.Case, async: true

  alias Rubedo.Core.{Elaborate, Graph, Kind, Library, Validate}
  alias Rubedo.Runtime.{Host, Run, Scheduler}

  @moduletag capture_log: true

  # The same box in every language: it doubles what arrives, counts how many
  # it has seen, starts counting from where its config says, and refuses
  # negative numbers.
  @sources %{
    "elixir" => """
    def init(config), do: config["from"]
    def handle("in", n, _count) when n < 0, do: {:fail, "negative", 0}
    def handle("in", n, count), do: {:ok, [{:emit, "out", n * 2}, {:emit, "count", count + 1}], count + 1}
    """,
    "erlang" => """
    init(Config) -> maps:get(<<"from">>, Config).

    handle(<<"in">>, N, _Count) when N < 0 -> {fail, <<"negative">>, 0};
    handle(<<"in">>, N, Count) ->
        {ok, [{emit, <<"out">>, N * 2}, {emit, <<"count">>, Count + 1}], Count + 1}.
    """,
    "lfe" => """
    (defun init (config) (maps:get #"from" config))

    (defun handle
      ((#"in" n _count) (when (< n 0)) (tuple 'fail #"negative" 0))
      ((#"in" n count)
       (tuple 'ok
              (list (tuple 'emit #"out" (* n 2)) (tuple 'emit #"count" (+ count 1)))
              (+ count 1))))
    """,
    "gleam" => """
    pub fn init(_config) -> Int {
      10
    }

    pub fn handle(_port: String, n: Int, count: Int) {
      case n < 0 {
        True -> Error(#("negative", 0))
        False -> Ok(#([#("out", n * 2), #("count", count + 1)], count + 1))
      }
    }
    """,
    "javascript" => """
    function init(config) { return config.from; }

    function handle(port, n, count) {
      if (n < 0) return {fail: "negative", state: 0};
      return {emit: [["out", n * 2], ["count", count + 1]], state: count + 1};
    }
    """,
    "python" => """
    def init(config):
        return config["from"]

    def handle(port, n, count):
        if n < 0:
            return {"fail": "negative", "state": 0}
        return {"emit": [["out", n * 2], ["count", count + 1]], "state": count + 1}
    """
  }

  defp library(graph), do: Library.new(Rubedo.Kinds.all()) |> Library.put(graph)

  defp plan(graph) do
    {:ok, plan} = Elaborate.plan(library(graph), graph.name)
    :ok = Validate.plan(plan)
    plan
  end

  defp graph(kind, source, payloads) do
    Graph.new("g")
    |> Graph.add_node("give", "inject", %{"payloads" => payloads, "every_ms" => 10})
    |> Graph.add_node("box", kind, %{"source" => source, "out" => ["out", "count"], "from" => 10})
    |> Graph.add_node("out", "collect")
    |> Graph.add_node("count", "collect")
    |> Graph.add_node("fail", "collect")
    |> Graph.connect({"give", "out"}, {"box", "in"})
    |> Graph.connect({"box", "out"}, {"out", "in"})
    |> Graph.connect({"box", "count"}, {"count", "in"})
    |> Graph.connect({"box", "fail"}, {"fail", "in"})
  end

  defp seen(run, id), do: Enum.reverse(Run.state(run, [id]).seen)

  defp installed?("gleam"), do: Rubedo.Kinds.Gleam.compiler() != nil
  defp installed?(_), do: true

  for language <- ~w(elixir erlang lfe gleam javascript python) do
    @language language

    describe language do
      test "doubles, counts from its config, and fails by its fail port" do
        if installed?(@language) do
          {:ok, run} =
            Run.start(plan(graph(@language, @sources[@language], [1, 2, -1, 5])), mode: :test)

          {:quiet, _} = Scheduler.advance(run)

          assert seen(run, "out") == [2, 4, 10]
          # the failure put the count back to nothing
          assert seen(run, "count") == [11, 12, 1]
          assert [%{"reason" => "negative", "payload" => -1, "port" => "in"}] = seen(run, "fail")
          Run.stop(run)
        else
          assert {:error, "Gleam is not installed" <> _} =
                   Kind.check(Rubedo.Kinds.all()[@language], %{"source" => @sources[@language]})
        end
      end

      test "new source runs on the next message, in the same process, with the state the old left" do
        if installed?(@language) do
          endless = graph(@language, @sources[@language], [1, 2, 3, 4])
          {:ok, run} = Run.start(plan(endless), mode: :test)
          {:time, _} = Scheduler.advance(run, for_ms: 15)
          assert seen(run, "out") == [2, 4]
          pid = Host.whereis(run, ["box"])

          tripled =
            String.replace(@sources[@language], "n * 2", "n * 3")
            |> String.replace("N * 2", "N * 3")
            |> String.replace("(* n 2)", "(* n 3)")

          refute tripled == @sources[@language]

          {:ok, %{changed: [["box"]]}} =
            Run.update(run, plan(graph(@language, tripled, [1, 2, 3, 4])))

          {:quiet, _} = Scheduler.advance(run)

          assert seen(run, "out") == [2, 4, 9, 12]
          assert seen(run, "count") == [11, 12, 13, 14]
          assert Host.whereis(run, ["box"]) == pid
          Run.stop(run)
        end
      end
    end
  end

  describe "source that is wrong is refused before anything runs, with the line" do
    defp check(kind, source), do: Kind.check(Rubedo.Kinds.all()[kind], %{"source" => source})

    test "erlang" do
      assert {:error, "line 2: syntax error before: '->'"} =
               check("erlang", "handle(P, N, S) ->\n  -> ok.")

      assert {:error, "line 1: variable 'X' is unbound"} =
               check("erlang", "handle(_, _, S) -> {ok, [X], S}.")

      assert {:error, "the source defines no handle/3"} = check("erlang", "other() -> ok.")
    end

    test "lfe" do
      assert {:error, "the source defines no handle"} = check("lfe", "(defun other () 'ok)")
      assert {:error, "line " <> _} = check("lfe", "(defun handle ((p n s) (tuple 'ok")

      assert {:error, "form 2: function no-such-thing/1 undefined"} =
               check("lfe", "(defun init (c) c)\n(defun handle (p n s) (no-such-thing n))")

      assert {:error, "the source is the inside of a module" <> _} =
               check("lfe", "(defmodule m)\n(defun handle (p n s) 'ok)")
    end

    test "javascript" do
      assert {:error, "line 2: SyntaxError: " <> _} =
               check("javascript", "function handle(p, n, s) {\n  return {{;\n}")

      assert {:error, "Error: the source defines no function named handle"} =
               check("javascript", "function other() {}")
    end

    test "python" do
      assert {:error, "line 2: SyntaxError: " <> _} =
               check("python", "def handle(p, n, s):\n    return {{\n")

      assert {:error, "NameError: the source defines no function named handle"} =
               check("python", "x = 1")
    end

    test "gleam" do
      if installed?("gleam") do
        assert {:error, message} =
                 check(
                   "gleam",
                   "pub fn handle(p: String, n: Int, s: Nil) {\n  Ok(#([#(\"out\", n + \"a\")], s))\n}"
                 )

        assert message =~ "Type mismatch"

        assert {:error, "the source has no pub fn handle" <> _} =
                 check("gleam", "pub fn other() { 1 }")
      end
    end
  end

  describe "code in another program" do
    test "an exception in the box's code crashes the box, which starts again with a new worker" do
      source = """
      function handle(port, n, state) {
        if (n === 2) throw new Error("two is too many");
        return {emit: [["out", n]], state};
      }
      """

      graph = graph("javascript", source, [1, 2, 3])
      {:ok, run} = Run.start(plan(graph), mode: :test, watch: true)
      {:quiet, _} = Scheduler.advance(run)

      assert seen(run, "out") == [1, 3]
      assert_received {:rubedo, ^run, {:crashed, ["box"], reason, _in_hand}}
      assert reason =~ "Error: two is too many"
      Run.stop(run)
    end

    test "what the code prints does not get taken for an answer" do
      source = """
      import sys
      def handle(port, n, state):
          print("thinking about", n)
          return {"emit": [["out", n + 1]], "state": state}
      """

      {:ok, run} = Run.start(plan(graph("python", source, [1])), mode: :test)
      {:quiet, _} = Scheduler.advance(run)
      assert seen(run, "out") == [2]
      Run.stop(run)
    end
  end

  describe "webassembly" do
    @add Rubedo.Kinds.defaults()["wasm"]

    defp wasm_graph(config, payloads) do
      Graph.new("g")
      |> Graph.add_node("give", "inject", %{"payloads" => payloads, "every_ms" => 10})
      |> Graph.add_node("box", "wasm", config)
      |> Graph.add_node("out", "collect")
      |> Graph.add_node("fail", "collect")
      |> Graph.connect({"give", "out"}, {"box", "in"})
      |> Graph.connect({"box", "out"}, {"out", "in"})
      |> Graph.connect({"box", "fail"}, {"fail", "in"})
    end

    test "a function of a module is called with each message" do
      {:ok, run} = Run.start(plan(wasm_graph(@add, [[1, 2], [40, 2], [1], ["a", 2]])), mode: :test)
      {:quiet, _} = Scheduler.advance(run)
      assert seen(run, "out") == [3, 42]

      assert [
               %{"reason" => "the function takes 2 numbers, and was given 1"},
               %{"reason" => "the function takes numbers"}
             ] =
               seen(run, "fail")

      Run.stop(run)
    end

    test "what is not a module, or has no such function, is refused" do
      assert {:error, "module is not WebAssembly" <> _} =
               Rubedo.Kinds.Wasm.check(%{@add | "module" => Base.encode64("hello")})

      assert {:error, "module is the bytes" <> _} =
               Rubedo.Kinds.Wasm.check(%{@add | "module" => "!!"})

      assert {:error, "Error: the module exports no function named mul; it exports add"} =
               Rubedo.Kinds.Wasm.check(%{@add | "export" => "mul"})
    end
  end
end
