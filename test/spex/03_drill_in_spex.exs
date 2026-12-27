defmodule Rubedo.DrillInSpex do
  @moduledoc """
  A box that is a graph opens, to show the graph inside it, and closes
  again. This is the feature Rubedo is built around.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Going into a box and coming back out" do
    scenario "a double click opens a box that is a graph" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "the scale box is double-clicked", context do
        Window.double_click(Window.title_of("scale"))
        {:ok, context}
      end

      then_ "the graph inside it is on show", context do
        Window.await(fn -> Window.drawn_boxes() == ["plus one", "triple", "x", "y"] end)
        {:ok, context}
      end

      and_ "the bar shows the way in", context do
        assert Window.path() == "main / scale"
        {:ok, context}
      end

      when_ "escape is pressed", context do
        Window.key(:key_esc)
        {:ok, context}
      end

      then_ "the outer graph is back, with the box that was open selected", context do
        Window.await(fn -> Window.drawn_boxes() == ["even", "evens", "odd", "scale", "tick"] end)
        assert Window.path() == "main"
        assert Window.box("scale").selected
        {:ok, context}
      end
    end

    scenario "enter opens the selected box, and the bar goes back" do
      given_ "a fresh session with the scale box selected", context do
        :ok = Window.start()
        Window.click(Window.title_of("scale"))
        Window.await(fn -> Window.box("scale").selected end)
        # let the double-click time pass, so the next thing is not one
        {:ok, context}
      end

      when_ "enter is pressed", context do
        Window.key(:key_enter)
        {:ok, context}
      end

      then_ "the inside is on show", context do
        Window.await(fn -> Window.path() == "main / scale" end)
        {:ok, context}
      end

      when_ "the outer graph's name in the bar is clicked", context do
        Window.click({30, 16})
        {:ok, context}
      end

      then_ "the outer graph is back", context do
        Window.await(fn -> Window.path() == "main" end)
        assert "tick" in Window.drawn_boxes()
        {:ok, context}
      end
    end

    scenario "a box that is not a graph does not open" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "the tick box is double-clicked", context do
        Window.double_click(Window.title_of("tick"))
        {:ok, context}
      end

      then_ "the same graph is still on show", context do
        Window.await(fn -> Window.box("tick").selected end)
        assert Window.path() == "main"
        {:ok, context}
      end
    end
  end
end
