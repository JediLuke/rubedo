defmodule Rubedo.LiveUpdateSpex do
  @moduledoc """
  A graph is changed while it runs. Only what the change touched starts
  again; the rest carries on with what it had.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  spex "Editing a running graph" do
    scenario "a setting changed in the panel reaches the running box, and nothing restarts" do
      given_ "the demo graph, running", context do
        :ok = Window.start()
        Window.key(:key_space)
        Window.await(fn -> length(Rubedo.API.box_state(["odd"]).seen) >= 2 end)
        {:ok, context}
      end

      when_ "the filter is changed from even to odd while it runs", context do
        Window.click(Window.title_of("evens"))
        Window.await(fn -> {"test", ~s("even")} in Window.rows() end)
        before = length(Rubedo.API.box_state(["odd"]).seen)
        Window.set_row("test", ~s("odd"))
        {:ok, Map.put(context, :before, before)}
      end

      then_ "odd numbers start arriving where even ones used to", context do
        Window.await(fn -> Enum.any?(Rubedo.API.box_state(["even"]).seen, &(rem(&1, 2) == 1)) end)
        {:ok, context}
      end

      and_ "the boxes downstream kept what they had already seen", context do
        assert length(Rubedo.API.box_state(["odd"]).seen) >= context.before
        {:ok, context}
      end

      and_ "no box restarted, and the run never stopped", context do
        for box <- Window.drawn_boxes(), do: assert(Window.box(box).restarts == 0)
        assert Window.status().running
        assert Window.status().problems == []
        {:ok, context}
      end
    end

    scenario "a box added and wired while the graph runs joins in" do
      given_ "the demo graph, running", context do
        :ok = Window.start()
        Window.key(:key_space)
        Window.await(fn -> Window.wire({"tick", "out"}, {"scale", "x"}).count >= 2 end)
        {:ok, context}
      end

      when_ "a collect box is added and wired to the counter", context do
        Window.add("collect")
        Window.await(fn -> "collect" in Window.drawn_boxes() end)
        {x, y} = Window.title_of("collect")
        Window.drag({x, y}, {300, 520})
        Window.drag(Window.port("tick", :out, "out"), Window.title_of("collect"))
        {:ok, context}
      end

      then_ "messages arrive in it, in order", context do
        Window.await(fn -> length(Rubedo.API.box_state(["collect"]).seen) >= 3 end)
        seen = Enum.reverse(Rubedo.API.box_state(["collect"]).seen)
        assert seen == Enum.to_list(hd(seen)..List.last(seen))
        {:ok, context}
      end

      and_ "the counter was not started again to do it", context do
        assert Window.box("tick").restarts == 0
        {:ok, context}
      end
    end

    scenario "a change that leaves the graph unable to run is held back, and the run goes on" do
      given_ "the demo graph, running", context do
        :ok = Window.start()
        Window.key(:key_space)
        Window.await(fn -> Window.wire({"tick", "out"}, {"scale", "x"}).count >= 2 end)
        {:ok, context}
      end

      when_ "the filter is given a test it does not know", context do
        Window.click(Window.title_of("evens"))
        Window.await(fn -> {"test", ~s("even")} in Window.rows() end)
        Window.set_row("test", ~s("prime"))
        {:ok, context}
      end

      then_ "the status line says the run is still on the old graph", context do
        Window.await(fn -> Window.status().problems != [] end)
        assert Window.status().notice =~ "as it was before this change"
        {:ok, context}
      end

      and_ "messages keep flowing through the old filter", context do
        before = length(Rubedo.API.box_state(["even"]).seen)
        Window.await(fn -> length(Rubedo.API.box_state(["even"]).seen) > before end)
        assert Enum.all?(Rubedo.API.box_state(["even"]).seen, &(rem(&1, 2) == 0))
        assert Window.status().running
        {:ok, context}
      end

      when_ "the change is undone", context do
        Window.key(:key_z, [:ctrl])
        {:ok, context}
      end

      then_ "the problem is gone", context do
        Window.await(fn -> Window.status().problems == [] end)
        {:ok, context}
      end
    end
  end
end
