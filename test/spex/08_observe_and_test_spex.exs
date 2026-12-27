defmodule Rubedo.ObserveAndTestSpex do
  @moduledoc """
  What went wrong inside a closed box shows on the box, and a graph's tests
  run from the window without waiting for real time.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  defp doubler do
    Window.graph(
      "doubler",
      [
        {"in", "input", %{"port" => "x"}},
        {"double", "math", %{"op" => "mul", "arg" => 2}},
        {"out", "output", %{"port" => "y"}}
      ],
      [{{"in", "out"}, {"double", "in"}}, {{"double", "out"}, {"out", "in"}}]
    )
  end

  defp test_graph(name, wanted) do
    Window.graph(
      name,
      [
        {"give", "inject", %{"payloads" => [1, 2, 3], "every_ms" => 3_600_000}},
        {"it", "doubler"},
        {"doubles", "expect", %{"equals" => wanted}}
      ],
      [{{"give", "out"}, {"it", "x"}}, {{"it", "y"}, {"doubles", "in"}}]
    )
  end

  spex "Seeing inside without opening", fail_on_error_logs: false do
    scenario "a crash inside a closed box shows on the box" do
      given_ "a box that holds a graph with a fragile box in it", context do
        inner =
          Window.graph(
            "careful",
            [
              {"in", "input", %{"port" => "x"}},
              {"fragile", "fragile", %{"crash_on" => 2}},
              {"out", "output", %{"port" => "y"}}
            ],
            [{{"in", "out"}, {"fragile", "in"}}, {{"fragile", "out"}, {"out", "in"}}]
          )

        main =
          Window.graph(
            "main",
            [{"tick", "inject", %{"every_ms" => 20}}, {"careful", "careful"}, {"seen", "collect"}],
            [{{"tick", "out"}, {"careful", "x"}}, {{"careful", "y"}, {"seen", "in"}}]
          )

        :ok = Window.start(graphs: [main, inner], root: "main")
        {:ok, context}
      end

      when_ "it runs past the message the inner box cannot survive", context do
        Window.key(:key_space)
        Window.await(fn -> Window.wire({"careful", "y"}, {"seen", "in"}).count >= 4 end)
        {:ok, context}
      end

      then_ "the closed box says something inside it restarted", context do
        Window.await(fn -> Window.box("careful").restarts == 1 end)
        assert Window.box("tick").restarts == 0
        {:ok, context}
      end

      and_ "what the crashed box had in hand is on record", context do
        assert [%{path: ["careful", "fragile"], in_hand: {:data, _, _, _, "in", _, 2}}] =
                 Rubedo.API.crashes()

        {:ok, context}
      end

      and_ "the last messages on a port can be read back", context do
        history = Rubedo.API.history(["tick"], "out")
        assert history == Enum.sort(history) and length(history) >= 4
        {:ok, context}
      end
    end
  end

  spex "Tests are graphs" do
    scenario "pressing t runs every test graph and reports in the status line" do
      given_ "a library with one test that passes and one that fails", context do
        graphs = [
          doubler(),
          test_graph("test doubles", [2, 4, 6]),
          test_graph("test wrong", [2, 4, 7])
        ]

        :ok = Window.start(graphs: graphs, root: "doubler")
        {:ok, context}
      end

      when_ "t is pressed", context do
        Window.key(:key_t)
        {:ok, context}
      end

      then_ "both have run, though their messages are an hour apart", context do
        tests =
          Window.await(fn -> (t = Window.status().tests) != nil and t != :running and t end, 5_000)

        assert tests == %{"test doubles" => true, "test wrong" => false}
        {:ok, context}
      end

      and_ "the status line names the one that failed and what it saw", context do
        notice = Window.status().notice
        assert notice =~ "1 passed, 1 failed"
        assert notice =~ "test wrong: doubles: expected [2, 4, 7], saw [2, 4, 6]"
        {:ok, context}
      end
    end
  end

  spex "Stepping through a run" do
    scenario "d runs one message at a time, and a breakpoint stops the run before a box" do
      given_ "the demo graph", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "d is pressed", context do
        Window.key(:key_d)
        Window.await(fn -> Window.status().debug end)
        {:ok, context}
      end

      then_ "it is running, and nothing has moved", context do
        assert Window.status().running
        assert Window.status().debug.at == "paused before the first message"
        assert Window.wire({"tick", "out"}, {"scale", "x"}).count == 0
        {:ok, context}
      end

      when_ "n is pressed twice", context do
        Window.key(:key_n)
        Window.key(:key_n)
        {:ok, context}
      end

      then_ "the counter's first message has been delivered one box on, and no further", context do
        Window.await(fn -> Window.wire({"tick", "out"}, {"scale", "x"}).count == 1 end)
        assert Window.status().debug.at == "delivered 0 at scale/triple.in"
        assert Window.wire({"scale", "y"}, {"evens", "in"}).count == 0
        {:ok, context}
      end

      when_ "a breakpoint is put on the odd box and the run continued", context do
        Window.click(Window.title_of("odd"))
        Window.key(:key_b)
        Window.await(fn -> Window.box("odd").break end)
        Window.key(:key_c)
        {:ok, context}
      end

      then_ "it stops with the first odd number at the door, not yet inside", context do
        Window.await(fn -> (Window.status().debug.at || "") =~ "stopped before" end)
        assert Window.status().debug.at == "stopped before 1 at odd.in"
        assert Rubedo.API.box_state(["odd"]).seen == []
        {:ok, context}
      end

      when_ "d is pressed again", context do
        Window.key(:key_d)
        {:ok, context}
      end

      then_ "the run stops", context do
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end
    end
  end
end
