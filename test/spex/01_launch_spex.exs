defmodule Rubedo.LaunchSpex do
  @moduledoc """
  Rubedo starts, and shows a graph.

  Every other spex takes this for granted: the demo graph is on show, its
  boxes are where they should be, and nothing is running.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Rubedo starts on a graph", description: "What is on screen before anything is touched" do
    scenario "the demo graph is drawn" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, context}
      end

      then_ "its five boxes are on screen", context do
        assert Window.drawn_boxes() == ["even", "evens", "odd", "scale", "tick"]
        {:ok, context}
      end

      and_ "the bar says which graph this is", context do
        assert Window.path() == "main"
        assert "main" in Window.all_text()
        {:ok, context}
      end

      and_ "the box that holds a graph is marked as one", context do
        assert %{graph?: true, kind: "scale"} = Window.box("scale")
        assert %{graph?: false, kind: "inject"} = Window.box("tick")
        {:ok, context}
      end

      and_ "nothing is selected and nothing is running", context do
        refute Enum.any?(Window.drawn_boxes(), &Window.box(&1).selected)
        assert %{running: false, notice: nil, problems: []} = Window.status()
        {:ok, context}
      end
    end

    scenario "the boxes are laid out left to right along the wires, inside the window" do
      given_ "a fresh session", context do
        :ok = Window.start()
        {:ok, context}
      end

      then_ "each box is to the right of the one that feeds it", context do
        assert Window.bounds("tick").x < Window.bounds("scale").x
        assert Window.bounds("scale").x < Window.bounds("evens").x
        assert Window.bounds("evens").x < Window.bounds("even").x
        {:ok, context}
      end

      and_ "no box is under the bar, off the window, or over another", context do
        {w, h} = Window.size()
        boxes = Enum.map(Window.drawn_boxes(), &Window.bounds/1)

        for b <- boxes do
          assert b.y >= 34
          assert b.x >= 0 and b.x + b.w <= w and b.y + b.h <= h
        end

        for a <- boxes, b <- boxes, a != b do
          apart = a.x + a.w <= b.x or b.x + b.w <= a.x or a.y + a.h <= b.y or b.y + b.h <= a.y
          assert apart
        end

        {:ok, context}
      end
    end
  end
end
