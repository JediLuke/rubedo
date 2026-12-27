defmodule Rubedo.BoxEditorsSpex do
  @moduledoc """
  A box whose kind has an editor of its own opens into it, the way a box
  that holds a graph opens into the graph.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  defp fan_graph do
    fuzzy = %{
      "inputs" => %{
        "temp" => %{"range" => [0, 40], "sets" => %{"cold" => [0, 0, 20], "hot" => [20, 40, 40]}}
      },
      "output" => %{
        "name" => "fan",
        "range" => [0, 100],
        "sets" => %{"low" => [0, 0, 50], "high" => [50, 100, 100]}
      },
      "rules" => [
        %{"if" => %{"temp" => "cold"}, "then" => "low"},
        %{"if" => %{"temp" => "hot"}, "then" => "high"}
      ]
    }

    Window.graph(
      "main",
      [
        {"temps", "inject", %{"payloads" => [5, 35], "every_ms" => 30}},
        {"control", "fuzzy", fuzzy},
        {"speeds", "collect"}
      ],
      [{{"temps", "out"}, {"control", "temp"}}, {{"control", "fan"}, {"speeds", "in"}}]
    )
  end

  spex "A box with its own editor" do
    scenario "a fuzzy box opens into its sets and rules, with a picture of each variable" do
      given_ "a graph with a fuzzy controller in it", context do
        :ok = Window.start(graphs: [fan_graph()], root: "main")
        assert %{editor?: true, graph?: false} = Window.box("control")
        {:ok, context}
      end

      when_ "the fuzzy box is double-clicked", context do
        Window.double_click(Window.title_of("control"))
        {:ok, context}
      end

      then_ "its editor is on show in place of the canvas", context do
        page = Window.await(fn -> Window.page() end)
        assert page.box == "control" and page.label == "fuzzy"
        assert Window.drawn_boxes() == []
        {:ok, context}
      end

      and_ "there is a row for each set and each rule", context do
        rows = Window.rows()
        assert {"cold", "[0,0,20]"} in rows
        assert {"high", "[50,100,100]"} in rows
        assert {"1", ~s({"if":{"temp":"cold"},"then":"low"})} in rows
        {:ok, context}
      end

      and_ "a picture of the temperature sets and of the fan sets", context do
        assert [%{label: "temp", range: {0, 40}}, %{label: "fan", range: {0, 100}}] =
                 Window.page().plots

        assert "cold" in Window.all_text() and "hot" in Window.all_text()
        {:ok, context}
      end

      when_ "the cold set is narrowed in its row", context do
        Window.set_row("cold", "[0, 0, 10]")
        {:ok, context}
      end

      then_ "the row and the picture both show the new set", context do
        assert {"cold", "[0,0,10]"} in Window.rows()
        [%{sets: sets} | _] = Window.page().plots
        assert {"cold", [[0, 1], [0, 1], [10, 0], [40, 0]]} in sets
        {:ok, context}
      end

      when_ "a rule is written that names a set that is not there", context do
        Window.set_row("2", ~s({"if": {"temp": "tepid"}, "then": "high"}))
        {:ok, context}
      end

      then_ "the editor falls back to plain rows, and the box says what is wrong", context do
        Window.key(:key_esc)
        Window.await(fn -> Window.page() == nil end)
        assert Window.box("control").problem == ~s(rule 2: there is no temp that is "tepid")
        {:ok, context}
      end

      when_ "the change is undone and the graph run", context do
        Window.key(:key_z, [:ctrl])
        Window.await(fn -> Window.box("control").problem == nil end)
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "a cold reading gives a slow fan and a hot one a fast fan", context do
        [slow, fast] =
          Window.await(fn ->
            (s = Rubedo.API.box_state(["speeds"]).seen) |> length() == 2 and Enum.reverse(s)
          end)

        assert slow < 30 and fast > 70
        {:ok, context}
      end
    end

    scenario "a sheet's formulas are edited as text, and a loop between cells is refused" do
      given_ "a sheet that doubles its input", context do
        graph =
          Window.graph(
            "main",
            [
              {"give", "inject", %{"payloads" => [4], "every_ms" => 20}},
              {"calc", "sheet",
               %{"inputs" => ["x"], "cells" => %{"double" => "=x * 2"}, "outputs" => ["double"]}},
              {"seen", "collect"}
            ],
            [{{"give", "out"}, {"calc", "x"}}, {{"calc", "double"}, {"seen", "in"}}]
          )

        :ok = Window.start(graphs: [graph], root: "main")
        {:ok, context}
      end

      when_ "the sheet is opened and its formula changed", context do
        Window.click(Window.title_of("calc"))
        Window.key(:key_enter)
        Window.await(fn -> Window.page() end)
        assert {"double", "=x * 2"} in Window.rows()
        Window.set_row("double", "=x * 2 + 1")
        Window.key(:key_esc)
        Window.await(fn -> Window.page() == nil end)
        {:ok, context}
      end

      then_ "the graph runs the new formula", context do
        Window.key(:key_space)
        Window.await(fn -> Rubedo.API.box_state(["seen"]).seen == [9] end)
        Window.key(:key_space)
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end

      when_ "the cell is made to read itself", context do
        Window.click(Window.title_of("calc"))
        Window.await(fn -> {"double", "=x * 2 + 1"} in Window.rows() end)
        Window.set_row("double", "=double + 1")
        {:ok, context}
      end

      then_ "the box names the loop", context do
        Window.await(fn -> Window.box("calc").problem end)
        assert Window.box("calc").problem == "the cells go round in a loop: double -> double"
        {:ok, context}
      end
    end
  end
end
