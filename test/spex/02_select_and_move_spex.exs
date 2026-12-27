defmodule Rubedo.SelectAndMoveSpex do
  @moduledoc "Boxes are selected with a click and moved with a drag."
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Selecting and moving boxes" do
    scenario "a click selects the box under it, and only that box" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "the tick box is clicked", context do
        Window.click(Window.title_of("tick"))
        {:ok, context}
      end

      then_ "it is drawn selected and the others are not", context do
        Window.await(fn -> Window.box("tick").selected end)
        refute Window.box("scale").selected
        {:ok, context}
      end

      when_ "another box is clicked", context do
        Window.click(Window.title_of("evens"))
        {:ok, context}
      end

      then_ "the selection moves to it", context do
        Window.await(fn -> Window.box("evens").selected end)
        refute Window.box("tick").selected
        {:ok, context}
      end

      when_ "the empty canvas is clicked", context do
        Window.click(Window.empty_point())
        {:ok, context}
      end

      then_ "nothing is selected", context do
        Window.await(fn -> not Window.box("evens").selected end)
        {:ok, context}
      end
    end

    scenario "a drag moves a box by as far as the pointer went" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, Map.merge(context, %{was: Window.bounds("odd"), other: Window.bounds("even")})}
      end

      when_ "the odd box is dragged 120 right and 90 down", context do
        {x, y} = Window.title_of("odd")
        Window.drag({x, y}, {x + 120, y + 90})
        {:ok, context}
      end

      then_ "it is 120 right and 90 down of where it was", context do
        Window.await(fn -> Window.bounds("odd").x == context.was.x + 120 end)
        assert Window.bounds("odd").y == context.was.y + 90
        {:ok, context}
      end

      and_ "no other box moved", context do
        assert Window.bounds("even") == context.other
        {:ok, context}
      end

      and_ "where it was put is kept in the layout, not in the program", context do
        files = Rubedo.API.files()
        assert files["main"].layout =~ ~s("odd")
        refute files["main"].graph =~ "#{trunc(context.was.x + 120)}"
        {:ok, context}
      end
    end
  end
end
