defmodule Rubedo.CodeBoxesSpex do
  @moduledoc """
  A box that holds code opens onto its source, the way a box that holds a
  graph opens onto the graph.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  @double ~s|def handle("in", n, state) do\n  {:ok, [{:emit, "out", n * 2}], state}\nend|

  defp doubling_graph do
    Window.graph(
      "main",
      [
        {"give", "inject", %{"payloads" => [1, 2, 3], "every_ms" => 20}},
        {"twice", "elixir", %{"source" => @double}},
        {"seen", "collect"}
      ],
      [{{"give", "out"}, {"twice", "in"}}, {{"twice", "out"}, {"seen", "in"}}]
    )
  end

  defp seen(count) do
    Window.await(fn ->
      (s = Rubedo.API.box_state(["seen"]).seen) |> length() == count and Enum.reverse(s)
    end)
  end

  spex "A box that holds code" do
    scenario "an Elixir box opens onto its source, every line of it" do
      given_ "a graph with an Elixir box that doubles what it is given", context do
        :ok = Window.start(graphs: [doubling_graph()], root: "main")
        assert %{editor?: true, graph?: false} = Window.box("twice")
        {:ok, context}
      end

      when_ "the box is double-clicked", context do
        Window.double_click(Window.title_of("twice"))
        {:ok, context}
      end

      then_ "its page is on show in place of the canvas", context do
        page = Window.await(fn -> Window.page() end)
        assert page.box == "twice" and page.label == "elixir"
        assert Window.drawn_boxes() == []
        {:ok, context}
      end

      and_ "the source is set out whole, in its language, with nothing wrong", context do
        assert %{label: "elixir", text: @double, problem: nil} = Window.code()
        text = Window.all_text()
        assert ~s|def handle("in", n, state) do| in text
        # a line is drawn without the spaces it begins with, and moved along instead
        assert ~s|{:ok, [{:emit, "out", n * 2}], state}| in text
        assert "3" in text
        {:ok, context}
      end

      and_ "the source is not also a row among the config", context do
        refute Enum.any?(Window.rows(), &match?({"source", _}, &1))
        {:ok, context}
      end

      when_ "escape is pressed", context do
        Window.key(:key_esc)
        {:ok, context}
      end

      then_ "the graph is back", context do
        Window.await(fn -> Window.page() == nil end)
        assert Window.drawn_boxes() == ["give", "seen", "twice"]
        {:ok, context}
      end
    end

    scenario "the source is changed on its page, and the graph runs the new code" do
      given_ "the doubling box, open", context do
        :ok = Window.start(graphs: [doubling_graph()], root: "main")
        Window.double_click(Window.title_of("twice"))
        Window.await(fn -> Window.code() end)
        {:ok, context}
      end

      when_ "the source is clicked and written again to add ten", context do
        Window.set_code(~s|def handle("in", n, s), do: {:ok, [{:emit, "out", n + 10}], s}|)
        {:ok, context}
      end

      then_ "the page shows the new source", context do
        assert Window.code().text =~ "n + 10"
        assert Window.code().problem == nil
        {:ok, context}
      end

      when_ "the graph is run", context do
        Window.key(:key_esc)
        Window.await(fn -> Window.page() == nil end)
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "what comes out is ten more than what went in", context do
        assert seen(3) == [11, 12, 13]
        Window.key(:key_space)
        {:ok, context}
      end
    end

    scenario "source with a mistake in it still opens, and the page says what is wrong" do
      given_ "the doubling box, open", context do
        :ok = Window.start(graphs: [doubling_graph()], root: "main")
        Window.double_click(Window.title_of("twice"))
        Window.await(fn -> Window.code() end)
        {:ok, context}
      end

      when_ "the source is written with an end missing", context do
        Window.set_code(~s|def handle("in", n, s) do {:ok, [], s}|)
        {:ok, context}
      end

      then_ "the page still shows the source, and under it the mistake", context do
        code = Window.await(fn -> (c = Window.code()) && c.problem && c end)
        assert code.text == ~s|def handle("in", n, s) do {:ok, [], s}|
        assert code.problem =~ "line 1"
        assert Enum.any?(Window.all_text(), &(&1 =~ "line 1"))
        {:ok, context}
      end

      and_ "back on the graph, the box says the same", context do
        Window.key(:key_esc)
        Window.await(fn -> Window.page() == nil end)
        assert Window.box("twice").problem =~ "line 1"
        {:ok, context}
      end

      when_ "the change is undone", context do
        Window.key(:key_z, [:ctrl])
        {:ok, context}
      end

      then_ "nothing is wrong with the box", context do
        Window.await(fn -> Window.box("twice").problem == nil end)
        {:ok, context}
      end
    end

    scenario "code in the other languages opens the same way" do
      given_ "a graph with an Erlang box and a Python box", context do
        graph =
          Window.graph(
            "main",
            [
              {"erl", "erlang",
               %{"source" => ~s|handle(<<"in">>, N, S) -> {ok, [{emit, <<"out">>, N + 1}], S}.|}},
              {"py", "python",
               %{
                 "source" =>
                   "def handle(port, payload, state):\n    return [[\"out\", payload]], state"
               }}
            ],
            []
          )

        :ok = Window.start(graphs: [graph], root: "main")
        {:ok, context}
      end

      when_ "the Erlang box is opened", context do
        Window.double_click(Window.title_of("erl"))
        {:ok, context}
      end

      then_ "its page shows Erlang", context do
        code = Window.await(fn -> Window.code() end)
        assert code.label == "erlang" and code.text =~ "handle(<<\"in\">>"
        {:ok, context}
      end

      when_ "it is left and the Python box opened", context do
        Window.key(:key_esc)
        Window.await(fn -> Window.page() == nil end)
        Window.double_click(Window.title_of("py"))
        {:ok, context}
      end

      then_ "its page shows Python", context do
        code = Window.await(fn -> (c = Window.code()) && c.label == "python" && c end)
        assert code.text =~ "def handle(port, payload, state):"
        {:ok, context}
      end
    end
  end
end
