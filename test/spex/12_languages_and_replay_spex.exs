defmodule Rubedo.LanguagesAndReplaySpex do
  @moduledoc """
  Boxes written in different languages work together in one graph, and a
  run can be played again through a graph that has since been changed.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Boxes in other languages" do
    scenario "one message passes through Erlang, Lisp, JavaScript and Python" do
      given_ "a graph with a box in each language, in a row", context do
        graph =
          Window.graph(
            "main",
            [
              {"give", "inject", %{"payloads" => [1, 2, 3], "every_ms" => 20}},
              {"erl", "erlang",
               %{"source" => ~s|handle(<<"in">>, N, S) -> {ok, [{emit, <<"out">>, N + 1}], S}.|}},
              {"lisp", "lfe",
               %{
                 "source" =>
                   ~s|(defun handle ((#"in" n s) (tuple 'ok (list (tuple 'emit #"out" (* n 10))) s)))|
               }},
              {"js", "javascript",
               %{
                 "source" =>
                   ~s|function handle(port, n, s) { return {emit: [["out", n + 0.5]], state: s}; }|
               }},
              {"py", "python",
               %{
                 "source" =>
                   ~s|def handle(port, n, s):\n    return {"emit": [["out", "got %s" % n]], "state": s}|
               }},
              {"seen", "collect"}
            ],
            [
              {{"give", "out"}, {"erl", "in"}},
              {{"erl", "out"}, {"lisp", "in"}},
              {{"lisp", "out"}, {"js", "in"}},
              {{"js", "out"}, {"py", "in"}},
              {{"py", "out"}, {"seen", "in"}}
            ]
          )

        :ok = Window.start(graphs: [graph], root: "main")
        {:ok, context}
      end

      when_ "it runs", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "each box did its part, in order", context do
        Window.await(fn -> length(Rubedo.API.box_state(["seen"]).seen) == 3 end, 5_000)

        assert Enum.reverse(Rubedo.API.box_state(["seen"]).seen) == [
                 "got 20.5",
                 "got 30.5",
                 "got 40.5"
               ]

        {:ok, context}
      end

      and_ "no box restarted", context do
        for box <- Window.drawn_boxes(), do: assert(Window.box(box).restarts == 0)
        Window.key(:key_space)
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end
    end

    scenario "source with a mistake in it is shown on the box, with the line" do
      given_ "a graph with one Erlang box", context do
        graph =
          Window.graph(
            "main",
            [{"erl", "erlang", %{"source" => ~s|handle(<<"in">>, N, S) -> {ok, [], S}.|}}],
            []
          )

        :ok = Window.start(graphs: [graph], root: "main")
        {:ok, context}
      end

      when_ "its source is edited to use a variable that was never given a value", context do
        Window.click(Window.title_of("erl"))
        Window.await(fn -> Window.rows() != [] end)

        Rubedo.API.configure("erl", %{
          "source" => ~s|handle(<<"in">>, N, S) ->\n    {ok, [{emit, <<"out">>, M}], S}.|
        })

        {:ok, context}
      end

      then_ "the box says which line and what is wrong", context do
        Window.await(fn -> Window.box("erl").problem end)
        assert Window.box("erl").problem == "line 2: variable 'M' is unbound"
        {:ok, context}
      end
    end
  end

  spex "Playing a run again" do
    scenario "the last run is replayed, step by step, through the graph as it is now" do
      given_ "the demo graph has run for a while and been stopped", context do
        :ok = Window.start()
        Window.key(:key_space)
        Window.await(fn -> length(Rubedo.API.box_state(["odd"]).seen) >= 2 end)
        Window.key(:key_space)
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end

      when_ "the filter is changed to pass odd numbers instead of even", context do
        Window.click(Window.title_of("evens"))
        Window.await(fn -> {"test", ~s("even")} in Window.rows() end)
        Window.set_row("test", ~s("odd"))
        {:ok, context}
      end

      and_ "r is pressed", context do
        Window.key(:key_r)
        {:ok, context}
      end

      then_ "a run is waiting at its first step", context do
        Window.await(fn -> Window.status().debug end)
        assert Window.status().debug.at == "paused before the first message"
        {:ok, context}
      end

      when_ "n is pressed", context do
        Window.key(:key_n)
        {:ok, context}
      end

      then_ "the counter says again what it said the first time", context do
        Window.await(fn -> Window.status().debug.at != "paused before the first message" end)
        assert Window.status().debug.at == "tick.out said 0 again"
        {:ok, context}
      end

      when_ "c is pressed", context do
        Window.key(:key_c)
        {:ok, context}
      end

      then_ "the recording runs out, and the run is quiet", context do
        Window.await(fn -> (Window.status().debug.at || "") =~ "nothing left to do" end)
        {:ok, context}
      end

      and_ "the same numbers have gone the other way round the changed filter", context do
        even = Rubedo.API.box_state(["even"]).seen
        odd = Rubedo.API.box_state(["odd"]).seen
        assert length(even) >= 2
        assert Enum.all?(even, &(rem(&1, 2) == 1))
        assert Enum.all?(odd, &(rem(&1, 2) == 0))
        {:ok, context}
      end
    end

    scenario "with nothing recorded there is nothing to replay" do
      given_ "a graph that has never run", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "r is pressed", context do
        Window.key(:key_r)
        {:ok, context}
      end

      then_ "the status line says so, and nothing is running", context do
        Window.await(fn -> (Window.status().notice || "") =~ "nothing to play again" end)
        refute Window.status().running
        {:ok, context}
      end
    end
  end
end
