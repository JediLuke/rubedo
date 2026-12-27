defmodule Rubedo.PanAndZoomSpex do
  @moduledoc "The canvas is dragged about by its empty space and zoomed with the wheel."
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Panning and zooming the canvas" do
    scenario "dragging empty canvas moves every box by the same amount" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, Map.merge(context, %{tick: Window.bounds("tick"), odd: Window.bounds("odd")})}
      end

      when_ "the empty canvas is dragged 150 left and 60 up", context do
        {x, y} = Window.empty_point()
        Window.drag({x, y}, {x - 150, y - 60})
        {:ok, context}
      end

      then_ "every box is 150 left and 60 up of where it was", context do
        Window.await(fn -> Window.bounds("tick").x == context.tick.x - 150 end)
        assert Window.bounds("tick").y == context.tick.y - 60
        assert Window.bounds("odd").x == context.odd.x - 150
        assert Window.bounds("odd").y == context.odd.y - 60
        {:ok, context}
      end

      and_ "a box can still be clicked where it now is", context do
        Window.click(Window.title_of("odd"))
        Window.await(fn -> Window.box("odd").selected end)
        {:ok, context}
      end

      and_ "the layout did not change: panning is not editing", context do
        refute Rubedo.API.files()["main"].layout =~ "-"
        {:ok, context}
      end
    end

    scenario "the wheel zooms about the pointer" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, Map.put(context, :was, Window.bounds("evens"))}
      end

      when_ "the wheel is turned away over the middle of a box", context do
        %{x: x, y: y, w: w, h: h} = context.was
        point = {x + w / 2, y + h / 2}
        Window.wheel(point, 3)
        {:ok, Map.put(context, :point, point)}
      end

      then_ "the box is bigger", context do
        Window.await(fn -> Window.bounds("evens").w > context.was.w * 1.2 end)
        {:ok, context}
      end

      and_ "its middle is still under the pointer", context do
        %{x: x, y: y, w: w, h: h} = Window.bounds("evens")
        {px, py} = context.point
        assert_in_delta x + w / 2, px, 0.5
        assert_in_delta y + h / 2, py, 0.5
        {:ok, context}
      end

      and_ "a click still lands on the box it is over", context do
        Window.click(Window.title_of("tick"))
        Window.await(fn -> Window.box("tick").selected end)
        {:ok, context}
      end

      when_ "home is pressed", context do
        Window.key(:key_home)
        {:ok, context}
      end

      then_ "the canvas is back as it was", context do
        Window.await(fn -> Window.bounds("evens") == context.was end)
        {:ok, context}
      end
    end
  end
end
