defmodule Rubedo.BuildAndSaveSpex do
  @moduledoc """
  A graph is built from nothing in the window, run, and saved.
  """
  use SexySpex

  alias Rubedo.TestHelpers.Window

  setup_all do
    {:ok, _} = Application.ensure_all_started(:rubedo)
    :ok
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "rubedo-spex-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  spex "Building a graph from empty" do
    scenario "boxes are added from the palette, set up in the panel, wired by dragging, run and saved" do
      given_ "an empty graph in a new folder", context do
        :ok = Window.start(dir: context.dir)
        assert Window.drawn_boxes() == []
        assert Window.path() == "main"
        {:ok, context}
      end

      when_ "a is pressed", context do
        Window.key(:key_a)
        {:ok, context}
      end

      then_ "the palette offers the kinds of box", context do
        items = Window.await(fn -> Window.palette() end)
        assert "inject" in items and "math" in items and "collect" in items
        {:ok, context}
      end

      when_ "inject is clicked", context do
        %{bounds: %{x: x, y: y, w: w, h: h}} = Rubedo.Semantic.node({:palette, "inject"})
        Window.click({x + w / 2, y + h / 2})
        {:ok, context}
      end

      then_ "there is an inject box, selected, and the panel shows how it is set up", context do
        Window.await(fn -> Window.drawn_boxes() == ["inject"] end)
        assert Window.box("inject").selected
        assert Window.palette() == nil
        assert {"every_ms", "500"} in Window.rows()
        assert Window.drawn_rows() == Window.rows()
        {:ok, context}
      end

      when_ "its interval is changed to 20 in the panel", context do
        Window.set_row("every_ms", "20")
        {:ok, context}
      end

      then_ "the panel shows 20", context do
        assert {"every_ms", "20"} in Window.rows()
        {:ok, context}
      end

      when_ "a math box and a collect box are added", context do
        Window.add("math")
        Window.await(fn -> "math" in Window.drawn_boxes() end)
        Window.set_row("arg", "100")
        Window.add("collect")
        Window.await(fn -> "collect" in Window.drawn_boxes() end)
        {:ok, context}
      end

      and_ "they are dragged apart", context do
        {x, y} = Window.title_of("math")
        Window.drag({x, y}, {x + 260, y - 40})
        {x, y} = Window.title_of("collect")
        Window.drag({x, y}, {x + 520, y + 80})
        {:ok, context}
      end

      and_ "a wire is dragged from port to port, and another from a port onto a box", context do
        Window.wire_up({"inject", "out"}, {"math", "in"})
        Window.drag(Window.port("math", :out, "out"), Window.title_of("collect"))
        {:ok, context}
      end

      then_ "both wires are there", context do
        Window.await(fn -> Window.wire({"math", "out"}, {"collect", "in"}) end)
        assert Window.wire({"inject", "out"}, {"math", "in"})
        {:ok, context}
      end

      when_ "space is pressed", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "the graph that was just drawn runs", context do
        Window.await(fn -> Window.wire({"math", "out"}, {"collect", "in"}).count >= 3 end)
        assert Enum.take(Enum.reverse(Rubedo.API.box_state(["collect"]).seen), 3) == [100, 101, 102]
        Window.key(:key_space)
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end

      when_ "ctrl-s is pressed", context do
        assert Rubedo.Semantic.node(:path).dirty
        Window.key(:key_s, [:ctrl])
        {:ok, context}
      end

      then_ "the program and its layout are two files in the folder", context do
        Window.await(fn -> not Rubedo.Semantic.node(:path).dirty end)
        assert Enum.sort(File.ls!(context.dir)) == ["main.layout.json", "main.rubedo.json"]
        program = File.read!(Path.join(context.dir, "main.rubedo.json"))
        assert program =~ ~s("every_ms": 20)
        refute program =~ "layout"
        {:ok, context}
      end

      when_ "the folder is opened afresh", context do
        was = Map.new(Window.drawn_boxes(), &{&1, Window.bounds(&1)})
        :ok = Window.start(dir: context.dir)
        {:ok, Map.put(context, :was, was)}
      end

      then_ "the same boxes are where they were left, with the same wires", context do
        assert Window.drawn_boxes() == ["collect", "inject", "math"]
        assert Map.new(Window.drawn_boxes(), &{&1, Window.bounds(&1)}) == context.was
        assert Window.wire({"inject", "out"}, {"math", "in"})
        {:ok, context}
      end
    end

    scenario "a wire is selected and deleted, and undo brings it back" do
      given_ "the demo graph", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "the wire into the odd box is clicked", context do
        Window.click(Window.wire_middle({"evens", "rejected"}, {"odd", "in"}))
        {:ok, context}
      end

      then_ "it is selected, and the panel shows its capacity", context do
        Window.await(fn -> Window.wire({"evens", "rejected"}, {"odd", "in"}).selected end)
        assert {"capacity", "16"} in Window.rows()
        assert {"overflow", "block"} in Window.rows()
        {:ok, context}
      end

      when_ "delete is pressed", context do
        Window.key(:key_delete)
        {:ok, context}
      end

      then_ "the wire is gone", context do
        Window.await(fn -> Window.wire({"evens", "rejected"}, {"odd", "in"}) == nil end)
        {:ok, context}
      end

      when_ "ctrl-z is pressed", context do
        Window.key(:key_z, [:ctrl])
        {:ok, context}
      end

      then_ "it is back", context do
        Window.await(fn -> Window.wire({"evens", "rejected"}, {"odd", "in"}) end)
        {:ok, context}
      end
    end

    scenario "boxes are grouped into one, which does what they did, and ungrouped again" do
      given_ "the demo graph", context do
        :ok = Window.start()
        {:ok, context}
      end

      when_ "the filter and the even box are selected with shift and g is pressed", context do
        Window.click(Window.title_of("evens"))
        Window.shift_click(Window.title_of("even"))
        Window.await(fn -> Window.box("evens").selected and Window.box("even").selected end)
        Window.key(:key_g)
        {:ok, context}
      end

      then_ "one box stands where the two were, and it holds a graph", context do
        Window.await(fn -> Window.drawn_boxes() == ["group", "odd", "scale", "tick"] end)
        assert %{graph?: true, selected: true} = Window.box("group")
        assert Window.wire({"scale", "y"}, {"group", "in"})
        assert Window.wire({"group", "rejected"}, {"odd", "in"})
        {:ok, context}
      end

      when_ "it is opened", context do
        Window.key(:key_enter)
        {:ok, context}
      end

      then_ "the two boxes are inside, with ports where wires crossed the edge", context do
        Window.await(fn -> Window.path() == "main / group" end)
        assert Window.drawn_boxes() == ["even", "evens", "in in", "out rejected"]
        Window.key(:key_esc)
        Window.await(fn -> Window.path() == "main" end)
        {:ok, context}
      end

      when_ "the graph runs", context do
        Window.key(:key_space)
        {:ok, context}
      end

      then_ "odd numbers still come out of the group and evens still stay in it", context do
        Window.await(fn ->
          Rubedo.API.box_state(["odd"]).seen != [] and
            Rubedo.API.box_state(["group", "even"]).seen != []
        end)

        assert Enum.all?(Rubedo.API.box_state(["odd"]).seen, &(rem(&1, 2) == 1))
        assert Enum.all?(Rubedo.API.box_state(["group", "even"]).seen, &(rem(&1, 2) == 0))
        Window.key(:key_space)
        Window.await(fn -> not Window.status().running end)
        {:ok, context}
      end

      when_ "u is pressed with the group selected", context do
        Window.click(Window.title_of("group"))
        Window.await(fn -> Window.box("group").selected end)
        Window.key(:key_u)
        {:ok, context}
      end

      then_ "the two boxes are back in the outer graph", context do
        Window.await(fn -> Window.drawn_boxes() == ["even", "evens", "odd", "scale", "tick"] end)
        assert Window.wire({"evens", "rejected"}, {"odd", "in"})
        {:ok, context}
      end
    end

    scenario "what is typed must be readable, and a setting its kind refuses is shown on the box" do
      given_ "the demo graph with the filter selected", context do
        :ok = Window.start()
        Window.click(Window.title_of("evens"))
        Window.await(fn -> {"test", ~s("even")} in Window.rows() end)
        {:ok, context}
      end

      when_ "something that is not JSON is typed into a row", context do
        Window.click_row("test")
        Window.await(fn -> Window.field() end)
        Window.type("oops")
        Window.key(:key_enter)
        {:ok, context}
      end

      then_ "the field stays open and the status line says why", context do
        Window.await(fn -> (Window.status().notice || "") =~ "not JSON" end)
        assert Window.field().text == ~s("even"oops)
        {:ok, context}
      end

      when_ "escape is pressed", context do
        Window.key(:key_esc)
        {:ok, context}
      end

      then_ "the row is as it was", context do
        Window.await(fn -> Window.field() == nil end)
        assert {"test", ~s("even")} in Window.rows()
        {:ok, context}
      end

      when_ "a test the filter does not know is typed", context do
        Window.set_row("test", ~s("prime"))
        {:ok, context}
      end

      then_ "the box says what its kind accepts", context do
        Window.await(fn -> Window.box("evens").problem end)
        assert Window.box("evens").problem =~ "filter is"
        {:ok, context}
      end
    end
  end
end
